/**
 * Repository checks, grouped so the TypeScript application can be developed
 * with just Node. A complete run also exercises native SQLite and sync code.
 */
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { join } from "node:path";
import { parseArgs } from "node:util";

const root = fileURLToPath(new URL("../", import.meta.url));
const web = join(root, "apps/web");
const host = join(root, "apps/client");
const hub = join(root, "apps/hub");
const installer = join(root, "apps/updater");
const windows = process.platform === "win32";
const python = process.env.JIAYOU_PYTHON || (windows ? "python" : "python3");
const binary = windows ? "homehub.exe" : "homehub";
const artifacts = join(root, ".build");
const { values } = parseArgs({
  options: {
    "web-only": { type: "boolean" },
    "build-web": { type: "boolean" },
    e2e: { type: "boolean" },
  },
});

function run(
  cwd: string,
  command: string,
  args: string[],
  settings: Record<string, string> = {},
) {
  console.log(">", command, ...args);
  const env = { ...process.env, ...settings };
  const useBatch = windows && ["npm", "flutter", "dart"].includes(command);
  if (useBatch) {
    // Only fixed, simple arguments go to .cmd / .bat entry points.
    if (args.some((value) => !/^[a-zA-Z0-9_./=-]+$/.test(value)))
      throw Error("Unexpected batch argument");
    execFileSync(
      process.env.ComSpec || "cmd.exe",
      ["/d", "/c", command, ...args],
      { cwd, env, stdio: "inherit" },
    );
  } else {
    execFileSync(command, args, { cwd, env, stdio: "inherit" });
  }
}

function buildWeb() {
  if (!existsSync(join(web, "node_modules", "typescript", "bin", "tsc"))) {
    run(web, "npm", ["ci", "--no-audit", "--no-fund"]);
  }
  run(web, "npm", ["run", "build"]);
}

function verifyWeb() {
  buildWeb();
  run(web, "npm", ["test"]);
  if (values.e2e) run(web, "npm", ["run", "e2e"]);
  run(root, process.execPath, [
    "--experimental-strip-types",
    "scripts/release_client.ts",
    "check",
  ]);
  run(root, process.execPath, [
    "--experimental-strip-types",
    "--test",
    "scripts/release/client.test.ts",
    "scripts/release/iphone.test.ts",
    "scripts/release/iphone-update.test.ts",
  ]);
}

function verifyNative() {
  mkdirSync(artifacts, { recursive: true });
  run(root, python, ["-I", "-B", "scripts/test_check_sync.py"]);
  for (const folder of [installer, hub]) {
    run(folder, "go", ["test", "-count=1", "./..."]);
    run(folder, "go", ["vet", "./..."]);
  }
  run(installer, "go", ["vet", "./..."], { GOOS: "windows", GOARCH: "amd64" });
  run(
    hub,
    "go",
    ["build", "-trimpath", "-o", join(artifacts, binary), "./cmd/homehub"],
    { CGO_ENABLED: "0" },
  );
  if (!windows)
    run(
      hub,
      "go",
      [
        "build",
        "-trimpath",
        "-o",
        join(artifacts, "homehub.exe"),
        "./cmd/homehub",
      ],
      { CGO_ENABLED: "0", GOOS: "windows", GOARCH: "amd64" },
    );
  run(host, "flutter", ["pub", "get", "--enforce-lockfile"]);
  run(host, "flutter", ["analyze", "--no-pub"]);
  run(host, "flutter", ["test", "--no-pub", "--reporter", "expanded"]);
  run(host, "dart", [
    "run",
    "tool/replication_smoke.dart",
    "../../.build/" + binary,
  ]);
}

try {
  if (values["build-web"]) buildWeb();
  else {
    verifyWeb();
    if (!values["web-only"]) verifyNative();
  }
} catch (error) {
  console.error(error instanceof Error ? error.message : "Verification failed");
  process.exitCode = 1;
}
