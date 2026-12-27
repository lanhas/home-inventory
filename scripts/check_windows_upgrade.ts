// Run on the signing Mac with Node >=22.18 and Go >=1.24.
// node --experimental-strip-types scripts/check_windows_upgrade.ts
// No new updater implementation is involved in the compatibility check.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createPublicKey, verify } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const archive = 'jiayou-windows-x64.zip';
const tag = 'v0.3.0';
const baselineOnly = process.argv[2] === '--baseline-only';
assert(process.argv.length === (baselineOnly ? 3 : 2), 'Expected no flags or --baseline-only');

function git(...args: string[]): string {
  return execFileSync('git', args, { cwd: root, encoding: 'utf8' });
}

// Fail closed if the release tag is missing or was moved. Run
// git fetch origin tag v0.3.0 in shallow CI checkouts before using this test.
assert.equal(git('rev-parse', tag + '^{commit}').trim(),
  '9deae67e8cdeb432944d42b7781cb4d2889cdda5', 'Unexpected updater source');
const key = git('show', tag + ':release/public-key.txt').trim();
const verifier = createPublicKey({
  key: { kty: 'OKP', crv: 'Ed25519', x: Buffer.from(key, 'base64').toString('base64url') },
  format: 'jwk',
});

interface Package {
  path: string;
  sha256: string;
  signature: string;
  build: number;
}

// These are the published 0.3.0 asset's public checksum and signature. Pin
// them here so that only the original ZIP is needed to recreate an old install.
const original: Package = {
  path: join(root, 'dist', tag, archive),
  sha256: '0cfc8eee8b99aa1c80e657025d82be097dd0eabf025458d390ac0ad78cfc0594',
  signature: 'zkIrj9zHxDFB1k0mOA3aLtGzV4lzv+L3qQVOXsReU0cZGx2yTSBl5aSatbmbYO4HwiCoEZiAW2G5Vnu5BeMXBA==',
  build: 3,
};

function candidate(): Package {
  const folder = join(root, 'dist', 'v0.4.0');
  const manifest = join(folder, 'jiayou-update.json');
  const body = readFileSync(manifest);
  const signature = Buffer.from(readFileSync(manifest + '.sig', 'ascii').trim(), 'base64');
  assert(verify(null, body, verifier, signature), 'The previous client would reject this manifest');
  const data = JSON.parse(body.toString('utf8'));
  assert.equal(data.schema, 1);
  assert.equal(data.app, 'app.jiayou.homeInventory');
  assert.equal(data.version, '0.4.0');
  assert(Number.isSafeInteger(data.build) && data.build > original.build);
  const { sha256, signature: assetSignature, size } = data.assets[archive];
  const path = join(folder, archive);
  assert.equal(readFileSync(path).length, size);
  return { path, sha256, signature: assetSignature, build: data.build };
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
  Path, Sha256, Signature string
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

  expect := func(location string, minor, build uint64) {
    t.Helper()
    if location != dir { t.Fatalf("unexpected installation directory %s", location) }
    got, err := inspect(location)
    if err != nil || !slices.Equal(got, []uint64{0, minor, 0, build}) {
      t.Fatalf("installed version %v, expected 0.%d.0+%d: %v", got, minor, build, err)
    }
  }
  expect(dir, 3, old.Build)
  if err := install(dir, old.Path, old.Sha256, old.Signature, func(string) error {
    t.Fatal("replayed the installed release")
    return nil
  }); err == nil { t.Fatal("expected rejection of duplicate version") }
  expect(dir, 3, old.Build)
  t.Log("PASS signed 0.3.0 extracted, duplicate installation rejected")
  if plan.New == nil { return }

  next := plan.New
  for _, rollback := range []bool{true, false} {
    calls := 0
    err := install(dir, next.Path, next.Sha256, next.Signature, func(location string) error {
      calls++
      if rollback && calls == 2 {
        expect(location, 3, old.Build)
        return nil
      }
      expect(location, 4, next.Build)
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
      expect(dir, 3, old.Build)
      t.Log("PASS simulated startup failure restored 0.3.0")
    } else {
      if err != nil || calls != 1 { t.Fatalf("expected one restart, calls=%d, err=%v", calls, err) }
      expect(dir, 4, next.Build)
      t.Log("PASS original 0.3.0 Windows installer accepted 0.4.0 and requested restart at original path")
    }
  }
}
`;

const work = mkdtempSync(join(tmpdir(), 'jiayou-previous-installer-'));
try {
  for (const file of ['go.mod', 'install.go', 'package.go']) {
    writeFileSync(join(work, file), git('show', tag + ':apps/updater/' + file));
  }
  writeFileSync(join(work, 'plan.json'), JSON.stringify({
    key, old: original, new: baselineOnly ? null : candidate(),
  }));
  writeFileSync(join(work, 'upgrade_test.go'), harness);
  execFileSync('go', ['test', '-count=1', '-v', '-run', '^TestReleasedInstaller$', '.'], {
    cwd: work,
    stdio: 'inherit',
    env: { ...process.env, GOWORK: 'off', GOPROXY: 'off', GOTOOLCHAIN: 'local' },
  });
} finally {
  rmSync(work, { recursive: true, force: true });
}
