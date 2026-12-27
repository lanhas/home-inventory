package hub

import (
	"bytes"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
)

const statusPath = "/v1/sync/status"

func syncV2(h *Hub, token, path string, data any) *httptest.ResponseRecorder {
	method := "GET"
	var payload []byte
	if data != nil {
		method, payload = "POST", body(data)
	}
	r := httptest.NewRequest(method, path, bytes.NewReader(payload))
	r.Header.Set("X-Jiayou-Sync", "2")
	r.Header.Set("Authorization", "Bearer "+token)
	r.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	h.Handler().ServeHTTP(w, r)
	return w
}

func edit(op operation, base int) operation {
	op.OpID = uuid.NewString()
	op.BaseRev = &base
	return op
}

func checkLive(t *testing.T, h *Hub, op operation, rev int) {
	t.Helper()
	var version int
	var photo, raw string
	err := h.db.QueryRow("SELECT revision, coalesce(photo_hash,''), item_json FROM items WHERE id=?", op.Item.ID).
		Scan(&version, &photo, &raw)
	if err != nil || version != rev || photo != op.Item.PhotoHash || raw != string(body(op.Item)) {
		t.Fatalf("unexpected stored item: rev=%d photo=%s item=%s err=%v", version, photo, raw, err)
	}
}

func checkHistory(t *testing.T, h *Hub, token string, ops ...operation) {
	t.Helper()
	// One change per page also catches feeds that reconstruct old snapshots
	// from the current item or accidentally skip superseded revisions.
	for i, op := range ops {
		path := fmt.Sprintf("%s?after=%d&limit=1", changesPath, i)
		p := unpack[page](t, syncV2(h, token, path, nil))
		want := receipt{OpID: op.OpID, Seq: int64(i + 1), Revision: *op.BaseRev + 1}
		if len(p.Changes) != 1 || p.Changes[0].receipt != want || !bytes.Equal(p.Changes[0].Item, body(op.Item)) ||
			p.NextSeq != want.Seq || p.HasMore != (i+1 < len(ops)) {
			t.Fatalf("bad page %d: %+v", i, p)
		}
	}
	var n int
	if err := h.db.QueryRow("SELECT count(*) FROM op_receipts").Scan(&n); err != nil || n != len(ops) {
		t.Fatalf("receipt count %d, want %d: %v", n, len(ops), err)
	}
}

