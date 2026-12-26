package hub

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"image"
	"image/jpeg"
	"image/png"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestMediaRoundTrip(t *testing.T) {
	dir := t.TempDir()
	h := openHub(t, dir)
	phone, laptop := paired(t, h), paired(t, h)
	var img bytes.Buffer
	if err := png.Encode(&img, image.NewRGBA(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
	data := img.Bytes()
	op := newOp(h)
	op.Item.PhotoHash = hex.EncodeToString(digest(data))
	path := "/v1/media/" + op.Item.PhotoHash
	expect(t, post(h, phone, op), 409, "media_missing")
	expect(t, call(h, laptop, "GET", path, "", nil), 404, "media_missing")
	expect(t, call(h, "", "PUT", path, "image/png", data), 401, "unauthorized")
	expect(t, call(h, phone, "PUT", path, "image/jpeg", data), 400, "invalid_image")
	expect(t, call(h, phone, "PUT", path, "image/png", data[:10]), 400, "hash_mismatch")
	expect(t, call(h, phone, "PUT", path, "image/png", data), 204, "")
	expect(t, call(h, phone, "PUT", path, "image/png", data), 204, "")
	expect(t, call(h, phone, "PUT", path, "image/png", []byte("bad retry")), 400, "hash_mismatch")
	entries, err := os.ReadDir(h.mediaDir)
	if err != nil || len(entries) != 1 || entries[0].Name() != op.Item.PhotoHash {
		t.Fatalf("unexpected published media: %v %v", entries, err)
	}
	if got := unpack[receipt](t, post(h, phone, op)); got.Seq != 1 {
		t.Fatal("missing media should not advance log")
	}
	if err := h.Close(); err != nil {
		t.Fatal(err)
	}
	h = openHub(t, dir)
	p := unpack[page](t, call(h, laptop, "GET", changesPath, "", nil))
	if len(p.Changes) != 1 {
		t.Fatalf("expected one change: %+v", p)
	}
	var got item
	if err := json.Unmarshal(p.Changes[0].Item, &got); err != nil || got.PhotoHash != op.Item.PhotoHash || got.Location != op.Item.Location {
		t.Fatalf("wrong shared item %+v: %v", got, err)
	}
	expect(t, call(h, "", "GET", path, "", nil), 401, "unauthorized")
	download := call(h, laptop, "GET", path, "", nil)
	expect(t, download, 200, "")
	if !bytes.Equal(download.Body.Bytes(), data) || download.Header().Get("Content-Type") != "image/png" {
		t.Fatal("unexpected image")
	}
	// A stale metadata row must not make a physically missing file usable.
	if err := os.Remove(filepath.Join(h.mediaDir, got.PhotoHash)); err != nil {
		t.Fatal(err)
	}
	other := newOp(h)
	other.Item.PhotoHash = got.PhotoHash
	expect(t, post(h, phone, other), 409, "media_missing")
	expect(t, call(h, laptop, "GET", path, "", nil), 404, "media_missing")
	expect(t, call(h, phone, "PUT", path, "image/png", data), 204, "")
	expect(t, post(h, phone, other), 200, "")
}

func TestMediaValidationAndSizeLimit(t *testing.T) {
	h := openHub(t, t.TempDir())
	token := paired(t, h)
	path := "/v1/media/" + strings.Repeat("a", 64)
	expect(t, call(h, token, "GET", "/v1/media/../bad", "", nil), 400, "invalid_hash")
	expect(t, call(h, token, "PUT", path, "application/json", []byte("{}")), 400, "invalid_media_type")
	r := httptest.NewRequest("PUT", path, bytes.NewReader(make([]byte, maxMediaSize+1)))
	r.Header.Set("Authorization", "Bearer "+token)
	r.Header.Set("Content-Type", "image/jpeg")
	r.ContentLength = -1 // Enforce the byte limit even for a chunked request.
	w := httptest.NewRecorder()
	h.Handler().ServeHTTP(w, r)
	expect(t, w, 413, "too_large")
	for _, kind := range []string{"image/jpeg", "image/png", "image/heic", "image/webp"} {
		fake := []byte("definitely not a valid photo")
		expect(t, call(h, token, "PUT", "/v1/media/"+hex.EncodeToString(digest(fake)), kind, fake), 400, "invalid_image")
	}
	if entries, err := os.ReadDir(h.mediaDir); err != nil || len(entries) != 0 {
		t.Fatalf("temporary file leaked: %+v %v", entries, err)
	}
	var b bytes.Buffer
	if err := jpeg.Encode(&b, image.NewRGBA(image.Rect(0, 0, 3, 2)), nil); err != nil {
		t.Fatal(err)
	}
	expect(t, call(h, token, "PUT", "/v1/media/"+hex.EncodeToString(digest(b.Bytes())), "image/jpeg", b.Bytes()), 204, "")
}

// These synthetic samples exercise container recognition only, not decoding.
func TestMediaContainers(t *testing.T) {
	heic := []byte("\x00\x00\x00\x14ftypmif1\x00\x00\x00\x00heic\x00\x00\x00\x10meta12345678\x00\x00\x00\x0cmdatdata")
	webp := []byte("RIFF\x12\x00\x00\x00WEBPVP8L\x05\x00\x00\x00\x2f\x00\x00\x00\x00\x00")
	for kind, b := range map[string][]byte{"image/heic": heic, "image/webp": webp} {
		if !validImage(bytes.NewReader(b), int64(len(b)), kind) {
			t.Fatalf("%s not recognized", kind)
		}
		if validImage(bytes.NewReader(b[:len(b)-1]), int64(len(b)-1), kind) {
			t.Fatalf("accepted truncated %s", kind)
		}
	}
}
