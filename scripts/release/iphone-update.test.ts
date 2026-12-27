import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import { test } from "node:test";
import { newerTag, verifiedSource } from "../iphone_update.ts";

const { privateKey, publicKey } = generateKeyPairSync("ed25519");
const key = Buffer.from(
  publicKey.export({ format: "jwk" }).x!,
  "base64url",
).toString("base64");
const current = { version: "0.4.0", build: 4, key };
const manifest = {
  app: "app.jiayou.homeInventory",
  schema: 1,
  source_commit: "c".repeat(40),
  version: "0.5.0",
  build: 5,
};

function proof(data: object) {
  const bytes = Buffer.from(JSON.stringify(data) + "\n");
  return {
    body: bytes.toString("base64"),
    signature: sign(null, bytes, privateKey).toString("base64"),
  };
}

test("iPhone update accepts a signed release source commit and rejects a modified proof", () => {
  const original = proof(manifest);
  assert.deepEqual(verifiedSource(original, key), {
    version: "0.5.0",
    build: 5,
    key,
    commit: manifest.source_commit,
  });
  const changed = proof({ ...manifest, source_commit: "d".repeat(40) });
  assert.throws(
    () => verifiedSource({ ...original, body: changed.body }, key),
    /signature/,
  );
  assert.throws(() => verifiedSource({ ...original, signature: "" }, key));
});

test("even a valid signature cannot authorize the wrong product or a mutable source", () => {
  for (const invalid of [
    { source_commit: undefined },
    { source_commit: "HEAD" },
    { source_commit: "a".repeat(39) },
    { source_commit: "../.." },
    { app: "somewhere.else" },
    { schema: 2 },
    { version: "0.5.0-beta" },
    { build: 0 },
    { build: 2147483648 },
  ]) {
    assert.throws(() =>
      verifiedSource(proof({ ...manifest, ...invalid }), key),
    );
  }
});

test("the shortcut never selects an old release or mistakes 0.10 for 0.1", () => {
  for (const tag of ["v0.4.0", "v0.3.99", "v0.2.0"])
    assert.equal(newerTag(tag, current), false);
  for (const tag of ["v0.4.1", "v0.10.0", "v1.0.0"])
    assert.equal(newerTag(tag, current), true);
  for (const tag of ["main", "v0.4.0-rc", "v00.4.1", "v0.4.1/.."])
    assert.throws(() => newerTag(tag, current));
});
