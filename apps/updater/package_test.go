package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Exercise the actual Python publisher against an isolated, synthetic Flutter
// layout. Only the updater is a real Windows PE. No app or installer is run.
func TestPublisherCompatibility(t *testing.T) {
	python, err := exec.LookPath("python")
	if err != nil {
		python, err = exec.LookPath("python3")
	}
	must(t, err)
	release, work := t.TempDir(), t.TempDir()
	path := filepath.Join(work, "jiayou-windows-x64.zip")
	pack := func() ([]byte, error) {
		return exec.Command(python, "-I", "-B", "../../scripts/package_windows_client.py", "--release", release, "--output", path).CombinedOutput()
	}
	if _, err := pack(); err == nil {
		t.Fatal("packaged an empty release")
	}
	for _, name := range required {
		if name != helper {
			write(t, release, name, []byte("fixture"))
		}
	}
	stub := make([]byte, 70)
	copy(stub, "MZ")
	stub[60] = 64
	copy(stub[64:], "PE\x00\x00\x64\x86")
	write(t, release, app, stub)
	write(t, release, "data/flutter_assets/图片/示例.png", []byte("asset"))
	write(t, release, "debug.pdb", []byte("omit"))
	write(t, release, "inventory.sqlite", []byte("omit"))
	if out, err := pack(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	payload, err := os.ReadFile(path)
	must(t, err)
	sum, err := os.ReadFile(path + ".sha256")
	must(t, err)
	if fmt.Sprintf("%x", sha256.Sum256(payload)) != strings.TrimSpace(string(sum)) {
		t.Fatal("incorrect checksum")
	}
	hash, sig := sign(t, payload)
	dest := t.TempDir()
	must(t, unpack(path, hash, sig, dest))
	_, err = inspect(dest)
	must(t, err)
	body, err := os.ReadFile(filepath.Join(dest, marker))
	must(t, err)
	var meta inventory
	must(t, json.Unmarshal(body, &meta))
	if meta.Files["inventory.sqlite"] != "" || meta.Files["debug.pdb"] != "" || meta.Files["data/flutter_assets/图片/示例.png"] == "" {
		t.Fatal("wrong archived file set")
	}
	update, err := os.ReadFile(filepath.Join(dest, helper))
	must(t, err)
	key, err := os.ReadFile("../../release/public-key.txt")
	must(t, err)
	if !bytes.HasPrefix(update, []byte("MZ")) || !bytes.Contains(update, bytes.TrimSpace(key)) {
		t.Fatal("expected a compiled updater with the release key")
	}
}
