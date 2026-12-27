// Manual GitHub-hosted Windows job only. Never run desktop processes from a
// developer checkout. Downloads and authentication happen in a separate step.
import assert from "node:assert/strict";
import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { createHash, createPublicKey, verify } from "node:crypto";
import { once } from "node:events";
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
} from "node:fs";
import { isAbsolute, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

const env = process.env;
assert(
  process.platform === "win32" &&
    env.GITHUB_ACTIONS === "true" &&
    env.JIAYOU_RUNNER === "github-hosted" &&
    env.GITHUB_REPOSITORY === "lanhas/home-inventory" &&
    env.GITHUB_EVENT_NAME === "workflow_dispatch" &&
    env.GITHUB_REF === "refs/heads/main" &&
    !env.GH_TOKEN &&
    !env.GITHUB_TOKEN,
  "Release handoff is restricted to the GitHub-hosted Windows job without download credentials",
);
assert(env.RUNNER_TEMP && isAbsolute(env.RUNNER_TEMP));
const temporary = env.RUNNER_TEMP;

// Pin the public key embedded in v0.3.0 (9deae67), independently of current main.
const trustedKey = createPublicKey({
  format: "jwk",
  key: {
    kty: "OKP",
    crv: "Ed25519",
    x: Buffer.from(
      "SQO0yxi9rtXbquMgiUKwfBKiFXyDYFmP3OB/nV4pbbg=",
      "base64",
    ).toString("base64url"),
  },
});
const archiveName = "jiayou-windows-x64.zip";
const app = "home_inventory.exe";
const helper = "jiayou-update.exe";
const marker = "jiayou-install.json";
const product = "app.jiayou.homeInventory";

function digest(bytes: Buffer) {
  return createHash("sha256").update(bytes).digest("hex");
}

function release(version: "0.3.0" | "0.4.0", build: 3 | 4) {
  const directory = join(temporary, "v" + version);
  const archive = join(directory, archiveName);
  const manifest = join(directory, "jiayou-update.json");
  const body = readFileSync(manifest);
  const signature = Buffer.from(
    readFileSync(manifest + ".sig", "ascii").trim(),
    "base64",
  );
  assert(
    verify(null, body, trustedKey, signature),
    "Invalid manifest signature for " + version,
  );
  const data = JSON.parse(body.toString("utf8"));
  assert.equal(data.schema, 1);
  assert.equal(data.app, product);
  assert.equal(data.version, version);
  assert.equal(data.build, build);
  const asset = data.assets[archiveName];
  assert(asset.size > 0 && asset.size <= 512 * 1024 * 1024);
  assert.equal(statSync(archive).size, asset.size);
  const file = readFileSync(archive);
  const sha256 = digest(file);
  assert.equal(sha256, asset.sha256);
  assert(
    verify(null, file, trustedKey, Buffer.from(asset.signature, "base64")),
    "Invalid archive signature",
  );
  if (version === "0.3.0") {
    assert.equal(
      sha256,
      "0cfc8eee8b99aa1c80e657025d82be097dd0eabf025458d390ac0ad78cfc0594",
    );
  }
  console.log(
    "PASS signed manifest and archive",
    version,
    "build",
    build,
    "SHA-256",
    sha256,
  );
  return {
    version,
    build,
    archive,
    sha256,
    signature: String(asset.signature),
  };
}

// Authenticate both complete archives before unpacking or starting any PE.
const old = release("0.3.0", 3);
const next = release("0.4.0", 4);
const work = mkdtempSync(join(temporary, "jiayou-handoff-"));
const target = join(work, "Jiayou Desktop");
const executable = join(target, app);
const ready = join(work, "ready.txt");
const copiedHelper = join(work, helper);
const expected = join(work, "expected");

// PowerShell is used only for Windows archive extraction and OS window APIs.
// All path arguments are supplied as environment variables, never interpolated.
function windows(command: string, extra: Record<string, string> = {}) {
  return execFileSync(
    "pwsh.exe",
    [
      "-NoLogo",
      "-NonInteractive",
      "-NoProfile",
      "-Command",
      "$ErrorActionPreference = 'Stop'; " + command,
    ],
    {
      env: { ...env, APP_EXE: executable, ...extra },
      encoding: "utf8",
      timeout: 45_000,
    },
  ).trim();
}

function installed(pkg: ReturnType<typeof release>, reference: string) {
  const contents = readFileSync(join(target, marker));
  assert(
    contents.equals(readFileSync(join(reference, marker))),
    "Unexpected installation marker",
  );
  const layout = JSON.parse(contents.toString("utf8"));
  assert.equal(layout.product, product);
  assert.equal(layout.version, pkg.version);
  assert.equal(layout.build, pkg.build);
  assert(layout.files[app] && layout.files[helper]);
  for (const [name, hash] of Object.entries(layout.files)) {
    assert(!isAbsolute(name) && !name.includes("..") && !name.includes(":"));
    assert.equal(
      digest(readFileSync(join(target, name))),
      hash,
      "Installed bytes differ for " + name,
    );
  }
}

function responsiveWindow(pkg: ReturnType<typeof release>): number {
  const response = windows(String.raw`
    $until = [DateTime]::UtcNow.AddSeconds(30)
    do {
      $client = Get-Process -Name home_inventory -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $env:APP_EXE } | Select-Object -First 1
      if ($client -and $client.MainWindowHandle -ne [IntPtr]::Zero -and $client.Responding) {
        $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($client.Path)
        [pscustomobject]@{
          pid = $client.Id
          version = "$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart)"
          build = $v.FilePrivatePart
        } | ConvertTo-Json -Compress
        return
      }
      Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $until)
    throw 'No responsive desktop window at the original installation path'
  `);
  const info = JSON.parse(response);
  assert.equal(info.version, pkg.version);
  assert.equal(info.build, pkg.build);
  assert(Number.isInteger(info.pid) && info.pid > 0);
  console.log(
    "PASS responsive window at original path",
    info.version,
    "build",
    info.build,
    "PID",
    info.pid,
  );
  return info.pid as number;
}

function running(child: ChildProcess) {
  return child.exitCode === null && child.signalCode === null;
}

async function waitExit(child: ChildProcess, seconds: number) {
  const deadline = Date.now() + seconds * 1000;
  while (running(child) && Date.now() < deadline) await sleep(200);
  assert(!running(child), "Timed out waiting for process " + child.pid);
  assert.equal(
    child.exitCode,
    0,
    "Unexpected process exit for PID " + child.pid,
  );
}

let updater: ChildProcess | undefined;
try {
  windows(
    String.raw`
    Expand-Archive -LiteralPath $env:OLD_ZIP -DestinationPath $env:OLD_DIRECTORY
    Expand-Archive -LiteralPath $env:NEW_ZIP -DestinationPath $env:REFERENCE_ONLY
  `,
    {
      OLD_ZIP: old.archive,
      OLD_DIRECTORY: target,
      NEW_ZIP: next.archive,
      REFERENCE_ONLY: expected,
    },
  );
  installed(old, target);

  const client = spawn(executable, [], { cwd: target, stdio: "ignore" });
  await once(client, "spawn");
  const previousPid = responsiveWindow(old);
  assert.equal(previousPid, client.pid);

  // The 0.3 client copies its own helper out of the directory being replaced.
  // Exercise that same executable and CLI, without passing a release token.
  copyFileSync(join(target, helper), copiedHelper);
  assert(!existsSync(ready));
  updater = spawn(
    copiedHelper,
    [
      "--pid",
      String(previousPid),
      "--target",
      target,
      "--archive",
      next.archive,
      "--sha256",
      next.sha256,
      "--signature",
      next.signature,
    ],
    {
      cwd: work,
      stdio: "ignore",
      env: { ...env, JIAYOU_WEB_READY_FILE: ready },
    },
  );
  await once(updater, "spawn");
  await sleep(750);
  assert(
    running(client) && running(updater),
    "Expected updater to wait for the original process",
  );
  windows(
    String.raw`
    $client = Get-Process -Id $env:OLD_PID
    if ($client.Path -ne $env:APP_EXE -or !$client.CloseMainWindow()) {
      throw 'Failed to close the old application window'
    }
  `,
    { OLD_PID: String(previousPid) },
  );
  await waitExit(client, 20);
  await waitExit(updater, 85);
  installed(next, expected);

  // Only the helper receives the marker path. The new executable must have
  // been launched by it, and the TypeScript app must have loaded a snapshot.
  const deadline = Date.now() + 60_000;
  while (!existsSync(ready) && Date.now() < deadline) await sleep(200);
  const newPid = responsiveWindow(next);
  assert.notEqual(newPid, previousPid);
  assert.equal(readFileSync(ready, "utf8"), "ready");
  console.log(
    "PASS released Windows 0.3.0 helper installed 0.4.0, relaunched and received the TypeScript ready signal",
  );
} finally {
  if (updater && running(updater)) updater.kill();
  windows(String.raw`
    Get-Process -Name home_inventory -ErrorAction SilentlyContinue |
      Where-Object { $_.Path -eq $env:APP_EXE } |
      ForEach-Object { $_.Kill(); [void]$_.WaitForExit(5000) }
  `);
  rmSync(work, {
    recursive: true,
    force: true,
    maxRetries: 8,
    retryDelay: 250,
  });
}
