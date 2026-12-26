package hub

import (
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"image/jpeg"
	"image/png"
	"io"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
)

const maxMediaSize = 20 << 20

func validHash(s string) bool {
	return len(s) == sha256.Size*2 && strings.Trim(s, "0123456789abcdef") == ""
}

func (h *Hub) putMedia(w http.ResponseWriter, r *http.Request, hash string) error {
	if r.ContentLength > maxMediaSize {
		return apiError{413, "too_large"}
	}
	kind, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil {
		return apiError{400, "invalid_media_type"}
	}
	switch kind {
	case "image/jpeg", "image/png", "image/webp", "image/heic":
	default:
		return apiError{400, "invalid_media_type"}
	}
	// Keep the temp file on the destination volume. Never expose partial bytes
	// through the media index, even if a client disconnects during the upload.
	tmp, err := os.CreateTemp(h.mediaDir, ".incoming-")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	defer tmp.Close()
	sum := sha256.New()
	size, err := io.Copy(io.MultiWriter(tmp, sum), http.MaxBytesReader(w, r.Body, maxMediaSize))
	if err != nil {
		return err
	}
	if hex.EncodeToString(sum.Sum(nil)) != hash {
		return apiError{400, "hash_mismatch"}
	}
	if !validImage(tmp, size, kind) {
		return apiError{400, "invalid_image"}
	}
	if err := tmp.Sync(); err != nil {
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}

	target := filepath.Join(h.mediaDir, hash)
	if err := os.Rename(tmp.Name(), target); err != nil {
		// A Windows reader can prevent replacement of an already published
		// file. A concurrent PUT of identical bytes is still a success.
		if !matchesDigest(target, hash) {
			return err
		}
	}
	if runtime.GOOS != "windows" {
		dir, err := os.Open(h.mediaDir)
		if err != nil {
			return err
		}
		defer dir.Close()
		if err := dir.Sync(); err != nil {
			return err
		}
	}
	_, err = h.db.ExecContext(r.Context(),
		"INSERT INTO media(hash,content_type,size_bytes) VALUES (?,?,?) ON CONFLICT(hash) DO NOTHING",
		hash, kind, size)
	return err
}

func matchesDigest(path, want string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	sum := sha256.New()
	_, err = io.Copy(sum, io.LimitReader(f, maxMediaSize+1))
	return err == nil && hex.EncodeToString(sum.Sum(nil)) == want
}

func (h *Hub) getMedia(w http.ResponseWriter, r *http.Request, hash string) error {
	var kind string
	var size int64
	err := h.db.QueryRowContext(r.Context(), "SELECT content_type,size_bytes FROM media WHERE hash = ?", hash).Scan(&kind, &size)
	if errors.Is(err, sql.ErrNoRows) {
		return apiError{404, "media_missing"}
	}
	if err != nil {
		return err
	}
	f, err := os.Open(filepath.Join(h.mediaDir, hash))
	if errors.Is(err, os.ErrNotExist) {
		return apiError{404, "media_missing"}
	}
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || info.Size() != size {
		return apiError{500, "media_damaged"}
	}
	w.Header().Set("Content-Type", kind)
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	// A failed network write after headers results in an incomplete response.
	// Do not append a JSON error to the original image stream.
	_, _ = io.Copy(w, f)
	return nil
}

// Validate format headers and container boundaries without expanding arbitrary
// full-resolution images into memory. Clients verify the SHA-256 on download.
func validImage(f io.ReaderAt, size int64, kind string) bool {
	if size < 20 {
		return false
	}
	reader := io.NewSectionReader(f, 0, size)
	switch kind {
	case "image/png":
		_, err := png.DecodeConfig(reader)
		var end [12]byte
		_, e := f.ReadAt(end[:], size-12)
		return err == nil && e == nil && string(end[:]) == "\x00\x00\x00\x00IEND\xaeB\x60\x82"
	case "image/jpeg":
		_, err := jpeg.DecodeConfig(reader)
		var end [2]byte
		_, e := f.ReadAt(end[:], size-2)
		return err == nil && e == nil && end == [2]byte{0xff, 0xd9}
	case "image/webp":
		return validWebP(f, size)
	case "image/heic":
		return validHEIC(f, size)
	default:
		return false
	}
}

func validWebP(f io.ReaderAt, size int64) bool {
	var b [20]byte
	if _, err := f.ReadAt(b[:], 0); err != nil || string(b[:4]) != "RIFF" || string(b[8:12]) != "WEBP" ||
		int64(binary.LittleEndian.Uint32(b[4:8]))+8 != size {
		return false
	}
	n := int64(binary.LittleEndian.Uint32(b[16:]))
	if n+(n%2)+20 > size {
		return false
	}
	switch string(b[12:16]) {
	case "VP8 ":
		var magic [3]byte
		_, err := f.ReadAt(magic[:], 23)
		return err == nil && n >= 10 && string(magic[:]) == "\x9d\x01\x2a"
	case "VP8L":
		var magic [1]byte
		_, err := f.ReadAt(magic[:], 20)
		return err == nil && n >= 5 && magic[0] == 0x2f
	case "VP8X":
		return n == 10 && size > 30
	default:
		return false
	}
}

// HEIC stores image data in ISO BMFF boxes. A generic "mif1" major brand is
// insufficient by itself because it can also describe other image codecs.
func validHEIC(f io.ReaderAt, size int64) bool {
	var meta, data bool
	var offset int64
	for count := 0; offset < size; count++ {
		var b [16]byte
		if count >= 4096 {
			return false
		}
		if _, err := f.ReadAt(b[:8], offset); err != nil {
			return false
		}
		n, header := int64(binary.BigEndian.Uint32(b[:4])), int64(8)
		switch n {
		case 0:
			n = size - offset
		case 1:
			if _, err := f.ReadAt(b[8:], offset+8); err != nil {
				return false
			}
			n, header = int64(binary.BigEndian.Uint64(b[8:])), 16
		}
		if n < header || n > size-offset {
			return false
		}
		box := string(b[4:8])
		if count == 0 {
			if box != "ftyp" || !heicBrand(f, offset+header, n-header) {
				return false
			}
		}
		switch box {
		case "meta":
			meta = n > header+4
		case "mdat":
			data = n > header
		}
		offset += n
	}
	return meta && data
}

func heicBrand(f io.ReaderAt, offset, n int64) bool {
	if n < 8 || n > 4096 || n%4 != 0 {
		return false
	}
	b := make([]byte, n)
	if _, err := f.ReadAt(b, offset); err != nil {
		return false
	}
	for i := 0; i < len(b); i += 4 {
		if i == 4 { // Minor version, not a brand.
			continue
		}
		switch string(b[i : i+4]) {
		case "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs":
			return true
		}
	}
	return false
}
