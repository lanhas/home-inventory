// Package hub implements the household inventory v1 API and its local store.
// The caller serves Handler over a pinned TLS connection.
package hub

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	_ "embed"
	"encoding/base64"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/google/uuid"
	_ "modernc.org/sqlite"
)

//go:embed schema.sql
var schema string

type Hub struct {
	db       *sql.DB
	mediaDir string
	familyID string
	epoch    string
}

// Open can also be used by a separate local process to issue an invitation
// while the service is running. Keep the SQLite file on the host's local disk.
func Open(dir string) (*Hub, error) {
	if dir == "" {
		return nil, errors.New("hub data directory is required")
	}
	root, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	mediaDir := filepath.Join(root, "media")
	if err := os.MkdirAll(mediaDir, 0700); err != nil {
		return nil, err
	}

	dsn := databaseURL(root)
	dsn.RawQuery = "_pragma=busy_timeout(10000)&_pragma=foreign_keys(1)&_pragma=synchronous(FULL)&_txlock=immediate"
	db, err := sql.Open("sqlite", dsn.String())
	if err != nil {
		return nil, err
	}
	// Small, short transactions. BEGIN IMMEDIATE also serializes writers across
	// processes, so the receipt check and insert cannot race each other.
	db.SetMaxOpenConns(1)
	h := &Hub{db: db, mediaDir: mediaDir}
	if err := h.initialize(); err != nil {
		db.Close()
		return nil, fmt.Errorf("initialize household database: %w", err)
	}
	return h, nil
}

func databaseURL(root string) url.URL {
	// Escape names containing e.g. '#' or '?'. Windows drive paths use /C:/...
	path := filepath.ToSlash(filepath.Join(root, "inventory.sqlite"))
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	return url.URL{Scheme: "file", Path: path}
}

// CheckDatabase must never create an empty database when a path is mistyped.
func CheckDatabase(dir string) error {
	root, err := filepath.Abs(dir)
	if err != nil {
		return err
	}
	dsn := databaseURL(root)
	dsn.RawQuery = "mode=ro&_pragma=busy_timeout(10000)"
	db, err := sql.Open("sqlite", dsn.String())
	if err != nil {
		return err
	}
	defer db.Close()
	var result string
	if err := db.QueryRow("PRAGMA quick_check").Scan(&result); err != nil {
		return err
	}
	if result != "ok" {
		return fmt.Errorf("SQLite quick_check: %s", result)
	}
	var valid bool
	err = db.QueryRow(`SELECT
		(SELECT user_version FROM pragma_user_version) = 1
		AND (SELECT count(*) FROM server_state) = 1
		AND EXISTS (SELECT 1 FROM server_state WHERE singleton = 1 AND family_id <> '' AND epoch <> '')
		AND (SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name IN
		    ('server_state','invites','devices','media','items','changelog','op_receipts')) = 7
		AND NOT EXISTS (SELECT 1 FROM pragma_foreign_key_check)`).Scan(&valid)
	if err != nil {
		return err
	}
	if !valid {
		return errors.New("database schema, household identity or foreign keys failed validation")
	}
	return nil
}

func (h *Hub) initialize() error {
	tx, err := h.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err := tx.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	switch version {
	case 0:
		var occupied bool
		if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%')").Scan(&occupied); err != nil {
			return err
		}
		if occupied {
			return errors.New("refusing to initialize an existing unversioned database")
		}
		if _, err := tx.Exec(schema); err != nil {
			return err
		}
		if _, err := tx.Exec("INSERT INTO server_state VALUES (1, ?, ?)", uuid.NewString(), uuid.NewString()); err != nil {
			return err
		}
	case 1:
	default:
		return fmt.Errorf("unsupported schema version %d", version)
	}
	if err := tx.QueryRow("SELECT family_id, epoch FROM server_state WHERE singleton = 1").Scan(&h.familyID, &h.epoch); err != nil {
		return err
	}
	return tx.Commit()
}

func (h *Hub) Close() error     { return h.db.Close() }
func (h *Hub) FamilyID() string { return h.familyID }

func secret() string {
	var b [32]byte
	rand.Read(b[:])
	return base64.RawURLEncoding.EncodeToString(b[:])
}

func digest(data []byte) []byte {
	sum := sha256.Sum256(data)
	return sum[:]
}

// Invite returns the only plaintext copy of a single-use, ten-minute code.
func (h *Hub) Invite() (string, error) {
	tx, err := h.db.Begin()
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	if _, err := tx.Exec("DELETE FROM invites WHERE expires_at <= unixepoch()"); err != nil {
		return "", err
	}
	invite := secret()
	if _, err := tx.Exec("INSERT INTO invites VALUES (?, unixepoch() + 600)", digest([]byte(invite))); err != nil {
		return "", err
	}
	if err := tx.Commit(); err != nil {
		return "", err
	}
	return invite, nil
}

type credentials struct {
	FamilyID string `json:"family_id"`
	DeviceID string `json:"device_id"`
	Token    string `json:"token"`
}

func (h *Hub) pair(ctx context.Context, invite, name string) (credentials, error) {
	tx, err := h.db.BeginTx(ctx, nil)
	if err != nil {
		return credentials{}, err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, "DELETE FROM invites WHERE token_hash = ? AND expires_at > unixepoch()", digest([]byte(invite)))
	if err != nil {
		return credentials{}, err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return credentials{}, err
	}
	if n != 1 {
		return credentials{}, apiError{401, "invalid_invite"}
	}
	c := credentials{h.familyID, uuid.NewString(), secret()}
	if _, err := tx.ExecContext(ctx, "INSERT INTO devices(id, name, token_hash) VALUES (?, ?, ?)", c.DeviceID, name, digest([]byte(c.Token))); err != nil {
		return credentials{}, err
	}
	if err := tx.Commit(); err != nil {
		return credentials{}, err
	}
	return c, nil
}

func (h *Hub) authenticate(ctx context.Context, header string) (string, error) {
	token, ok := strings.CutPrefix(header, "Bearer ")
	if !ok || len(token) != base64.RawURLEncoding.EncodedLen(32) {
		return "", apiError{401, "unauthorized"}
	}
	var id string
	err := h.db.QueryRowContext(ctx, "SELECT id FROM devices WHERE token_hash = ? AND revoked_at IS NULL", digest([]byte(token))).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", apiError{401, "unauthorized"}
	}
	return id, err
}
