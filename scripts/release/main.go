// Command release keeps the update signing key local to the publishing machine.
package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"strings"
)

const publicPath = "release/public-key.txt"
const privatePath = ".local/release/ed25519.key"

func createKey() error {
	if _, err := os.Stat(publicPath); !os.IsNotExist(err) {
		return errors.New("public key already exists; never replace it for an existing app")
	}
	if err := os.MkdirAll(".local/release", 0700); err != nil {
		return err
	}
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	if err = exclusive(privatePath, priv.Seed(), 0600); err != nil {
		return err
	}
	return exclusive(publicPath, []byte(base64.StdEncoding.EncodeToString(pub)+"\n"), 0644)
}

func exclusive(path string, data []byte, mode os.FileMode) error {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err = f.Write(data); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

func sign(file string) error {
	key, err := os.ReadFile(privatePath)
	if err != nil || len(key) != ed25519.SeedSize {
		return errors.New("missing or invalid local release signing key")
	}
	priv := ed25519.NewKeyFromSeed(key)
	encoded, err := os.ReadFile(publicPath)
	if err != nil {
		return err
	}
	pub, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(encoded)))
	if err != nil || !bytes.Equal(pub, priv.Public().(ed25519.PublicKey)) {
		return errors.New("signing key mismatch")
	}
	payload, err := os.ReadFile(file)
	if err != nil {
		return err
	}
	fmt.Println(base64.StdEncoding.EncodeToString(ed25519.Sign(priv, payload)))
	return nil
}
func main() {
	var err error
	switch {
	case len(os.Args) == 2 && os.Args[1] == "init":
		err = createKey()
	case len(os.Args) == 3 && os.Args[1] == "sign":
		err = sign(os.Args[2])
	default:
		err = errors.New("usage: release init | release sign FILE")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
