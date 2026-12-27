package hub

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"time"

	"github.com/google/uuid"
)

type item struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	Category    string   `json:"category"`
	Subcategory string   `json:"subcategory"`
	Location    string   `json:"location"`
	Tags        []string `json:"tags"`
	PurchasedOn string   `json:"purchased_on"`
	PhotoHash   string   `json:"photo_hash"`
	CreatedAt   string   `json:"created_at"`
}

type operation struct {
	FamilyID string `json:"family_id"`
	Epoch    string `json:"epoch"`
	OpID     string `json:"op_id"`
	BaseRev  *int   `json:"base_rev"`
	Item     item   `json:"item"`
}

type receipt struct {
	OpID     string `json:"op_id"`
	Seq      int64  `json:"seq"`
	Revision int    `json:"revision"`
}

type change struct {
	receipt
	Item json.RawMessage `json:"item"`
}

type page struct {
	FamilyID string   `json:"family_id"`
	Epoch    string   `json:"epoch"`
	Changes  []change `json:"changes"`
	NextSeq  int64    `json:"next_seq"`
	HasMore  bool     `json:"has_more"`
}

func validID(s string) bool {
	id, err := uuid.Parse(s)
	return len(s) == 36 && err == nil && id.Version() == 4 && id.Variant() == uuid.RFC4122
}

