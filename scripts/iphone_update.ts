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
  statSync,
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

export function newerTag(tag: string, current: Config) {
  if (!/^v\d+\.\d+\.\d+$/.test(tag)) throw Error("无法识别最新正式版标签。");
  const version = readConfig("version: " + tag.slice(1) + "+1", current.key);
  const before = current.version.split(".").map(Number);
  const after = version.version.split(".").map(Number);
  const index = after.findIndex((n, i) => n !== before[i]);
  return index >= 0 && after[index] > before[index];
}

class Unavailable extends Error {}

const cdn = new Set([
  "release-assets.githubusercontent.com",
  "objects.githubusercontent.com",
]);

// Never trust URLs in the release JSON. Only an asset request may redirect,
// once, to a known GitHub CDN. Keep temporary links off argv and out of logs.
function download(dir: string, assetId?: number) {
  const route = assetId == null ? "latest" : "assets/" + assetId;
  let url = "https://api.github.com/repos/" + repo + "/releases/" + route;
  const limit = assetId == null ? 2 * 1024 * 1024 : 256 * 1024;
  const output = join(dir, "response");
  for (let i = 0; ; i++) {
    let status: string, location: string;
    try {
      [status, location] = execFileSync(
        "curl",
        [
          "-q",
          "--proto",
          "=https",
          "--proto-redir",
          "=https",
          "--globoff",
          "--fail",
          "--silent",
          "--max-time",
          "15",
          "--max-filesize",
          String(limit),
          "--header",
          assetId == null
            ? "Accept: application/vnd.github+json"
            : "Accept: application/octet-stream",
          "--output",
          output,
          "--write-out",
          "%{http_code}\n%{redirect_url}",
          "--config",
          "-",
        ],
        {
          cwd: root,
          env: { PATH: process.env.PATH, HOME: dir },
          encoding: "utf8",
          input: "url = " + JSON.stringify(url) + "\n",
          timeout: 18_000,
          stdio: "pipe",
        },
      ).split("\n");
    } catch {
      throw new Unavailable("无法下载 GitHub 正式版信息，请检查网络后重试。");
    }
    if (status === "200") {
      if (statSync(output).size > limit) throw Error("正式版信息过大。");
      return readFileSync(output);
    }
    if (
      i === 0 &&
      status === "302" &&
      assetId != null &&
      URL.canParse(location)
    ) {
      const target = new URL(location);
      if (
        target.protocol === "https:" &&
        !target.port &&
        !target.username &&
        !target.password &&
        !target.hash &&
        cdn.has(target.hostname)
      ) {
        url = target.href;
        continue;
      }
    }
    throw Error("GitHub 正式版下载地址无效。");
  }
}

function lookup(current: Config, dir: string): Proof | undefined {
  let body: Buffer;
  try {
    body = download(dir);
  } catch (error) {
    if (!(error instanceof Unavailable)) throw error;
    console.warn(
      "无法访问 GitHub，未检查到最新版本。可继续用此 Mac 已有的版本续签。",
    );
    return;
  }
  const info = JSON.parse(body.toString("utf8"));
  const tag = info?.tag_name;
  if (
    typeof tag !== "string" ||
    info.draft !== false ||
    info.prerelease !== false
  )
    throw Error("无法识别 GitHub 最新正式版。");
  if (!newerTag(tag, current)) {
    console.log("GitHub 最新正式版 " + tag + "，无需升级。");
    return;
  }
  const asset = (name: string) => {
    const matches = Array.isArray(info.assets)
      ? info.assets.filter(
          (item: { name: string; state: string }) =>
            item?.name === name && item.state === "uploaded",
        )
      : [];
    if (
      matches.length !== 1 ||
      !Number.isSafeInteger(matches[0].id) ||
      matches[0].id < 1
    )
      throw Error("GitHub 正式版缺少有效的签名清单附件。");
    return matches[0].id as number;
  };
  const manifest = asset(file);
  const signature = asset(file + ".sig");
  const proof = {
    body: download(dir, manifest).toString("base64"),
    signature: download(dir, signature).toString("ascii").trim(),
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
  // Existing installations may have the commit in this checkout. Cache new
  // downloads separately so checkout-specific URL rewrites, credentials and
  // headers never participate in a public fetch.
  const local = join(root, ".local");
  const cache = join(local, "iphone-releases.git");
  const run = (exe: string, args: string[], timeout = 30_000) =>
    execFileSync(exe, args, {
      cwd: root,
      encoding: "utf8",
      stdio: "pipe",
      timeout,
      env: {
        PATH: process.env.PATH,
        DEVELOPER_DIR: process.env.DEVELOPER_DIR,
        HOME: dir,
        GIT_CONFIG_GLOBAL: "/dev/null",
        GIT_CONFIG_NOSYSTEM: "1",
        GIT_TERMINAL_PROMPT: "0",
        GIT_NO_REPLACE_OBJECTS: "1",
        GIT_NO_LAZY_FETCH: "1",
        GIT_ALLOW_PROTOCOL: "https",
      },
    }).trim();
  let repoArgs: string[] = [];
  const hasCommit = () => {
    try {
      run("git", [...repoArgs, "cat-file", "-e", commit + "^{commit}"]);
      return true;
    } catch {
      return false;
    }
  };
  if (!hasCommit()) {
    repoArgs = ["--git-dir=" + cache];
    if (!existsSync(cache)) {
      mkdirSync(local, { recursive: true, mode: 0o700 });
      run("git", ["init", "--bare", cache]);
    }
    if (!hasCommit()) {
      const ref = "refs/jiayou/releases/" + commit;
      try {
        run(
          "git",
          [
            ...repoArgs,
            "-c",
            "credential.helper=",
            "-c",
            "http.extraHeader=",
            "-c",
            "http.followRedirects=false",
            "fetch",
            "--no-tags",
            "--no-write-fetch-head",
            "--no-recurse-submodules",
            "--depth=1",
            "https://github.com/" + repo + ".git",
            tag + ":" + ref,
          ],
          120_000,
        );
      } catch {
        throw Error("无法下载公开正式版源码，请检查 GitHub 连接后重试。");
      }
      if (run("git", [...repoArgs, "rev-parse", ref + "^{commit}"]) !== commit)
        throw Error("下载的源码与正式版签名不一致。");
    }
  }
  const archive = join(dir, "source.tar");
  const checkout = join(dir, "source");
  mkdirSync(checkout);
  run("git", [
    ...repoArgs,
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
