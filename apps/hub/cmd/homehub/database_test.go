package main

import (
	"database/sql"
	"os"
	"path/filepath"
	"testing"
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
