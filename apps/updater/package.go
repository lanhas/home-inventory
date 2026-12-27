// Package main installs the Windows desktop client only. The Flutter app has
// already authenticated the release manifest before starting this helper.
package main

import (
	"archive/zip"
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

const (
	product   = "app.jiayou.homeInventory"
	app       = "home_inventory.exe"
	helper    = "jiayou-update.exe"
	marker    = "jiayou-install.json"
	maxBytes  = 768 << 20
	maxFiles  = 20000
	maxMarker = 4 << 20
)

// Injected from release/public-key.txt by the packager. A plain go build
// has no trusted signer and cannot install anything.
var releaseKey string

var required = []string{
	app, helper, "flutter_windows.dll", "sqlite3.dll", "data/app.so",
	"file_selector_windows_plugin.dll", "flutter_secure_storage_windows_plugin.dll",
	"sqlite3_flutter_libs_plugin.dll",
	"data/icudtl.dat", "data/flutter_assets/AssetManifest.bin",
}

var (
	errLayout = errors.New("请使用完整的家有 Windows 更新包，并确保安装目录只包含原版的应用文件")
	errHash   = errors.New("更新包校验失败，请重新下载")
	versionRE = regexp.MustCompile(`^([0-9]+)\.([0-9]+)\.([0-9]+)$`)
)

type inventory struct {
	Product string            `json:"product"`
	Version string            `json:"version"`
	Build   uint64            `json:"build"`
	Files   map[string]string `json:"files"`
}

func version(s string, build uint64) ([]uint64, error) {
	parts := versionRE.FindStringSubmatch(s)
	if parts == nil || build == 0 || build > 2147483647 {
		return nil, errLayout
	}
	var numbers []uint64
	for _, p := range parts[1:] {
		n, err := strconv.ParseUint(p, 10, 32)
		if err != nil {
			return nil, errLayout
		}
		numbers = append(numbers, n)
	}
	return append(numbers, build), nil
}

func checksum(r io.Reader) (string, error) {
	h := sha256.New()
	if _, err := io.Copy(h, r); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// Only portable, slash-delimited names. Localize additionally rejects Windows
// device names. A ZIP may contain neither links nor explicit directories.
func allowed(name string) bool {
	if name == "." || !fs.ValidPath(name) || strings.ContainsAny(name, "\\:*?\"<>|\x00") {
		return false
	}
	if _, err := filepath.Localize(name); err != nil {
		return false
	}
	for _, part := range strings.Split(name, "/") {
		if strings.HasSuffix(part, ".") || strings.HasSuffix(part, " ") {
			return false
		}
	}
	switch name {
	case marker, app, helper, "data/app.so", "data/icudtl.dat", "licenses/go-LICENSE":
		return true
	}
	return strings.HasPrefix(name, "data/flutter_assets/") ||
		(!strings.Contains(name, "/") && strings.HasSuffix(strings.ToLower(name), ".dll"))
}

// Check every installed file, including the original helper. A loose Flutter
// build or a folder containing extra files must never be moved or deleted.
func inspect(root string) ([]uint64, error) {
	dirs := map[string]bool{}
	files := map[string]string{}
	var inv inventory
	var total int64
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if path == root && d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		name := filepath.ToSlash(rel)
		if d.IsDir() {
			dirs[name] = true
			return nil
		}
		info, err := d.Info()
		if err != nil || !info.Mode().IsRegular() || !allowed(name) ||
			info.Size() > maxBytes-total || len(files) >= maxFiles {
			return errLayout
		}
		total += info.Size()
		if name == marker {
			if info.Size() > maxMarker {
				return errLayout
			}
			b, err := os.ReadFile(path)
			if err != nil || json.Unmarshal(b, &inv) != nil || inv.Product != product {
				return errLayout
			}
			return nil
		}
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		defer f.Close()
		files[name], err = checksum(f)
		if err != nil {
			return err
		}
		for dir := filepath.Dir(rel); dir != "."; dir = filepath.Dir(dir) {
			delete(dirs, filepath.ToSlash(dir))
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if len(dirs) != 0 || len(inv.Files) != len(files) {
		return nil, errLayout
	}
	for _, name := range required {
		if _, exists := files[name]; !exists {
			return nil, errLayout
		}
	}
	for name, hash := range files {
		if inv.Files[name] != hash {
			return nil, errLayout
		}
	}
	return version(inv.Version, inv.Build)
}

func extractFile(root *os.Root, f *zip.File) error {
	name, err := filepath.Localize(f.Name)
	if err != nil {
		return errLayout
	}
	var dir string
	for _, part := range strings.Split(filepath.Dir(name), string(os.PathSeparator)) {
		if part == "." {
			continue
		}
		dir = filepath.Join(dir, part)
		if err := root.Mkdir(dir, 0700); err != nil && !errors.Is(err, fs.ErrExist) {
			return err
		}
	}
	reader, err := f.Open()
	if err != nil {
		return err
	}
	defer reader.Close()
	out, err := root.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0700)
	if err != nil {
		return err
	}
	n, err := io.Copy(out, io.LimitReader(reader, int64(f.UncompressedSize64)+1))
	closeErr := out.Close()
	if err != nil || n != int64(f.UncompressedSize64) {
		return errLayout
	}
	return closeErr
}

// Authenticate the exact bytes before parsing any archive entries.
func unpack(archive, expected, signature, dest string) error {
	file, err := os.Open(archive)
	if err != nil {
		return err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > 512<<20 {
		return errLayout
	}
	body := make([]byte, info.Size())
	if _, err := io.ReadFull(file, body); err != nil {
		return errHash
	}
	pub, err := base64.StdEncoding.DecodeString(releaseKey)
	if err != nil || len(pub) != ed25519.PublicKeySize {
		return errors.New("更新器未配置有效的发布公钥")
	}
	sig, err := base64.StdEncoding.DecodeString(signature)
	if err != nil || fmt.Sprintf("%x", sha256.Sum256(body)) != expected || !ed25519.Verify(pub, body, sig) {
		return errHash
	}
	reader, err := zip.NewReader(bytes.NewReader(body), info.Size())
	if err != nil || len(reader.File) > maxFiles {
		return errLayout
	}
	root, err := os.OpenRoot(dest)
	if err != nil {
		return err
	}
	defer root.Close()
	seen := map[string]bool{}
	var total uint64
	for _, f := range reader.File {
		key := strings.ToLower(f.Name)
		if !f.Mode().IsRegular() || !allowed(f.Name) || seen[key] || f.UncompressedSize64 > maxBytes-total {
			return errLayout
		}
		total += f.UncompressedSize64
		seen[key] = true
		if err := extractFile(root, f); err != nil {
			return fmt.Errorf("解压更新失败: %w", err)
		}
	}
	return nil
}