// Seed the existing v1 tables directly with the pre-edit canonical request.
// This checks old receipt hashes independently of the current write path.
func TestEditExistingHouseholdAndReplayAfterRestart(t *testing.T) {
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "media"), 0700); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", filepath.Join(dir, "inventory.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	const snapshot = `{"id":"6690c3a4-31f4-4e1f-aa16-121b3463fb3f","name":"围巾","category":"衣橱","subcategory":"围巾","location":"书房","tags":[],"purchased_on":"","photo_hash":"","created_at":"2026-12-20T03:00:00.000Z"}`
	const raw = `{"family_id":"old-family","epoch":"old-epoch","op_id":"1638ec69-9466-49b3-a60f-ea806bb10dc4","base_rev":0,"item":` + snapshot + `}`
	var added operation
	if err := json.Unmarshal([]byte(raw), &added); err != nil {
		t.Fatal(err)
	}
	token := strings.Repeat("a", 43)
	if _, err := db.Exec(schema); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO server_state VALUES(1,'old-family','old-epoch');
		INSERT INTO devices(id,name,token_hash) VALUES('old-phone','ios',?1);
		INSERT INTO items(id,revision,item_json) VALUES(?2,1,?3);
		INSERT INTO changelog(op_id,item_id,revision,item_json) VALUES(?4,?2,1,?3);
		INSERT INTO op_receipts(op_id,device_id,request_hash,seq,revision) VALUES(?4,'old-phone',?5,1,1)`,
		digest([]byte(token)), added.Item.ID, snapshot, added.OpID, digest([]byte(raw))); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	reopen := func() *Hub {
		t.Helper()
		if err := CheckDatabase(dir); err != nil {
			t.Fatal(err)
		}
		h, err := OpenExisting(dir)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { h.Close() })
		return h
	}
	h := reopen()
	status := unpack[map[string]any](t, call(h, token, "GET", statusPath, "", nil))
	if status["supports_edits"] != true || status["latest_seq"] != float64(1) ||
		status["family_id"] != added.FamilyID || status["epoch"] != added.Epoch {
		t.Fatalf("bad upgrade status: %+v", status)
	}
	first := receipt{added.OpID, 1, 1}
	if got := unpack[receipt](t, post(h, token, added)); got != first {
		t.Fatalf("legacy receipt lost: %+v", got)
	}
	moved := edit(added, 1)
	moved.Item.Location = "主卧 / 衣柜"
	expect(t, post(h, token, moved), 409, "revision_conflict")
	expect(t, call(h, token, "GET", changesPath, "", nil), 200, "")
	laptop := paired(t, h)
	// Lose the response, then allow a different device to edit the same item.
	expect(t, syncV2(h, laptop, addPath, moved), 200, "")
	another := newOp(h)
	expect(t, syncV2(h, token, addPath, another), 200, "")
	renamed := edit(moved, 2)
	renamed.Item.Name, renamed.Item.Tags = "红围巾", []string{"冬季"}
	expect(t, syncV2(h, token, addPath, renamed), 200, "")
	if err := h.Close(); err != nil {
		t.Fatal(err)
	}
	h = reopen()
	for _, path := range []string{statusPath, changesPath + "?after=0&limit=1", changesPath + "?after=4"} {
		expect(t, call(h, token, "GET", path, "", nil), 426, "client_upgrade_required")
	}
	expect(t, post(h, token, added), 426, "client_upgrade_required")
	expect(t, post(h, token, newOp(h)), 426, "client_upgrade_required")
	expect(t, call(h, "", "GET", statusPath, "", nil), 401, "unauthorized")
	if got := unpack[receipt](t, syncV2(h, token, addPath, added)); got != first {
		t.Fatalf("old create did not replay: %+v", got)
	}
	if got := unpack[receipt](t, syncV2(h, laptop, addPath, moved)); got != (receipt{moved.OpID, 2, 2}) {
		t.Fatalf("lost edit receipt: %+v", got)
	}
	expect(t, syncV2(h, token, addPath, moved), 409, "op_conflict")
	tampered := moved
	tampered.Item.Name = "帽子"
	expect(t, syncV2(h, laptop, addPath, tampered), 409, "op_conflict")
	checkLive(t, h, renamed, 3)
	checkHistory(t, h, laptop, added, moved, another, renamed)
}

func TestEditValidationAndRollback(t *testing.T) {
	h := openHub(t, t.TempDir())
	token := paired(t, h)
	added := newOp(h)
	expect(t, post(h, token, added), 200, "")
	moved := edit(added, 1)
	moved.Item.Location = "玄关"
	for _, invalid := range []func(*operation){
		func(o *operation) { o.Item.ID = uuid.NewString() },
		func(o *operation) { o.Item.ID = strings.ToUpper(o.Item.ID) },
		func(o *operation) { o.Item.CreatedAt = "2026-12-26T03:00:00Z" },
		func(o *operation) { *o.BaseRev = 2 },
		func(o *operation) { *o.BaseRev = -1 },
	} {
		op := edit(moved, 1)
		invalid(&op)
		expect(t, syncV2(h, token, addPath, op), 409, "revision_conflict")
	}
	for _, key := range []string{"location", "purchased_on", "photo_hash"} {
		var payload map[string]any
		if err := json.Unmarshal(body(moved), &payload); err != nil {
			t.Fatal(err)
		}
		fields := payload["item"].(map[string]any)
		delete(fields, key)
		expect(t, syncV2(h, token, addPath, payload), 400, "invalid_operation")
		fields[key] = nil
		expect(t, syncV2(h, token, addPath, payload), 400, "invalid_operation")
	}
	if _, err := h.db.Exec("CREATE TRIGGER fail_edit BEFORE INSERT ON op_receipts BEGIN SELECT RAISE(ABORT,'injected fault'); END"); err != nil {
		t.Fatal(err)
	}
	expect(t, syncV2(h, token, addPath, moved), 500, "storage_error")
	checkLive(t, h, added, 1)
	checkHistory(t, h, token, added)
	expect(t, call(h, token, "GET", statusPath, "", nil), 200, "")
	if _, err := h.db.Exec("DROP TRIGGER fail_edit"); err != nil {
		t.Fatal(err)
	}
	expect(t, syncV2(h, token, addPath, moved), 200, "")
	expect(t, syncV2(h, token, addPath, edit(added, 1)), 409, "revision_conflict")
	checkLive(t, h, moved, 2)
	checkHistory(t, h, token, added, moved)
}

func TestEditConcurrentDevicesAndRetries(t *testing.T) {
	dir := t.TempDir()
	a, b := openHub(t, dir), openHub(t, dir)
	tokens := []string{paired(t, a), paired(t, b)}
	added := newOp(a)
	expect(t, post(a, tokens[0], added), 200, "")
	ops := []operation{edit(added, 1), edit(added, 1)}
	ops[0].Item.Name = "羊毛围巾"
	ops[1].Item.Location = "玄关"
	start := make(chan struct{})
	var wg sync.WaitGroup
	var responses [12]*httptest.ResponseRecorder
	for i := range responses {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			responses[i] = syncV2([]*Hub{a, b}[i/2%2], tokens[i%2], addPath, ops[i%2])
		}()
	}
	close(start)
	wg.Wait()
	winner := 0
	if responses[0].Code == 409 {
		winner = 1
	}
	for i, res := range responses {
		if i%2 != winner {
			expect(t, res, 409, "revision_conflict")
		} else if got := unpack[receipt](t, res); got != (receipt{ops[winner].OpID, 2, 2}) {
			t.Fatalf("different receipt for a retry: %+v", got)
		}
	}
	checkLive(t, a, ops[winner], 2)
	checkHistory(t, b, tokens[0], added, ops[winner])
}

func TestEditPhotoReplacementAndRemoval(t *testing.T) {
	h := openHub(t, t.TempDir())
	phone, laptop := paired(t, h), paired(t, h)
	photo := func(size int) (string, []byte) {
		var buf bytes.Buffer
		if err := png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, size, size))); err != nil {
			t.Fatal(err)
		}
		return hex.EncodeToString(digest(buf.Bytes())), buf.Bytes()
	}
	original, oldBytes := photo(2)
	replacement, newBytes := photo(3)
	added := newOp(h)
	added.Item.PhotoHash = original
	expect(t, call(h, phone, "PUT", "/v1/media/"+original, "image/png", oldBytes), 204, "")
	expect(t, post(h, phone, added), 200, "")
	swapped := edit(added, 1)
	swapped.Item.PhotoHash = replacement
	expect(t, syncV2(h, laptop, addPath, swapped), 409, "media_missing")
	checkLive(t, h, added, 1)
	expect(t, call(h, laptop, "PUT", "/v1/media/"+replacement, "image/png", newBytes), 204, "")
	expect(t, syncV2(h, laptop, addPath, swapped), 200, "")
	checkLive(t, h, swapped, 2)
	removed := edit(swapped, 2)
	removed.Item.PhotoHash = ""
	expect(t, syncV2(h, phone, addPath, removed), 200, "")
	checkLive(t, h, removed, 3)
	checkHistory(t, h, laptop, added, swapped, removed)
	for hash, data := range map[string][]byte{original: oldBytes, replacement: newBytes} {
		w := call(h, laptop, "GET", "/v1/media/"+hash, "", nil)
		expect(t, w, 200, "")
		if !bytes.Equal(data, w.Body.Bytes()) {
			t.Fatal("historical image lost")
		}
	}
}
