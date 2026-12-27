package main

import (
	"archive/zip"
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func write(t *testing.T, dir, name string, data []byte) {
	t.Helper()
	p := filepath.Join(dir, filepath.FromSlash(name))
	must(t, os.MkdirAll(filepath.Dir(p), 0700))
	must(t, os.WriteFile(p, data, 0600))
}

func fixture(t *testing.T, label string, build uint64) map[string][]byte {
	t.Helper()
	m := inventory{Product: product, Version: label, Build: build, Files: map[string]string{}}
	files := map[string][]byte{}
	for _, name := range required {
		data := []byte(label + name)
		files[name] = data
		m.Files[name] = fmt.Sprintf("%x", sha256.Sum256(data))
	}
	b, err := json.Marshal(m)
	must(t, err)
	files[marker] = b
	return files
}

func original(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "家有 旧版")
	for name, data := range fixture(t, "0.9.0", 3) {
		write(t, path, name, data)
	}
	return path
}

func sign(t *testing.T, archive []byte) (string, string) {
	t.Helper()
	public, priv, err := ed25519.GenerateKey(nil)
	must(t, err)
	old := releaseKey
	releaseKey = base64.StdEncoding.EncodeToString(public)
	t.Cleanup(func() { releaseKey = old })
	return fmt.Sprintf("%x", sha256.Sum256(archive)), base64.StdEncoding.EncodeToString(ed25519.Sign(priv, archive))
}

func bundle(t *testing.T, files map[string][]byte) (string, string, string) {
	t.Helper()
	var b bytes.Buffer
	w := zip.NewWriter(&b)
	for name, data := range files {
		h := &zip.FileHeader{Name: name}
		if data == nil {
			h.SetMode(fs.ModeSymlink | 0700)
		}
		f, err := w.CreateHeader(h)
		must(t, err)
		_, err = f.Write(data)
		must(t, err)
	}
	must(t, w.Close())
	dir := t.TempDir()
	write(t, dir, "client.zip", b.Bytes())
	hash, sig := sign(t, b.Bytes())
	return filepath.Join(dir, "client.zip"), hash, sig
}

func checkVersion(t *testing.T, path string, expected ...uint64) {
	t.Helper()
	got, err := inspect(path)
	must(t, err)
	if !slices.Equal(got, expected) {
		t.Fatalf("wrong version %v, want %v", got, expected)
	}
}

func TestInstall(t *testing.T) {
	path := original(t)
	dir := filepath.Dir(path)
	write(t, dir, "household-v1/inventory.sqlite", []byte("untouched"))
	archive, hash, sig := bundle(t, fixture(t, "0.10.0", 4))
	calls := 0
	must(t, install(path, archive, hash, sig, func(target string) error {
		calls++
		if target != path {
			t.Fatal("application moved")
		}
		checkVersion(t, path, 0, 10, 0, 4)
		return nil
	}))
	if calls != 1 {
		t.Fatal("expected one restart")
	}
	data, err := os.ReadFile(filepath.Join(dir, "household-v1/inventory.sqlite"))
	must(t, err)
	if string(data) != "untouched" {
		t.Fatal("sibling changed")
	}
	entries, err := os.ReadDir(dir)
	must(t, err)
	if len(entries) != 2 {
		t.Fatalf("left staging files: %v", entries)
	}
}

func TestFailedLaunchRollsBackAndReopensOriginal(t *testing.T) {
	path := original(t)
	archive, hash, sig := bundle(t, fixture(t, "1.0.0", 4))
	calls := 0
	err := install(path, archive, hash, sig, func(target string) error {
		calls++
		if calls == 1 {
			checkVersion(t, target, 1, 0, 0, 4)
			return errors.New("new binary could not launch")
		}
		checkVersion(t, target, 0, 9, 0, 3)
		return nil
	})
	if err == nil || calls != 2 {
		t.Fatal("missing rollback")
	}
	checkVersion(t, path, 0, 9, 0, 3)
}

func TestRefusesBadOrIncompatibleUpdates(t *testing.T) {
	for _, tc := range []string{"digest", "signature", "key", "missing dll", "modified content", "downgrade", "same version", "reused build", "missing marker", "extra", "traversal", "backslash", "absolute", "duplicate", "symlink", "ads"} {
		t.Run(tc, func(t *testing.T) {
			path := original(t)
			files := fixture(t, "1.0.0", 4)
			switch tc {
			case "missing dll":
				delete(files, "flutter_windows.dll")
			case "modified content":
				files[app] = []byte("changed")
			case "downgrade":
				files = fixture(t, "0.8.0", 5)
			case "same version":
				files = fixture(t, "0.9.0", 4)
			case "reused build":
				files = fixture(t, "1.0.0", 3)
			case "missing marker":
				delete(files, marker)
			case "extra":
				files["another.exe"] = []byte("unexpected")
			case "traversal":
				files["data/flutter_assets/../../../outside.dll"] = []byte("bad")
			case "backslash":
				files[`data/flutter_assets/..\other.dll`] = []byte("bad")
			case "absolute":
				files["/x.dll"] = []byte("bad")
			case "duplicate":
				files["FLUTTER_WINDOWS.DLL"] = []byte("duplicate")
			case "symlink":
				files["link.dll"] = nil
			case "ads":
				files["data/flutter_assets/ok:stream"] = []byte("bad")
			}
			archive, hash, sig := bundle(t, files)
			switch tc {
			case "digest":
				hash = strings.Repeat("0", 64)
			case "signature":
				sig = base64.StdEncoding.EncodeToString(make([]byte, 64))
			case "key":
				releaseKey = ""
			}
			err := install(path, archive, hash, sig, func(string) error { t.Fatal("launched rejected update"); return nil })
			if err == nil {
				t.Fatal("invalid update accepted")
			}
			checkVersion(t, path, 0, 9, 0, 3)
		})
	}
}

func TestProtectsExtraFilesAndUnmanagedBuilds(t *testing.T) {
	for _, name := range []string{"inventory.sqlite", "extra.dll", "data/flutter_assets/personal.jpg", marker, app} {
		t.Run(name, func(t *testing.T) {
			path := original(t)
			write(t, path, name, []byte("preserve"))
			archive, hash, sig := bundle(t, fixture(t, "0.10.0", 4))
			err := install(path, archive, hash, sig, func(string) error { t.Fatal("unexpected launch"); return nil })
			if err == nil {
				t.Fatal("unexpected install")
			}
			body, err := os.ReadFile(filepath.Join(path, name))
			must(t, err)
			if string(body) != "preserve" {
				t.Fatal("overwrote existing file")
			}
		})
	}
}
