//go:build windows

package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

// The simulated desktop process is this very test executable, copied into the
// temporary package. Only Windows starts it. No Flutter profile is opened.
func TestMain(m *testing.M) {
	if filepath.Base(os.Args[0]) == app && os.Getenv("JIAYOU_TEST_HANDOFF") == "1" {
		if len(os.Args) == 2 && os.Args[1] == "old" {
			io.Copy(io.Discard, os.Stdin) // Keep the old executable locked until closed.
			os.Exit(0)
		}
		data, err := os.ReadFile(marker)
		if err != nil || os.WriteFile(filepath.Join("..", "restarted.json"), data, 0600) != nil {
			os.Exit(2)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func TestWindowsProcessHandoff(t *testing.T) {
	self, err := os.Executable()
	must(t, err)
	executable, err := os.ReadFile(self)
	must(t, err)
	withRunner := func(files map[string][]byte) map[string][]byte {
		files[app] = executable
		var inv inventory
		must(t, json.Unmarshal(files[marker], &inv))
		inv.Files[app] = fmt.Sprintf("%x", sha256.Sum256(executable))
		files[marker], err = json.Marshal(inv)
		must(t, err)
		return files
	}
	dir := t.TempDir()
	target := filepath.Join(dir, "家有 进程验证")
	for name, body := range withRunner(fixture(t, "0.9.0", 3)) {
		write(t, target, name, body)
	}
	archive, hash, sig := bundle(t, withRunner(fixture(t, "0.10.0", 4)))
	// Compile a disposable helper trusting this test's ephemeral key only.
	bin := filepath.Join(dir, helper)
	if out, err := exec.Command("go", "build", "-buildvcs=false", "-ldflags", "-H=windowsgui -X main.releaseKey="+releaseKey, "-o", bin, ".").CombinedOutput(); err != nil {
		t.Fatalf("build helper: %v: %s", err, out)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 65*time.Second)
	defer cancel()
	t.Setenv("JIAYOU_TEST_HANDOFF", "1")
	old := exec.CommandContext(ctx, filepath.Join(target, app), "old")
	old.Dir = target
	pipe, err := old.StdinPipe()
	must(t, err)
	must(t, old.Start())
	updater := exec.CommandContext(ctx, bin, "--pid", strconv.Itoa(old.Process.Pid), "--target", target,
		"--archive", archive, "--sha256", hash, "--signature", sig)
	updater.Dir = dir
	must(t, updater.Start())
	time.Sleep(500 * time.Millisecond)
	must(t, pipe.Close())
	must(t, old.Wait())
	must(t, updater.Wait())
	checkVersion(t, target, 0, 10, 0, 4)
	body, err := os.ReadFile(filepath.Join(dir, "restarted.json"))
	must(t, err)
	var loaded inventory
	must(t, json.Unmarshal(body, &loaded))
	if loaded.Build != 4 {
		t.Fatal("wrong copy restarted")
	}
}
