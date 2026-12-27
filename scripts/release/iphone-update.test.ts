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

test(
  "a new signed version builds from its own Git tree and is reused without GitHub",
  {
    skip: process.platform === "win32",
  },
  async (t) => {
    // This fixture never runs a build tool or touches a real account or phone.
    const { execFileSync } = await import("node:child_process");
    const {
      mkdtempSync,
      mkdirSync,
      readFileSync,
      writeFileSync,
      copyFileSync,
      rmSync,
    } = await import("node:fs");
    const { join } = await import("node:path");
    const { tmpdir } = await import("node:os");
    const dir = mkdtempSync(join(tmpdir(), "家有 release fixture "));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    for (const path of ["scripts", "apps/web", "apps/client", "release", "bin"])
      mkdirSync(join(dir, path), { recursive: true });
    const git = (...args: string[]) =>
      execFileSync("git", args, { cwd: dir, encoding: "utf8" }).trim();
    git("init", "-q");
    for (const name of ["release_client.ts", "iphone_update.ts"])
      copyFileSync(
        new URL("../" + name, import.meta.url),
        join(dir, "scripts", name),
      );
    writeFileSync(
      join(dir, "scripts/install_iphone.ts"),
      `
    import {readFileSync,appendFileSync} from "node:fs";
    export function installIPhone(path,args,env,run,owner){
      if(path===owner || args[0]!=="--install")throw Error("expected an isolated install");
      appendFileSync(owner+"/installs",readFileSync(path+"/apps/web/source","utf8"));
    }`,
    );
    writeFileSync(join(dir, "release/public-key.txt"), key);
    writeFileSync(join(dir, "apps/client/pubspec.yaml"), "version: 0.5.0+5\n");
    const web = join(dir, "apps/web/source");
    writeFileSync(web, "published\n");
    git("add", "apps", "release", "scripts");
    git(
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.invalid",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "-qm",
      "fixture",
    );
    const next = proof({
      ...manifest,
      source_commit: git("rev-parse", "HEAD"),
    });
    writeFileSync(join(dir, "body"), Buffer.from(next.body, "base64"));
    writeFileSync(join(dir, "signature"), next.signature);
    writeFileSync(web, "work in progress");
    writeFileSync(join(dir, "apps/client/pubspec.yaml"), "version: 0.4.0+4\n");
    writeFileSync(
      join(dir, "bin/gh"),
      `#!/bin/sh
set -eu
case "$2" in
  view) echo v0.5.0 ;;
  download)
    while test "$1" != "--dir"; do shift; done
    cp body "$2/jiayou-update.json"
    cp signature "$2/jiayou-update.json.sig"
    ;;
  *) exit 1;;
esac
`,
      { mode: 0o700 },
    );
    const invoke = (...args: string[]) =>
      execFileSync(
        process.execPath,
        ["--experimental-strip-types", "scripts/iphone_update.ts", ...args],
        {
          cwd: dir,
          env: {
            ...process.env,
            PATH: join(dir, "bin") + ":" + process.env.PATH,
          },
          encoding: "utf8",
          stdio: "pipe",
        },
      );
    assert.match(invoke(), /0\.5\.0/);
    writeFileSync(join(dir, "bin/gh"), "#!/bin/sh\nexit 1\n");
    assert.match(invoke(), /0\.5\.0/);
    assert.equal(readFileSync(web, "utf8"), "work in progress");
    assert.equal(
      readFileSync(join(dir, "installs"), "utf8"),
      "published\npublished\n",
    );
  },
);
