package hub

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
)

const addPath = "/v1/sync/operations"
const changesPath = "/v1/sync/changes"

func openHub(t *testing.T, dir string) *Hub {
	t.Helper()
	h, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := h.Close(); err != nil {
			t.Error(err)
		}
	})
	return h
}

func call(h *Hub, token, method, path, mime string, data []byte) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, bytes.NewReader(data))
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	if mime != "" {
		r.Header.Set("Content-Type", mime)
	}
	w := httptest.NewRecorder()
	h.Handler().ServeHTTP(w, r)
	return w
}

func expect(t *testing.T, w *httptest.ResponseRecorder, status int, code string) {
	t.Helper()
	if w.Code != status {
		t.Fatalf("got %d, want %d: %s", w.Code, status, w.Body)
	}
	if status >= 400 {
		var got struct {
			Error string `json:"error"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil || got.Error == "" || (code != "" && got.Error != code) {
			t.Fatalf("bad error body %s, want %q, decode: %v", w.Body, code, err)
		}
	}
}

func unpack[T any](t *testing.T, w *httptest.ResponseRecorder) T {
	t.Helper()
	expect(t, w, 200, "")
	var v T
	if err := json.Unmarshal(w.Body.Bytes(), &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func body(v any) []byte {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}

func invitation(t *testing.T, h *Hub) []byte {
	t.Helper()
	code, err := h.Invite()
	if err != nil {
		t.Fatal(err)
	}
	return body(map[string]string{"device_name": "家里的手机", "invite": code})
}

func paired(t *testing.T, h *Hub) string {
	t.Helper()
	return unpack[credentials](t, call(h, "", "POST", "/v1/pair", "application/json", invitation(t, h))).Token
}

func newOp(h *Hub) operation {
	return operation{FamilyID: h.FamilyID(), Epoch: h.epoch, OpID: uuid.NewString(), BaseRev: new(int),
		Item: item{ID: uuid.NewString(), Name: "格纹围巾", Category: "衣橱", Subcategory: "围巾", Location: "主卧 / 衣柜 / 上层",
			Tags: []string{"冬季", "通勤"}, PurchasedOn: "2026-12-20", CreatedAt: "2026-12-26T03:00:00.000Z"}}
}

func post(h *Hub, token string, op operation) *httptest.ResponseRecorder {
	return call(h, token, "POST", addPath, "application/json", body(op))
}

// Two independent SQL connections emulate the CLI issuing an invitation to
// an already running service. All contenders share the same one-time code.
func raceRequests(a, b *Hub, token, path string, payload []byte) []*httptest.ResponseRecorder {
	var wg sync.WaitGroup
	out := make([]*httptest.ResponseRecorder, 12)
	start := make(chan struct{})
	for i := range out {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			h := []*Hub{a, b}[i%2]
			out[i] = call(h, token, "POST", path, "application/json", payload)
		}()
	}
	close(start)
	wg.Wait()
	return out
}

func TestPairAndAuthentication(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "家有 #1")
	h, cli := openHub(t, dir), openHub(t, dir)
	if h.FamilyID() != cli.FamilyID() || !validID(h.FamilyID()) || h.epoch != cli.epoch {
		t.Fatal("inconsistent household identity")
	}
	if !unpack[map[string]bool](t, call(h, "", "GET", "/v1/health", "", nil))["ok"] {
		t.Fatal("unhealthy")
	}
	for _, path := range []string{"/v1/sync/status", changesPath, addPath, "/v1/media/" + strings.Repeat("a", 64)} {
		expect(t, call(h, "", "GET", path, "", nil), 401, "unauthorized")
	}
	expired := invitation(t, cli)
	if _, err := cli.db.Exec("UPDATE invites SET expires_at=unixepoch()"); err != nil {
		t.Fatal(err)
	}
	expect(t, call(h, "", "POST", "/v1/pair", "application/json", expired), 401, "invalid_invite")

	var winner credentials
	for _, res := range raceRequests(h, cli, "", "/v1/pair", invitation(t, cli)) {
		if res.Code == 401 {
			expect(t, res, 401, "invalid_invite")
			continue
		}
		if winner.Token != "" {
			t.Fatal("invitation redeemed twice")
		}
		winner = unpack[credentials](t, res)
	}
	if winner.FamilyID != h.familyID || !validID(winner.DeviceID) || len(winner.Token) < 40 {
		t.Fatal("bad pairing response")
	}
	status := unpack[map[string]any](t, call(h, winner.Token, "GET", "/v1/sync/status", "", nil))
	if status["latest_seq"] != float64(0) || status["family_id"] != h.familyID || status["epoch"] != cli.epoch {
		t.Fatalf("bad status: %v", status)
	}
	if _, err := cli.db.Exec("UPDATE devices SET revoked_at=unixepoch()"); err != nil {
		t.Fatal(err)
	}
	expect(t, call(h, winner.Token, "GET", "/v1/sync/status", "", nil), 401, "unauthorized")
}

func TestExactlyOnceAcrossRestartsAndConcurrentWriters(t *testing.T) {
	dir := t.TempDir()
	h, b := openHub(t, dir), openHub(t, dir)
	token, other := paired(t, h), paired(t, b)
	op := newOp(h)
	want := receipt{OpID: op.OpID, Revision: 1, Seq: 1}
	for _, res := range raceRequests(h, b, token, addPath, body(op)) {
		if got := unpack[receipt](t, res); got != want {
			t.Fatalf("duplicate write: %+v", got)
		}
	}
	if err := h.Close(); err != nil {
		t.Fatal(err)
	}
	if err := b.Close(); err != nil {
		t.Fatal(err)
	}
	h = openHub(t, dir)
	var reordered map[string]any
	if err := json.Unmarshal(body(op), &reordered); err != nil {
		t.Fatal(err)
	}
	retry := call(h, token, "POST", addPath, "application/json", body(reordered))
	if got := unpack[receipt](t, retry); got != want {
		t.Fatal("lost receipt")
	}
	expect(t, post(h, other, op), 409, "op_conflict")
	edited := op
	edited.Item.Name = "帽子"
	expect(t, post(h, token, edited), 409, "op_conflict")
	otherOp := op
	otherOp.OpID = uuid.NewString()
	expect(t, post(h, other, otherOp), 409, "item_conflict")
	for _, table := range []string{"items", "changelog", "op_receipts"} {
		var n int
		if err := h.db.QueryRow("SELECT count(*) FROM " + table).Scan(&n); err != nil || n != 1 {
			t.Fatalf("%s count=%d: %v", table, n, err)
		}
	}
}

func TestReceiptFailureRollsBackEverything(t *testing.T) {
	h := openHub(t, t.TempDir())
	token := paired(t, h)
	op := newOp(h)
	if _, err := h.db.Exec("CREATE TRIGGER fail_write BEFORE INSERT ON op_receipts BEGIN SELECT RAISE(ABORT,'injected fault'); END"); err != nil {
		t.Fatal(err)
	}
	expect(t, post(h, token, op), 500, "storage_error")
	if _, err := h.db.Exec("DROP TRIGGER fail_write"); err != nil {
		t.Fatal(err)
	}
	if got := unpack[receipt](t, post(h, token, op)); got.Seq != 1 {
		t.Fatalf("rollback left a change: %+v", got)
	}
}

func TestPagesHaveIndependentCursors(t *testing.T) {
	h := openHub(t, t.TempDir())
	a, b := paired(t, h), paired(t, h)
	ops := []operation{newOp(h), newOp(h), newOp(h)}
	for i, op := range ops {
		ack := unpack[receipt](t, post(h, []string{a, b, a}[i], op))
		if ack.Seq != int64(i+1) {
			t.Fatalf("wrong sequence %+v", ack)
		}
	}
	for _, tc := range []struct {
		after, n int
		more     bool
	}{{0, 2, true}, {2, 1, false}, {3, 0, false}} {
		path := fmt.Sprintf("%s?after=%d&limit=2", changesPath, tc.after)
		p := unpack[page](t, call(h, b, "GET", path, "", nil))
		if p.FamilyID != h.familyID || p.Epoch != h.epoch || p.Changes == nil || len(p.Changes) != tc.n ||
			p.NextSeq != int64(tc.after+tc.n) || p.HasMore != tc.more {
			t.Fatalf("unexpected page %+v", p)
		}
		for i, c := range p.Changes {
			op := ops[tc.after+i]
			if c.OpID != op.OpID || c.Revision != 1 || c.Seq != int64(tc.after+i+1) || !bytes.Equal(c.Item, body(op.Item)) {
				t.Fatalf("wrong change %+v", c)
			}
		}
	}
	for _, q := range []string{"after=-1", "after=a", "after=2&after=4", "limit=0", "limit=201"} {
		expect(t, call(h, b, "GET", changesPath+"?"+q, "", nil), 400, "invalid_query")
	}
}

func TestOperationValidation(t *testing.T) {
	h := openHub(t, t.TempDir())
	token := paired(t, h)
	for _, bad := range []func(*operation){
		func(o *operation) { o.OpID = "abc" }, func(o *operation) { o.Item.ID = "00000000-0000-0000-0000-000000000000" },
		func(o *operation) { o.BaseRev = nil }, func(o *operation) { o.Item.Name = "   " },
		func(o *operation) { o.Item.PurchasedOn = "2025-02-29" }, func(o *operation) { o.Item.Tags = nil },
		func(o *operation) { o.Item.PhotoHash = strings.Repeat("A", 64) }, func(o *operation) { o.Item.CreatedAt = "2026-12-26T08:00:00+08:00" },
	} {
		op := newOp(h)
		bad(&op)
		expect(t, post(h, token, op), 400, "invalid_operation")
	}
	op := newOp(h)
	op.Epoch = uuid.NewString()
	expect(t, post(h, token, op), 409, "epoch_mismatch")
	op = newOp(h)
	op.FamilyID = uuid.NewString()
	expect(t, post(h, token, op), 409, "family_mismatch")
	op = newOp(h)
	*op.BaseRev = 1
	expect(t, post(h, token, op), 409, "revision_conflict")
	expect(t, call(h, token, http.MethodPost, addPath, "application/json", bytes.Repeat([]byte(" "), 65537)), 413, "too_large")
	expect(t, call(h, token, http.MethodPost, addPath, "application/json", []byte("{}{}")), 400, "invalid_json")
}
