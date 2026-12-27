// Run on the signing Mac with Node >=22.18 and Go >=1.24.
// node --experimental-strip-types scripts/check_windows_upgrade.ts
// No new updater implementation is involved in the compatibility check.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  releaseKey,
  root,
  signedAsset,
  upgradeOptions,
} from "./upgrade_releases.ts";

// Defaults to v0.4.0 -> v0.5.0. Pass --from=v0.3.0 --to=v0.4.0 to replay
// the previous upgrade. --baseline-only needs just the original signed ZIP.
const {
  from,
  to,
  baseline: tag,
  baselineOnly,
  dist,
} = upgradeOptions("windows");
const archive = "jiayou-windows-x64.zip";

function git(...args: string[]): string {
  return execFileSync("git", args, { cwd: root, encoding: "utf8" });
}

// Use the updater sources that actually shipped, irrespective of HEAD.
assert.equal(
  git("rev-parse", tag + "^{commit}").trim(),
  from.commit,
  "Unexpected updater source",
);
const key = git("show", tag + ":release/public-key.txt").trim();
assert.equal(key, releaseKey);
const original = {
  path: join(dist, tag, archive),
  sha256: from.windowsHash,
  signature: from.windowsSignature,
  version: from.version,
  build: from.build,
};

function candidate() {
  const pkg = signedAsset(dist, to, archive);
  return { ...pkg, path: pkg.archive };
}

// Compile this adapter alongside the unmodified old sources. The launch
// callback verifies the installed tree. It never executes a Windows binary.
const harness = String.raw`package main

import (
  "encoding/json"
  "errors"
  "os"
  "path/filepath"
  "slices"
  "testing"
)

type asset struct {
  Path, Sha256, Signature, Version string
  Build uint64
}

func TestReleasedInstaller(t *testing.T) {
  var plan struct { Key string; Old asset; New *asset }
  body, err := os.ReadFile("plan.json")
  if err != nil { t.Fatal(err) }
  if err := json.Unmarshal(body, &plan); err != nil { t.Fatal(err) }
  releaseKey = plan.Key
  dir := filepath.Join(t.TempDir(), "原版 Windows client")
  if err := os.Mkdir(dir, 0700); err != nil { t.Fatal(err) }
  old := plan.Old
  if err := unpack(old.Path, old.Sha256, old.Signature, dir); err != nil { t.Fatal(err) }

  expect := func(location string, want asset) {
    t.Helper()
    if location != dir { t.Fatalf("unexpected installation directory %s", location) }
    got, err := inspect(location)
    expected, versionErr := version(want.Version, want.Build)
    if err != nil || versionErr != nil || !slices.Equal(got, expected) {
      t.Fatalf("installed version %v, expected %s+%d: %v", got, want.Version, want.Build, err)
    }
  }
  expect(dir, old)
  if err := install(dir, old.Path, old.Sha256, old.Signature, func(string) error {
    t.Fatal("replayed the installed release")
    return nil
  }); err == nil { t.Fatal("expected rejection of duplicate version") }
  expect(dir, old)
  t.Logf("PASS signed %s extracted, duplicate installation rejected", old.Version)
  if plan.New == nil { return }

  next := plan.New
  for _, rollback := range []bool{true, false} {
    calls := 0
    err := install(dir, next.Path, next.Sha256, next.Signature, func(location string) error {
      calls++
      if rollback && calls == 2 {
        expect(location, old)
        return nil
      }
      expect(location, *next)
      for _, file := range []string{"assets/jiayou.html", "notices/WebView2-LICENSE.txt"} {
        path := filepath.Join(location, "data", "flutter_assets", file)
        if info, err := os.Stat(path); err != nil || info.Size() == 0 {
          t.Fatalf("missing packaged TypeScript app or notice: %s", file)
        }
      }
      if rollback { return errors.New("simulated start failure") }
      return nil
    })
    if rollback {
      if err == nil || calls != 2 { t.Fatalf("expected rollback, calls=%d, err=%v", calls, err) }
      expect(dir, old)
      t.Logf("PASS simulated startup failure restored %s", old.Version)
    } else {
      if err != nil || calls != 1 { t.Fatalf("expected one restart, calls=%d, err=%v", calls, err) }
      expect(dir, *next)
      t.Logf("PASS original %s Windows installer accepted %s and requested restart at original path", old.Version, next.Version)
    }
  }
}
`;

const work = mkdtempSync(join(tmpdir(), "jiayou-previous-installer-"));
try {
  for (const file of ["go.mod", "install.go", "package.go"]) {
    writeFileSync(join(work, file), git("show", tag + ":apps/updater/" + file));
  }
  writeFileSync(
    join(work, "plan.json"),
    JSON.stringify({
      key,
      old: original,
      new: baselineOnly ? null : candidate(),
    }),
  );
  writeFileSync(join(work, "upgrade_test.go"), harness);
  execFileSync(
    "go",
    ["test", "-count=1", "-v", "-run", "^TestReleasedInstaller$", "."],
    {
      cwd: work,
      stdio: "inherit",
      env: {
        ...process.env,
        GOWORK: "off",
        GOPROXY: "off",
        GOTOOLCHAIN: "local",
      },
    },
  );
} finally {
  rmSync(work, { recursive: true, force: true });
}
