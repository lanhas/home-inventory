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
  "public iPhone shortcut in an isolated checkout",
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
      existsSync,
      renameSync,
    } = await import("node:fs");
    const { join } = await import("node:path");
    const { tmpdir } = await import("node:os");
    const dir = mkdtempSync(join(tmpdir(), "家有 release fixture "));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    for (const path of ["scripts", "apps/web", "apps/client", "release", "bin"])
      mkdirSync(join(dir, path), { recursive: true });
    const env = {
      PATH: process.env.PATH,
      HOME: dir,
      GIT_CONFIG_GLOBAL: "/dev/null",
      GIT_CONFIG_NOSYSTEM: "1",
    };
    const realGit = execFileSync("which", ["git"], {
      encoding: "utf8",
      env,
    }).trim();
    const git = (...args: string[]) =>
      execFileSync(realGit, args, { cwd: dir, env, encoding: "utf8" }).trim();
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
    const latest = {
      draft: false,
      prerelease: false,
      tag_name: "v0.5.0",
      assets: [
        {
          id: 31,
          state: "uploaded",
          name: "jiayou-update.json",
          url: "https://example.invalid/must-not-follow",
        },
        { id: 33, state: "uploaded", name: "jiayou-update.json.sig" },
        { id: 37, state: "uploaded", name: "homehub-windows-x64.zip" },
      ],
    };
    const metadata = (patch: object = {}) =>
      writeFileSync(
        join(dir, "latest"),
        JSON.stringify({ ...latest, ...patch }),
      );
    metadata();
    const cdn =
      "https://release-assets.githubusercontent.com/fixture?private-marker";
    writeFileSync(join(dir, "redirect"), cdn);
    writeFileSync(join(dir, "bin/gh"), "#!/bin/sh\ntouch called-gh\nexit 1\n", {
      mode: 0o700,
    });
    writeFileSync(
      join(dir, "bin/curl"),
      String.raw`#!/usr/bin/env node
const fs = require("node:fs"), assert = require("node:assert/strict");
const args = process.argv.slice(2);
assert.deepEqual(args.slice(0,5), ["-q","--proto","=https","--proto-redir","=https"]);
assert(!args.includes("-L") && !args.includes("--location"));
assert(!args.join(" ").includes("private-marker"));
assert(!args.join(" ").toLowerCase().includes("authorization"));
assert(!process.env.GH_TOKEN && !process.env.GITHUB_TOKEN && !process.env.CURL_HOME);
const url = JSON.parse(fs.readFileSync(0,"utf8").split(" = ")[1]);
const prefix = "https://api.github.com/repos/lanhas/home-inventory/releases/";
const path = args[args.indexOf("--output")+1];
const send = (source) => {fs.copyFileSync(source,path); process.stdout.write("200\n");};
fs.appendFileSync("requests",url+"\n");
if (fs.existsSync("offline")) process.exit(22);
if (url===prefix+"latest") {
  assert(args.includes("Accept: application/vnd.github+json"));
  send("latest");
} else if (url===prefix+"assets/31") {
  assert(args.includes("Accept: application/octet-stream"));
  process.stdout.write("302\n"+fs.readFileSync("redirect","utf8"));
} else if (url==="https://release-assets.githubusercontent.com/fixture?private-marker") {
  send("body");
} else if(url===prefix+"assets/33") {
  send("signature");
} else process.exit(1);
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
            ...env,
            PATH: join(dir, "bin") + ":" + process.env.PATH,
            GH_TOKEN: "fake",
            GITHUB_TOKEN: "fake",
            CURL_HOME: dir,
            GIT_ASKPASS: "must-not-run",
          },
          encoding: "utf8",
          stdio: "pipe",
        },
      );

    await t.test("skip old or equal tags before requesting assets", () => {
      for (const tag_name of ["v0.3.0", "v0.4.0"]) {
        metadata({ tag_name, assets: [] });
        assert.match(invoke("--check"), /无需升级/);
      }
      assert.deepEqual(
        readFileSync(join(dir, "requests"), "utf8").trim().split("\n"),
        Array(2).fill(
          "https://api.github.com/repos/lanhas/home-inventory/releases/latest",
        ),
      );
    });
    await t.test(
      "reject draft, prerelease, missing, duplicate or nonnumeric asset IDs",
      () => {
        for (const patch of [
          { draft: true },
          { prerelease: true },
          { assets: [] },
          { assets: [...latest.assets, latest.assets[0]] },
          { assets: [{ ...latest.assets[0], id: "../bad" }, latest.assets[1]] },
        ]) {
          metadata(patch);
          assert.throws(() => invoke("--check"), /正式版/);
        }
        metadata();
      },
    );
    await t.test(
      "reject redirects with unsafe destinations or embedded credentials",
      () => {
        for (const bad of [
          "http://objects.githubusercontent.com/file",
          "https://objects.githubusercontent.com.evil.invalid/file",
          "https://credential@objects.githubusercontent.com/file",
          "https://objects.githubusercontent.com:8080/file",
        ]) {
          writeFileSync(join(dir, "redirect"), bad);
          assert.throws(() => invoke("--check"), /下载地址无效/);
          assert(!readFileSync(join(dir, "requests"), "utf8").includes(bad));
        }
        writeFileSync(join(dir, "redirect"), cdn);
      },
    );
    await t.test(
      "check the tagged manifest and exact signed bytes before any install",
      () => {
        metadata({ tag_name: "v0.5.1" });
        assert.throws(() => invoke("--check"), /标签和签名清单不一致/);
        metadata();
        writeFileSync(join(dir, "body"), "damaged");
        assert.throws(() => invoke("--check"), /signature/);
        writeFileSync(join(dir, "body"), Buffer.from(next.body, "base64"));
        assert.match(invoke("--check"), /已验证的新版本/);
        assert(!existsSync(join(dir, "installs")));
        assert(!existsSync(join(dir, ".local/iphone-release.json")));
      },
    );
    await t.test(
      "reuse an existing signed commit without changing the working tree",
      () => {
        assert.match(invoke(), /0\.5\.0/);
        assert.equal(readFileSync(web, "utf8"), "work in progress");
        assert(!existsSync(join(dir, ".local/iphone-releases.git")));
      },
    );

    // Move the fixture's Git objects out of the checkout. Only the test shim
    // rewrites the fixed public fetch to this local remote. No network is used.
    git("tag", "v0.5.0");
    renameSync(join(dir, ".git"), join(dir, "origin.git"));
    git("init", "-q");
    rmSync(join(dir, ".local/iphone-release.json"));
    writeFileSync(
      join(dir, "bin/git"),
      `#!/usr/bin/env node
const fs = require("node:fs"), assert = require("node:assert/strict");
const args = process.argv.slice(2);
if (args.includes("fetch")) {
  assert(!process.env.GH_TOKEN && !process.env.GITHUB_TOKEN && !process.env.GIT_ASKPASS);
  assert.equal(process.env.GIT_TERMINAL_PROMPT,"0");
  assert.equal(process.env.GIT_CONFIG_GLOBAL,"/dev/null");
  assert.equal(process.env.GIT_CONFIG_NOSYSTEM,"1");
  assert.equal(process.env.GIT_ALLOW_PROTOCOL,"https");
  assert(args.includes("credential.helper=") && args.includes("http.followRedirects=false"));
  assert.equal(args.at(-2),"https://github.com/lanhas/home-inventory.git");
  assert(args.at(-1).startsWith("refs/tags/v0.5.0:refs/jiayou/releases/"));
  fs.appendFileSync("fetches","1");
  if (fs.existsSync("offline")) process.exit(1);
  args[args.length-2]=require("node:url").pathToFileURL(process.cwd()+"/origin.git").href;
  process.env.GIT_ALLOW_PROTOCOL="file";
}
const result = require("node:child_process").spawnSync(${JSON.stringify(realGit)},args,{stdio:"inherit"});
process.exit(result.status??1);
`,
      { mode: 0o700 },
    );
    await t.test(
      "moved tag cannot authorize a commit different from the signed source",
      () => {
        const wrong = proof({ ...manifest, source_commit: "d".repeat(40) });
        writeFileSync(join(dir, "body"), Buffer.from(wrong.body, "base64"));
        writeFileSync(join(dir, "signature"), wrong.signature);
        assert.throws(() => invoke(), /源码与正式版签名不一致/);
        assert(!existsSync(join(dir, ".local/iphone-release.json")));
        rmSync(join(dir, ".local/iphone-releases.git"), { recursive: true });
        writeFileSync(join(dir, "body"), Buffer.from(next.body, "base64"));
        writeFileSync(join(dir, "signature"), next.signature);
      },
    );
    await t.test(
      "fetch anonymously once and reuse the verified commit for offline renewal",
      () => {
        assert.match(invoke(), /0\.5\.0/);
        writeFileSync(join(dir, "offline"), "");
        assert.match(invoke(), /0\.5\.0/);
        const requests = readFileSync(join(dir, "requests"), "utf8");
        assert.match(invoke("--renew"), /0\.5\.0/);
        assert.equal(readFileSync(join(dir, "requests"), "utf8"), requests);
        assert.equal(readFileSync(join(dir, "fetches"), "utf8"), "11");
        assert.equal(
          readFileSync(join(dir, "installs"), "utf8"),
          "published\n".repeat(4),
        );
        assert.equal(readFileSync(web, "utf8"), "work in progress");
        assert(!existsSync(join(dir, "called-gh")));
      },
    );
  },
);
