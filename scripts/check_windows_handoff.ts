// Manual GitHub-hosted Windows job only. Never run desktop processes from a
// developer checkout. Downloads and authentication happen in a separate step.
import assert from "node:assert/strict";
import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { createHash } from "node:crypto";
import { product, signedAsset, upgradeOptions } from "./upgrade_releases.ts";
import { once } from "node:events";
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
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

const archiveName = "jiayou-windows-x64.zip";
const app = "home_inventory.exe";
const helper = "jiayou-update.exe";
const marker = "jiayou-install.json";
const { from, to } = upgradeOptions("handoff");

function digest(bytes: Buffer) {
  return createHash("sha256").update(bytes).digest("hex");
}

// Authenticate both complete archives before unpacking or starting any PE.
const old = signedAsset(temporary, from, archiveName);
const next = signedAsset(temporary, to, archiveName);
const work = mkdtempSync(join(temporary, "jiayou-handoff-"));
const target = join(work, "Jiayou Desktop");
const executable = join(target, app);
const ready = join(work, "ready.txt");
const oldReady = join(work, "old-ready.txt");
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

function installed(pkg: ReturnType<typeof signedAsset>, reference: string) {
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

function responsiveWindow(pkg: ReturnType<typeof signedAsset>): number {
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

async function waitReady(file: string, version: string) {
  const deadline = Date.now() + 60_000;
  while (!existsSync(file) && Date.now() < deadline) await sleep(200);
  assert(existsSync(file), "No TypeScript startup signal for " + version);
  assert.equal(readFileSync(file, "utf8"), "ready");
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

  const client = spawn(executable, [], {
    cwd: target,
    stdio: "ignore",
    env: { ...env, JIAYOU_WEB_READY_FILE: oldReady },
  });
  await once(client, "spawn");
  const previousPid = responsiveWindow(old);
  assert.equal(previousPid, client.pid);

  // 0.3 predates the WebView2 startup signal.
  if (old.build >= 4) await waitReady(oldReady, old.version);

  // The old client copies its own helper out of the directory being replaced.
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
  await waitReady(ready, next.version);
  const newPid = responsiveWindow(next);
  assert.notEqual(newPid, previousPid);
  console.log(
    "PASS released Windows " +
      old.version +
      " helper installed " +
      next.version +
      ", relaunched and received the TypeScript ready signal",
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
