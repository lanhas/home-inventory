package main

import (
	"bytes"
	"context"
	"database/sql"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"homeinventory/hub/internal/hub"
)

func TestDatabaseCommands(t *testing.T) {
	root := filepath.Join(t.TempDir(), "家庭 #1")
	dbPath := filepath.Join(root, "inventory.sqlite")
	invoke := func(cmd string) error { return run([]string{cmd, "-data", root}) }
	if invoke("check-db") == nil {
		t.Fatal("a missing database passed")
	}
	if _, err := os.Stat(root); !os.IsNotExist(err) {
		t.Fatal("check-db created a directory")
	}
	if err := invoke("init-db"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "identity.pem")); !os.IsNotExist(err) {
		t.Fatal("unexpected key generation")
	}
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var family, epoch string
	if err := db.QueryRow("SELECT family_id,epoch FROM server_state").Scan(&family, &epoch); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO items(id,revision,item_json) VALUES ('fixture',1,'{}')"); err != nil {
		t.Fatal(err)
	}
	if err := invoke("init-db"); err != nil {
		t.Fatal(err)
	}
	var preserved bool
	if err := db.QueryRow("SELECT family_id=? AND epoch=? AND EXISTS(SELECT 1 FROM items WHERE id='fixture') FROM server_state", family, epoch).Scan(&preserved); err != nil || !preserved {
		t.Fatal("existing data changed", err)
	}
	if _, err := db.Exec("DROP TABLE invites"); err != nil {
		t.Fatal(err)
	}
	if invoke("check-db") == nil {
		t.Fatal("missing table not detected")
	}
}

func TestDoesNotAdoptUnrelatedDatabase(t *testing.T) {
	dir := t.TempDir()
	db, err := sql.Open("sqlite", filepath.Join(dir, "inventory.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("CREATE TABLE unrelated(x)"); err != nil {
		t.Fatal(err)
	}
	if run([]string{"init-db", "-data", dir}) == nil {
		t.Fatal("should refuse unrelated database")
	}
	var count int
	if err := db.QueryRow("SELECT count(*) FROM sqlite_schema WHERE type='table'").Scan(&count); err != nil || count != 1 {
		t.Fatal("schema changed", err)
	}
}

func TestInstalledHostRequiresExistingStorage(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "家庭 #1")
	o := options{data: dir, listen: "127.0.0.1:0", requireExisting: true}
	start := func(wantReady bool) {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		ready := false
		err := serve(ctx, o, func(net.Addr) {
			ready = true
			cancel()
		})
		if ready != wantReady || (err == nil) != wantReady {
			t.Fatalf("ready=%v, want %v, err=%v", ready, wantReady, err)
		}
	}
	start(false)
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatal("created missing household directory")
	}
	if err := run([]string{"init-db", "-data", dir}); err != nil {
		t.Fatal(err)
	}
	read := func(name string) []byte {
		t.Helper()
		b, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	before := read("inventory.sqlite")
	media := filepath.Join(dir, "media")
	if err := os.Rename(media, media+".saved"); err != nil {
		t.Fatal(err)
	}
	start(false)
	if err := os.Rename(media+".saved", media); err != nil {
		t.Fatal(err)
	}
	o.requireIdentity = true
	start(false)
	if _, err := os.Stat(filepath.Join(dir, "identity.pem")); !os.IsNotExist(err) {
		t.Fatal("generated an identity despite failed checks")
	}
	o.requireIdentity = false
	start(true)
	key := read("identity.pem")
	o.requireIdentity = true
	start(true)
	if !bytes.Equal(key, read("identity.pem")) || !bytes.Equal(before, read("inventory.sqlite")) {
		t.Fatal("startup changed the identity or database")
	}
	for _, path := range []string{dir, media} {
		if files, err := filepath.Glob(filepath.Join(path, ".homehub-check-*")); err != nil || len(files) != 0 {
			t.Fatal("storage check did not clean up", err)
		}
	}
}

func TestInvitationNeverCreatesDatabase(t *testing.T) {
	dir := t.TempDir()
	if _, err := identity(dir, true); err != nil {
		t.Fatal(err)
	}
	if _, err := issue(options{data: dir, address: "https://127.0.0.1:8443"}); err == nil {
		t.Fatal("issued an invitation without a database")
	}
	path := filepath.Join(dir, "inventory.sqlite")
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("created a missing database")
	}
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if db, err := hub.OpenExisting(dir); err == nil {
		db.Close()
		t.Fatal("accepted an uninitialized database")
	}
	if info, err := os.Stat(path); err != nil || info.Size() != 0 {
		t.Fatal("modified an empty database", err)
	}
}
