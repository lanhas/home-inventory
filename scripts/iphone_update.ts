// Entry point for the Mac shortcut. Never pull over the development checkout.
// Release installation uses the same signing settings and the same pinned
// update key as the desktop clients. A GitHub tag alone is not authority.
import { execFileSync } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import {
  checkUpgrade,
  readConfig,
  verifySignature,
  type Config,
} from "./release_client.ts";
import { installIPhone } from "./install_iphone.ts";

const repo = "lanhas/home-inventory";
const file = "jiayou-update.json";
type Proof = { body: string; signature: string };
type Published = Config & { commit: string };
const root = fileURLToPath(new URL("../", import.meta.url));

function localVersion(path: string) {
  return readConfig(
    readFileSync(join(path, "apps/client/pubspec.yaml"), "utf8"),
    readFileSync(join(path, "release/public-key.txt"), "ascii").trim(),
  );
}

export function verifiedSource(proof: Proof, key: string): Published {
  const bytes = Buffer.from(proof.body, "base64");
  verifySignature(key, bytes, proof.signature);
  const info = JSON.parse(bytes.toString("utf8"));
  if (
    info.app !== "app.jiayou.homeInventory" ||
    info.schema !== 1 ||
    typeof info.version !== "string" ||
    !/^\d+\.\d+\.\d+$/.test(info.version) ||
    !Number.isSafeInteger(info.build) ||
    info.build < 1 ||
    info.build > 2147483647 ||
    typeof info.source_commit !== "string" ||
    !/^[0-9a-f]{40}$/.test(info.source_commit)
  ) {
    throw Error("正式版缺少有效的 iPhone 源码签名信息。");
  }
  const version = readConfig(
    "version: " + info.version + "+" + info.build,
    key,
  );
  return { ...version, commit: info.source_commit };
}

function run(exe: string, args: string[], timeout = 30_000) {
  return execFileSync(exe, args, {
    cwd: root,
    encoding: "utf8",
    stdio: "pipe",
    timeout,
    env: {
      ...process.env,
      GIT_NO_REPLACE_OBJECTS: "1",
      GIT_TERMINAL_PROMPT: "0",
    },
  }).trim();
}

export function newerTag(tag: string, current: Config) {
  if (!/^v\d+\.\d+\.\d+$/.test(tag)) throw Error("无法识别最新正式版标签。");
  const version = readConfig("version: " + tag.slice(1) + "+1", current.key);
  const before = current.version.split(".").map(Number);
  const after = version.version.split(".").map(Number);
  const index = after.findIndex((n, i) => n !== before[i]);
  return index >= 0 && after[index] > before[index];
}

function lookup(current: Config, dir: string): Proof | undefined {
  let tag: string;
  try {
    tag = run(
      "gh",
      ["release", "view", "-R", repo, "--json", "tagName", "--jq", ".tagName"],
      15_000,
    );
  } catch {
    console.warn(
      "无法访问私有仓库，未检查到最新版本。可继续用此 Mac 已有的版本续签。",
    );
    return;
  }
  if (!newerTag(tag, current)) {
    console.log("私有仓库最新正式版 " + tag + "，无需升级。");
    return;
  }
  run("gh", [
    "release",
    "download",
    tag,
    "-R",
    repo,
    "--dir",
    dir,
    "-p",
    file,
    "-p",
    file + ".sig",
  ]);
  const proof = {
    body: readFileSync(join(dir, file)).toString("base64"),
    signature: readFileSync(join(dir, file + ".sig"), "ascii").trim(),
  };
  const next = verifiedSource(proof, current.key);
  if ("v" + next.version !== tag) throw Error("正式版标签和签名清单不一致。");
  checkUpgrade(current.version, current.build, next);
  console.log(
    "发现已验证的新版本 " + next.version + "（构建 " + next.build + "）。",
  );
  return proof;
}

function sourceFor(release: Published, dir: string) {
  const { commit } = release;
  const tag = "refs/tags/v" + release.version;
  try {
    run("git", ["cat-file", "-e", commit + "^{commit}"]);
  } catch {
    run(
      "git",
      [
        "-c",
        "credential.helper=",
        "-c",
        "credential.helper=!gh auth git-credential",
        "fetch",
        "--no-tags",
        "--no-write-fetch-head",
        "https://github.com/" + repo + ".git",
        tag + ":refs/jiayou/releases/" + commit,
      ],
      120_000,
    );
    if (
      run("git", [
        "rev-parse",
        "refs/jiayou/releases/" + commit + "^{commit}",
      ]) !== commit
    )
      throw Error("下载的源码与正式版签名不一致。");
  }
  const archive = join(dir, "source.tar");
  const checkout = join(dir, "source");
  mkdirSync(checkout);
  run("git", [
    "archive",
    "--format=tar",
    "--output=" + archive,
    commit,
    "apps/client",
    "apps/web",
    "release/public-key.txt",
    "scripts",
  ]);
  run("tar", ["-xf", archive, "-C", checkout]);
  const found = localVersion(checkout);
  if (
    found.version !== release.version ||
    found.build !== release.build ||
    found.key !== release.key
  )
    throw Error("源码版本或更新公钥与签名清单不一致。");
  return checkout;
}

function main() {
  const { values } = parseArgs({
    options: {
      check: { type: "boolean" },
      renew: { type: "boolean" },
    },
  });
  const base = localVersion(root);
  const local = join(root, ".local");
  const saved = join(local, "iphone-release.json");
  const last: Published | undefined = existsSync(saved)
    ? verifiedSource(JSON.parse(readFileSync(saved, "utf8")), base.key)
    : undefined;
  // A cached, newer release takes precedence when GitHub is unavailable.
  const cached = last && last.build >= base.build ? last : undefined;
  const active = cached ?? base;
  console.log(
    "家有 · iPhone  " + active.version + "（构建 " + active.build + "）",
  );
  const work = mkdtempSync(join(tmpdir(), "jiayou-release-"));
  try {
    const proof = values.renew ? undefined : lookup(active, work);
    if (values.check) return;
    const signed = proof ? verifiedSource(proof, base.key) : cached;
    const path = signed ? sourceFor(signed, work) : root;
    console.log("请先同步待上传的物品，保持 iPhone 解锁并连接 Mac。");
    installIPhone(path, ["--install"], process.env, undefined, root);
    if (proof) {
      mkdirSync(local, { recursive: true, mode: 0o700 });
      const temp = saved + "." + process.pid;
      writeFileSync(temp, JSON.stringify(proof), { mode: 0o600, flag: "wx" });
      renameSync(temp, saved);
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

if (
  process.argv[1] &&
  realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  try {
    main();
  } catch (error) {
    console.error(
      "安装未完成。",
      error instanceof Error ? error.message : "请检查连接后重试。",
    );
    process.exitCode = 1;
  }
}
