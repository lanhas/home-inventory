// Command homehub serves one household. The console and Windows service share
// exactly the same listener, identity and durable data layout.
package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"homeinventory/hub/internal/hub"
)

//go:embed VERSION.txt
var version string

type options struct {
	data, listen, address            string
	requireExisting, requireIdentity bool
}
type invitation struct {
	URL    string `json:"url"`
	Pin    string `json:"pin"`
	Family string `json:"family_id"`
	Invite string `json:"invite"`
}

func main() {
	if err := run(os.Args[1:]); err != nil {
		log.Fatal(err)
	}
}
func run(args []string) error {
	if len(args) == 0 {
		return errors.New("usage: homehub version | init-db|check-db [-data DIR] | serve [-data DIR] [-listen :8443] [-require-existing] [-require-identity] | invite [-data DIR] -address https://HOST:8443")
	}
	if args[0] == "version" {
		if len(args) != 1 {
			return errors.New("usage: homehub version")
		}
		fmt.Println(strings.TrimSpace(version))
		return nil
	}
	var o options
	f := flag.NewFlagSet(args[0], flag.ContinueOnError)
	f.StringVar(&o.data, "data", "./family-data", "household directory")
	f.StringVar(&o.listen, "listen", ":8443", "listening address")
	f.StringVar(&o.address, "address", "", "client-facing HTTPS URL for the invitation")
	if args[0] == "serve" {
		f.BoolVar(&o.requireExisting, "require-existing", false, "require a valid existing database and writable storage")
		f.BoolVar(&o.requireIdentity, "require-identity", false, "fail if the host certificate and key are missing")
	}
	if err := f.Parse(args[1:]); err != nil {
		return err
	}
	if f.NArg() != 0 {
		return fmt.Errorf("unexpected arguments: %v", f.Args())
	}
	dir, err := filepath.Abs(o.data)
	if err != nil {
		return err
	}
	o.data = dir
	switch args[0] {
	case "init-db", "check-db":
		if args[0] == "init-db" {
			h, err := hub.Open(dir)
			if err != nil {
				return err
			}
			if err := h.Close(); err != nil {
				return err
			}
		}
		if err := hub.CheckDatabase(dir); err != nil {
			return err
		}
		fmt.Printf("OK database=%s schema=1 quick_check=ok\n", filepath.Join(dir, "inventory.sqlite"))
		return nil
	case "serve":
		return runService(o)
	case "invite":
		result, err := issue(o)
		if err != nil {
			return err
		}
		fmt.Println(result)
		return nil
	default:
		return fmt.Errorf("unknown command %q", args[0])
	}
}

func issue(o options) (string, error) {
	u, err := url.Parse(o.address)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return "", errors.New("use -address https://LAN_IP:8443 (no path, credentials or query)")
	}
	if u.Port() != "" {
		if port, e := strconv.Atoi(u.Port()); e != nil || port < 1 || port > 65535 {
			return "", errors.New("invalid port")
		}
	}
	cert, err := identity(o.data, false)
	if err != nil {
		return "", fmt.Errorf("start serve with this data directory first: %w", err)
	}
	h, err := hub.OpenExisting(o.data)
	if err != nil {
		return "", err
	}
	defer h.Close()
	token, err := h.Invite()
	if err != nil {
		return "", err
	}
	digest := sha256.Sum256(cert.Certificate[0])
	b, err := json.Marshal(invitation{strings.TrimSuffix(o.address, "/"), hex.EncodeToString(digest[:]), h.FamilyID(), token})
	if err != nil {
		return "", err
	}
	return "jia1." + base64.RawURLEncoding.EncodeToString(b), nil
}

// Keep certificate and key in one file. Publish without replacing an existing
// identity, even if two instances start simultaneously.
func identity(dir string, create bool) (tls.Certificate, error) {
	path := filepath.Join(dir, "identity.pem")
	raw, err := os.ReadFile(path)
	if err == nil {
		return tls.X509KeyPair(raw, raw)
	}
	if !create || !os.IsNotExist(err) {
		return tls.Certificate{}, err
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return tls.Certificate{}, err
	}
	now := time.Now()
	tmpl := &x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: "Home Inventory Hub"}, DNSNames: []string{"homehub.local"}, NotBefore: now.Add(-time.Hour), NotAfter: now.AddDate(10, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return tls.Certificate{}, err
	}
	keyBytes, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return tls.Certificate{}, err
	}
	bundle := append(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyBytes})...)
	tmp, err := os.CreateTemp(dir, ".identity-*")
	if err != nil {
		return tls.Certificate{}, err
	}
	defer os.Remove(tmp.Name())
	if _, err = tmp.Write(bundle); err == nil {
		err = tmp.Sync()
	}
	if e := tmp.Close(); err == nil {
		err = e
	}
	if err != nil {
		return tls.Certificate{}, err
	}
	if err = os.Link(tmp.Name(), path); err != nil && !os.IsExist(err) {
		return tls.Certificate{}, err
	}
	return identity(dir, false)
}

func console(o options) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	return serve(ctx, o, func(addr net.Addr) { log.Printf("家有主机 HTTPS %s · %s", addr, o.data) })
}
func serve(ctx context.Context, o options, ready func(net.Addr)) error {
	var h *hub.Hub
	var err error
	if o.requireExisting {
		// Fail before opening a socket or generating a first-run certificate.
		if err := hub.CheckDatabase(o.data); err != nil {
			return fmt.Errorf("check existing database: %w", err)
		}
		h, err = hub.OpenExisting(o.data)
		if err != nil {
			return err
		}
		defer h.Close()
		if err := h.CheckWritable(); err != nil {
			return fmt.Errorf("check storage permissions: %w", err)
		}
	} else if err := os.MkdirAll(o.data, 0700); err != nil {
		return err
	}
	listener, err := net.Listen("tcp", o.listen)
	if err != nil {
		return err
	}
	defer listener.Close()
	cert, err := identity(o.data, !o.requireIdentity)
	if err != nil {
		return err
	}
	if !o.requireExisting {
		h, err = hub.Open(o.data)
		if err != nil {
			return err
		}
		defer h.Close()
	}
	server := &http.Server{Handler: h.Handler(), ReadHeaderTimeout: 8 * time.Second, ReadTimeout: 2 * time.Minute, WriteTimeout: 2 * time.Minute, IdleTimeout: 40 * time.Second, MaxHeaderBytes: 16 << 10,
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12}}
	done := make(chan error, 1)
	go func() { done <- server.ServeTLS(listener, "", "") }()
	ready(listener.Addr())
	select {
	case err := <-done:
		return err
	case <-ctx.Done():
		closing, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		if err := server.Shutdown(closing); err != nil {
			_ = server.Close()
			return err
		}
		err := <-done
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	}
}
