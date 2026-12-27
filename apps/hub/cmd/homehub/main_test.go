package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
)

// Use an actual TLS socket and an independent SQLite connection for invitations.
// This is a wire contract test, separate from Dart's three-replica smoke test.
func startTest(t *testing.T, root string) (options, func()) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	var once sync.Once
	ready := make(chan string, 1)
	done := make(chan error, 1)
	o := options{data: root, listen: "127.0.0.1:0"}
	go func() { done <- serve(ctx, o, func(a net.Addr) { ready <- "https://" + a.String() }) }()
	select {
	case o.address = <-ready:
	case err := <-done:
		cancel()
		t.Fatal(err)
	case <-time.After(time.Second * 10):
		cancel()
		t.Fatal("server startup timeout")
	}
	stop := func() {
		once.Do(func() {
			cancel()
			if err := <-done; err != nil {
				t.Error(err)
			}
		})
	}
	t.Cleanup(stop)
	return o, stop
}

func TestHTTPSRestartAndRetry(t *testing.T) {
	root := t.TempDir()
	o, stop := startTest(t, root)
	invite, err := issue(o)
	if err != nil {
		t.Fatal(err)
	}
	data, err := base64.RawURLEncoding.DecodeString(strings.TrimPrefix(invite, "jia1."))
	if err != nil {
		t.Fatal(err)
	}
	var fields invitation
	if err := json.Unmarshal(data, &fields); err != nil {
		t.Fatal(err)
	}
	cert, err := identity(root, false)
	if err != nil {
		t.Fatal(err)
	}
	hash := sha256.Sum256(cert.Certificate[0])
	if fields.Pin != hex.EncodeToString(hash[:]) || fields.URL != o.address || fields.Family == "" {
		t.Fatal("bad pairing information")
	}
	pool := x509.NewCertPool()
	leaf, err := x509.ParseCertificate(cert.Certificate[0])
	if err != nil {
		t.Fatal(err)
	}
	pool.AddCert(leaf)
	transport := &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, ServerName: "homehub.local", MinVersion: tls.VersionTLS12}}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: 10 * time.Second}
	type object = map[string]any
	token := ""
	call := func(method, path string, status int, payload, ct string) []byte {
		t.Helper()
		req, err := http.NewRequest(method, o.address+path, strings.NewReader(payload))
		if err != nil {
			t.Fatal(err)
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if ct != "" {
			req.Header.Set("Content-Type", ct)
		}
		res, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		body, err := io.ReadAll(res.Body)
		if err != nil {
			t.Fatal(err)
		}
		if res.StatusCode != status {
			t.Fatalf("%s: got %d %s", path, res.StatusCode, body)
		}
		return body
	}
	decode := func(body []byte) object {
		t.Helper()
		var result object
		if err := json.Unmarshal(body, &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	call("GET", "/v1/sync/status", 401, "", "")
	pair := fmt.Sprintf(`{"invite":%q,"device_name":"iphone"}`, fields.Invite)
	token = decode(call("POST", "/v1/pair", 200, pair, "application/json"))["token"].(string)
	call("POST", "/v1/pair", 401, pair, "application/json")
	status := decode(call("GET", "/v1/sync/status", 200, "", ""))
	picture, err := base64.StdEncoding.DecodeString("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
	if err != nil {
		t.Fatal(err)
	}
	id := fmt.Sprintf("%x", sha256.Sum256(picture))
	path := "/v1/media/" + id
	payload, _ := json.Marshal(object{"op_id": uuid.NewString(), "family_id": fields.Family, "epoch": status["epoch"], "base_rev": 0, "item": object{"id": uuid.NewString(), "name": "格纹围巾", "category": "衣橱", "subcategory": "围巾", "tags": []string{"冬季"}, "location": "主卧 / 衣柜", "purchased_on": "2026-12-03", "photo_hash": id, "created_at": "2026-12-26T03:00:00.000Z"}})
	call("POST", "/v1/sync/operations", 409, string(payload), "application/json")
	call("PUT", path, 204, string(picture), "image/png")
	original := call("POST", "/v1/sync/operations", 200, string(payload), "application/json")
	stop()
	o, _ = startTest(t, root)
	call("PUT", path, 204, string(picture), "image/png")
	retry := call("POST", "/v1/sync/operations", 200, string(payload), "application/json")
	if !bytes.Equal(original, retry) {
		t.Fatal("repeat did not return the original receipt")
	}
	page := decode(call("GET", "/v1/sync/changes?after=0", 200, "", ""))
	if len(page["changes"].([]any)) != 1 || page["next_seq"].(float64) != 1 {
		t.Fatal("duplicate item")
	}
	if !bytes.Equal(picture, call("GET", path, 200, "", "")) {
		t.Fatal("photo changed")
	}
}

func TestIdentityNeverReplaced(t *testing.T) {
	dir := t.TempDir()
	if _, err := issue(options{data: dir, address: "http://localhost:1111"}); err == nil {
		t.Fatal("plaintext invitation accepted")
	}
	path := filepath.Join(dir, "identity.pem")
	if err := os.WriteFile(path, []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := identity(dir, true); err == nil {
		t.Fatal("corrupt identity was replaced")
	}
}

func Example_version() {
	if err := run([]string{"version"}); err != nil {
		panic(err)
	}
	// Output: 0.5.0
}
