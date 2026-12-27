// Compatibility tests trust the key and exact old updater sources that shipped.
// Allow extra manifest entries (e.g. a separately installed household hub).
import assert from "node:assert/strict";
import { createHash, createPublicKey, verify } from "node:crypto";
import { readFileSync, statSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

export const root = fileURLToPath(new URL("../", import.meta.url));
export const product = "app.jiayou.homeInventory";
export const releaseKey = "SQO0yxi9rtXbquMgiUKwfBKiFXyDYFmP3OB/nV4pbbg=";
const trustedKey = createPublicKey({
  format: "jwk",
  key: {
    kty: "OKP",
    crv: "Ed25519",
    x: Buffer.from(releaseKey, "base64").toString("base64url"),
  },
});

const v3 = {
  version: "0.3.0",
  build: 3,
  commit: "9deae67e8cdeb432944d42b7781cb4d2889cdda5",
  windowsHash:
    "0cfc8eee8b99aa1c80e657025d82be097dd0eabf025458d390ac0ad78cfc0594",
  windowsSignature:
    "zkIrj9zHxDFB1k0mOA3aLtGzV4lzv+L3qQVOXsReU0cZGx2yTSBl5aSatbmbYO4HwiCoEZiAW2G5Vnu5BeMXBA==",
};
const v4 = {
  version: "0.4.0",
  build: 4,
  commit: "c2362349614f9c8540a3327294d69e50d468e40c",
  windowsHash:
    "d09ca214d76af0653a8e8953fde6b14b1ffeba0a561b6ee4f305417f71433220",
  windowsSignature:
    "qC00wvZHrV/kAvvlOQSKPMjokoehtaozOiFXv5c0qpZBa7KWQiAV7UUzaMf4nm8AZrM8XbYWBvMii9IXLcfHDQ==",
};
const v5 = { version: "0.5.0", build: 5 };
export type Version = { version: string; build: number };

export function upgradeOptions(mode: "mac" | "windows" | "handoff") {
  const { values } = parseArgs({
    options: {
      from: { type: "string", default: "v0.4.0" },
      to: { type: "string", default: "v0.5.0" },
      dist: { type: "string" },
      local: { type: "boolean" },
      "baseline-only": { type: "boolean" },
    },
  });
  assert(!values.local || mode === "mac", "--local is for the Mac probe only");
  assert(
    !values["baseline-only"] || mode === "windows",
    "--baseline-only is for the Go harness only",
  );
  assert(
    !values.dist || mode !== "handoff",
    "Use RUNNER_TEMP in the Windows job",
  );
  assert(
    values.from === "v0.3.0" || values.from === "v0.4.0",
    "Invalid --from tag",
  );
  assert(values.to === "v0.4.0" || values.to === "v0.5.0", "Invalid --to tag");
  const from = values.from === "v0.3.0" ? v3 : v4;
  const to = values.to === "v0.4.0" ? v4 : v5;
  assert(from.build < to.build, "Expected a strictly newer release");
  return {
    from,
    to,
    baseline: values.from,
    local: values.local,
    baselineOnly: values["baseline-only"],
    dist: values.dist ? resolve(values.dist) : join(root, "dist"),
  };
}

export function signedAsset(directory: string, release: Version, name: string) {
  const { version, build } = release;
  const folder = join(directory, "v" + version);
  const archive = join(folder, name);
  const manifest = join(folder, "jiayou-update.json");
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
  assert(typeof data.notes === "string" && data.notes.length <= 4000);
  const asset = data.assets[name];
  assert(asset.size > 0 && asset.size <= 512 * 1024 * 1024);
  assert.equal(statSync(archive).size, asset.size);
  const bytes = readFileSync(archive);
  const sha256 = createHash("sha256").update(bytes).digest("hex");
  assert.equal(sha256, asset.sha256);
  assert(
    verify(null, bytes, trustedKey, Buffer.from(asset.signature, "base64")),
    "Invalid archive signature",
  );
  if (name === "jiayou-windows-x64.zip" && "windowsHash" in release) {
    assert.equal(sha256, release.windowsHash);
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
