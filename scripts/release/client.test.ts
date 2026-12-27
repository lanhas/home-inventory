// Run with node --experimental-strip-types --test scripts/release/client.test.ts.
// These checks never need signing keys, repository access or network access.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import {
  checkUpgrade,
  checkWeb,
  clientConfig,
  readConfig,
  validateRun,
  windowsSources,
} from "../release_client.ts";

const root = fileURLToPath(new URL("../../", import.meta.url));
const key = Buffer.alloc(32, 7).toString("base64");
const current = { version: "0.4.0", build: 4, key };

test("strict, stable client and build numbers and a canonical 32-byte public key", () => {
  assert.deepEqual(
    readConfig("name: app\r\nversion: 0.4.0+4\r\nenvironment:\r\n", key),
    current,
  );
  for (const candidate of [
    "0.4.0",
    "04.0.0+4",
    "v0.4.0+4",
    "0.4.0-rc1+4",
    "0.4.0+0",
    "0.4.0+2147483648",
  ]) {
    assert.throws(() => readConfig("version: " + candidate, key));
  }
  for (const invalid of [
    "",
    key + "!",
    key.trim().slice(1),
    Buffer.alloc(33).toString("base64"),
  ]) {
    assert.throws(() => readConfig("version: 0.4.0+4", invalid));
  }
});

test("numeric upgrade ordering protects clients that already installed the latest release", () => {
  checkUpgrade("0.3.0", 3, current);
  checkUpgrade("0.9.10", 15, { ...current, version: "0.10.0", build: 16 });
  for (const previous of ["0.4.0", "0.4.1", "0.5.0", "1.0.0"]) {
    assert.throws(() => checkUpgrade(previous, 3, current));
  }
  for (const build of [4, 5, Number.NaN, -1, 2.5]) {
    assert.throws(() => checkUpgrade("0.3.0", build, current));
  }
});

test("Windows artifacts must originate from the expected manual workflow on main", () => {
  const run = {
    conclusion: "success",
    head_branch: "main",
    head_sha: "a".repeat(40),
    path: ".github/workflows/client-windows.yml",
    event: "workflow_dispatch",
  };
  assert.equal(validateRun(run), run.head_sha);
  for (const change of [
    { conclusion: "failure" },
    { head_branch: "other" },
    { head_sha: "deadbeef" },
    { event: "pull_request" },
    { path: ".github/workflows/other.yml" },
  ])
    assert.throws(() => validateRun({ ...run, ...change }));
  assert.ok(windowsSources.includes("apps/web"));
  assert.ok(windowsSources.includes(run.path));
  assert.ok(windowsSources.includes("apps/client/windows"));
  assert.ok(windowsSources.includes("apps/client/lib"));
  assert.ok(windowsSources.includes("apps/updater"));
  assert.ok(windowsSources.includes("release/public-key.txt"));
});

test("the complete offline document must match on each desktop", () => {
  const expected = Buffer.from("<html>家有</html>\n");
  for (const target of ["Mac", "Windows"]) {
    checkWeb(expected, Buffer.from(expected), target);
    for (const stale of ["", "<html>家有</html>", "<html>家用</html>\n"]) {
      assert.throws(
        () => checkWeb(expected, Buffer.from(stale), target),
        new RegExp(target),
      );
    }
    assert.throws(() => checkWeb(Buffer.alloc(0), Buffer.alloc(0), target));
  }
});

test("config and check work relative to the script, detect drift and update generated config", () => {
  const fixture = mkdtempSync(join(tmpdir(), "家有 release "));
  try {
    const script = join(fixture, "scripts/release_client.ts");
    const output = join(fixture, "apps/client/lib/updates/config.dart");
    mkdirSync(join(fixture, "scripts"));
    mkdirSync(join(fixture, "release"));
    mkdirSync(join(fixture, "apps/client/lib/updates"), { recursive: true });
    copyFileSync(join(root, "scripts/release_client.ts"), script);
    writeFileSync(join(fixture, "release/public-key.txt"), key);
    writeFileSync(
      join(fixture, "apps/client/pubspec.yaml"),
      "version: 0.4.0+4\n",
    );
    const invoke = (command: string) =>
      execFileSync(
        process.execPath,
        ["--experimental-strip-types", script, command],
        {
          cwd: tmpdir(),
          stdio: "pipe",
          encoding: "utf8",
        },
      );
    assert.match(invoke("config"), /PASS 0\.4\.0\+4/);
    assert.equal(readFileSync(output, "utf8"), clientConfig(current));
    assert.match(invoke("check"), /PASS/);
    writeFileSync(output, "mismatched config");
    assert.throws(() => invoke("check"), /Version or trust root mismatch/);
    assert.equal(readFileSync(output, "utf8"), "mismatched config");
    assert.throws(() => invoke("unknown"), /Choose config/);
  } finally {
    rmSync(fixture, { force: true, recursive: true });
  }
});