// time.Parse alone permits a comma as the fractional separator and an
// unpadded hour. Keep the wire format identical to the clients' UTC parser.
var utcFormat = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|\+00:00)$`)

func (i item) valid() bool {
	if !validID(i.ID) || !validText(i.Name, 120, true) || !validText(i.Category, 64, true) ||
		!validText(i.Subcategory, 64, true) || !validText(i.Location, 512, false) ||
		i.Tags == nil || len(i.Tags) > 32 || (i.PhotoHash != "" && !validHash(i.PhotoHash)) {
		return false
	}
	for _, tag := range i.Tags {
		if !validText(tag, 64, true) {
			return false
		}
	}
	if i.PurchasedOn != "" {
		d, err := time.Parse(time.DateOnly, i.PurchasedOn)
		if err != nil || d.Year() < 1 {
			return false
		}
	}
	if !utcFormat.MatchString(i.CreatedAt) {
		return false
	}
	t, err := time.Parse(time.RFC3339Nano, i.CreatedAt)
	return err == nil && t.Year() > 0
}

// These strings may be empty, but an edit must explicitly send them. Go's
// zero values would otherwise turn missing/null fields into accidental clears.
func completeEdit(raw []byte) bool {
	var fields struct {
		Item map[string]any `json:"item"`
	}
	return json.Unmarshal(raw, &fields) == nil && fields.Item["location"] != nil &&
		fields.Item["purchased_on"] != nil && fields.Item["photo_hash"] != nil
}

func (h *Hub) apply(ctx context.Context, tx *sql.Tx, device string, op operation) (receipt, error) {
	if op.FamilyID == "" || op.Epoch == "" || op.BaseRev == nil || !validID(op.OpID) || !op.Item.valid() {
		return receipt{}, apiError{400, "invalid_operation"}
	}
	if op.FamilyID != h.familyID {
		return receipt{}, apiError{409, "family_mismatch"}
	}
	if op.Epoch != h.epoch {
		return receipt{}, apiError{409, "epoch_mismatch"}
	}

	// Hash the typed representation so reordered JSON keys, escapes and
	// whitespace do not turn an otherwise identical retry into a new request.
	canonical, err := json.Marshal(op)
	if err != nil {
		return receipt{}, err
	}
	hash := digest(canonical)

	var prior receipt
	var owner string
	var priorHash []byte
	err = tx.QueryRowContext(ctx, "SELECT op_id, seq, revision, device_id, request_hash FROM op_receipts WHERE op_id = ?", op.OpID).
		Scan(&prior.OpID, &prior.Seq, &prior.Revision, &owner, &priorHash)
	switch {
	case err == nil:
		if owner != device || !bytes.Equal(priorHash, hash) {
			return receipt{}, apiError{409, "op_conflict"}
		}
		return prior, nil
	case !errors.Is(err, sql.ErrNoRows):
		return receipt{}, err
	}

	// Check the live row only after looking up the receipt: a retry can
	// legitimately arrive after other devices have edited the same item.
	base := *op.BaseRev
	var current int
	var id, createdAt string
	err = tx.QueryRowContext(ctx, "SELECT revision, id, json_extract(item_json,'$.created_at') FROM items WHERE id = ?", op.Item.ID).
		Scan(&current, &id, &createdAt)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return receipt{}, err
	}
	if base == 0 && current != 0 {
		return receipt{}, apiError{409, "item_conflict"}
	}
	if base != current || (base > 0 && (id != op.Item.ID || createdAt != op.Item.CreatedAt)) {
		return receipt{}, apiError{409, "revision_conflict"}
	}
	if photo := op.Item.PhotoHash; photo != "" {
		var expected int64
		err := tx.QueryRowContext(ctx, "SELECT size_bytes FROM media WHERE hash = ?", photo).Scan(&expected)
		if errors.Is(err, sql.ErrNoRows) {
			return receipt{}, apiError{409, "media_missing"}
		}
		if err != nil {
			return receipt{}, err
		}
		info, err := os.Stat(filepath.Join(h.mediaDir, photo))
		if errors.Is(err, os.ErrNotExist) {
			return receipt{}, apiError{409, "media_missing"}
		}
		if err != nil {
			return receipt{}, err
		}
		if !info.Mode().IsRegular() || expected != info.Size() {
			return receipt{}, apiError{409, "media_missing"}
		}
	}
	snapshot, err := json.Marshal(op.Item)
	if err != nil {
		return receipt{}, err
	}
	ack := receipt{OpID: op.OpID, Revision: base + 1}
	if base == 0 {
		_, err = tx.ExecContext(ctx, "INSERT INTO items(id, revision, photo_hash, item_json) VALUES (?, 1, NULLIF(?,''), ?)",
			op.Item.ID, op.Item.PhotoHash, string(snapshot))
	} else {
		// BEGIN IMMEDIATE holds the write lock from version check to commit.
		_, err = tx.ExecContext(ctx, "UPDATE items SET revision=?, photo_hash=NULLIF(?,''), item_json=? WHERE id=?",
			ack.Revision, op.Item.PhotoHash, string(snapshot), op.Item.ID)
	}
	if err != nil {
		return receipt{}, err
	}
	err = tx.QueryRowContext(ctx, "INSERT INTO changelog(op_id,item_id,revision,item_json) VALUES (?,?,?,?) RETURNING seq",
		op.OpID, op.Item.ID, ack.Revision, string(snapshot)).Scan(&ack.Seq)
	if err != nil {
		return receipt{}, err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO op_receipts(op_id,device_id,request_hash,seq,revision) VALUES (?,?,?,?,?)",
		op.OpID, device, hash, ack.Seq, ack.Revision); err != nil {
		return receipt{}, err
	}
	return ack, nil
}

func (h *Hub) changes(ctx context.Context, tx *sql.Tx, after int64, limit int) (page, error) {
	p := page{FamilyID: h.familyID, Epoch: h.epoch, Changes: []change{}, NextSeq: after}
	// Read one extra row in this same SQLite snapshot to derive has_more.
	rows, err := tx.QueryContext(ctx, "SELECT seq, op_id, revision, item_json FROM changelog WHERE seq > ? ORDER BY seq LIMIT ?", after, limit+1)
	if err != nil {
		return page{}, err
	}
	defer rows.Close()
	for rows.Next() {
		if len(p.Changes) == limit {
			p.HasMore = true
			break
		}
		var c change
		var raw string
		if err := rows.Scan(&c.Seq, &c.OpID, &c.Revision, &raw); err != nil {
			return page{}, err
		}
		c.Item = json.RawMessage(raw)
		p.Changes = append(p.Changes, c)
		p.NextSeq = c.Seq
	}
	return p, rows.Err()
}
