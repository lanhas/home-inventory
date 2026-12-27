// Local development signing for one household. No account, certificate or
// provisioning data belongs in the repository or in the saved preferences.
import { execFileSync } from "node:child_process";
import { X509Certificate } from "node:crypto";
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

const usage = `node --experimental-strip-types scripts/install_iphone.ts [--check | --install]
  [--team TEAMID] [--bundle com.example.jiayou] [--device UDID]

默认 --check 只检查工具、参数与已连接的 iPhone，不读取证书、不签名、不安装。
--install 使用 Xcode 已登录的个人团队开发签名，允许 Xcode 注册设备并更新描述文件。
首次可指定 --team，或由 --install 在本机有效的 Apple Development 签名身份中识别唯一团队。
Bundle ID 默认使用 app.jiayou.homeInventory.<小写 Team ID>。
仅在有一部可用 iPhone 时自动选择。也可在 Xcode 的 Devices and Simulators 中复制 UDID。
也支持 JIAYOU_IOS_TEAM、JIAYOU_IOS_BUNDLE、JIAYOU_IOS_DEVICE。
签名构建通过后将三个标识保存到 .local/iphone.json，后续直接执行 --install 覆盖更新。
若以前手动安装过，请沿用原 Team ID 和 Bundle ID，不要卸载旧版。`;

type Identity = { team: string; bundle: string };
type Config = Identity & { device: string };
type Phone = {
  hardwareProperties?: { deviceType?: string; udid?: string };
  connectionProperties?: { pairingState?: string; tunnelState?: string };
  deviceProperties?: { developerModeStatus?: string };
};

class Blocked extends Error {}

// A certificate's CN may include an individual identifier. Only its subject
// OU represents the team, and only valid signing identities have usable keys.
export function uniqueTeam(
  identities: string,
  certificates: Pick<X509Certificate, "fingerprint" | "subject">[],
): string | undefined {
  const valid = new Set(
    Array.from(
      identities.matchAll(
        /^\s*\d+\)\s+([a-fA-F0-9]{40})\s+"Apple Development:/gm,
      ),
      (match) => match[1].toUpperCase(),
    ),
  );
  const teams = new Set<string>();
  const unmatched = new Set(valid);
  for (const cert of certificates) {
    const hash = cert.fingerprint.replaceAll(":", "").toUpperCase();
    if (!valid.has(hash)) continue;
    unmatched.delete(hash);
    const units = cert.subject.split("\n").filter((s) => s.startsWith("OU="));
    if (units.length !== 1 || !/^OU=[A-Z0-9]{10}$/.test(units[0])) return;
    teams.add(units[0].slice(3));
  }
  if (teams.size === 1 && !unmatched.size) return [...teams][0];
}

function keychainTeam(root: string, run: typeof command) {
  try {
    const identities = run(
      "security",
      ["find-identity", "-v", "-p", "codesigning"],
      root,
    );
    const pem = run(
      "security",
      ["find-certificate", "-a", "-p", "-c", "Apple Development:"],
      root,
    );
    const certificates =
      pem.match(
        /-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g,
      ) ?? [];
    return uniqueTeam(
      identities,
      certificates.map((cert) => new X509Certificate(cert)),
    );
  } catch {
    // Avoid printing keychain output or falling back to a guessed team.
    return undefined;
  }
}

function identity(
  team: string | undefined,
  bundle: string | undefined,
): Identity {
  if (!team)
    throw new Blocked(
      "无法确定唯一签名团队。请在 Xcode → Settings → Apple Accounts 登录，选中个人团队，在 Manage Certificates 中添加 Apple Development 证书。若有多个团队，请用 --team 指定十位 Team ID。",
    );
  if (!/^[A-Z0-9]{10}$/.test(team))
    throw Error("Team ID 应为十位大写字母或数字。");
  bundle ??= "app.jiayou.homeInventory." + team.toLowerCase();
  if (
    bundle.length > 255 ||
    !/^[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$/.test(bundle)
  )
    throw Error("请提供有效且唯一的 Bundle ID。");
  return { team, bundle };
}

function loadConfig(path: string): Config | undefined {
  if (!existsSync(path)) return;
  let saved;
  try {
    saved = JSON.parse(readFileSync(path, "utf8"));
  } catch {
    throw Error("无法读取 .local/iphone.json。请恢复原有标识后重试。");
  }
  if (
    !saved ||
    ![saved.team, saved.bundle, saved.device].every(
      (value) => typeof value === "string" && value.length > 0,
    )
  )
    throw Error(".local/iphone.json 配置不完整。请恢复原有标识后重试。");
  return { ...identity(saved.team, saved.bundle), device: saved.device };
}

function saveConfig(path: string, config: Config, previous?: Config) {
  if (previous?.device === config.device) return;
  const data = JSON.stringify(config, null, 2) + "\n";
  const file = previous ? path + "." + process.pid : path;
  writeFileSync(file, data, { mode: 0o600, flag: "wx" });
  if (previous) renameSync(file, path);
}

export function selectPhone(
  devices: Phone[],
  wanted?: string,
  reachable = new Set<string>(),
): string {
  const available = new Set<string>();
  let needsDeveloperMode = false;
  for (const {
    hardwareProperties: hw,
    connectionProperties: connection,
    deviceProperties: props,
  } of devices) {
    if (
      hw?.deviceType !== "iPhone" ||
      !hw.udid ||
      connection?.pairingState !== "paired" ||
      (connection.tunnelState !== "connected" && !reachable.has(hw.udid)) ||
      (wanted !== undefined && wanted.toLowerCase() !== hw.udid.toLowerCase())
    )
      continue;
    if (props?.developerModeStatus === "disabled") {
      needsDeveloperMode = true;
      continue;
    }
    available.add(hw.udid);
  }
  if (available.size > 1)
    throw new Blocked(
      "发现多部 iPhone。请用 --device 指定 Xcode 中的设备 UDID。",
    );
  if (!available.size && needsDeveloperMode)
    throw new Blocked(
      "已连接的 iPhone 尚未开启开发者模式。请在指定手机的「设置 → 隐私与安全性 → 开发者模式」开启，重启确认后重新连接。",
    );
  if (!available.size)
    throw new Blocked(
      `${wanted === undefined ? "没有可用的 iPhone" : "指定的 iPhone 不可用"}。请用数据线连接、解锁、信任 Mac、开启开发者模式并在 Xcode 确认设备可用。`,
    );
  return [...available][0];
}

// CoreDevice can know a paired iPhone before it has opened a tunnel. Require
// Xcode to confirm availability in that case, so old pairings never qualify.
function availablePhones(root: string, run: typeof command): Set<string> {
  const reachable = new Set<string>();
  try {
    const result = run("xcrun", ["xcdevice", "list", "--timeout", "5"], root);
    for (const entry of JSON.parse(result)) {
      if (
        entry.available &&
        entry.simulator === false &&
        !entry.error &&
        entry.platform === "com.apple.platform.iphoneos"
      )
        reachable.add(entry.identifier);
    }
  } catch {
    // Devices with an active CoreDevice tunnel remain usable.
  }
  return reachable;
}

function command(
  name: string,
  args: string[],
  cwd: string,
  stream = false,
): string {
  const privateOutput = stream && name === "xcrun";
  try {
    const output = execFileSync(name, args, {
      cwd,
      encoding: "utf8",
      stdio: privateOutput ? "ignore" : stream ? "inherit" : "pipe",
      timeout: stream ? undefined : 30_000,
      maxBuffer: 8 * 1024 * 1024,
    });
    return output?.trim() ?? "";
  } catch (error) {
    if (!privateOutput) throw error;
    throw Error(
      args[0] === "xcodebuild"
        ? "Xcode 构建或签名失败。请在 Xcode 中检查开发者账号、签名团队、Bundle ID 和设备注册。"
        : "iPhone 安装失败。请检查设备连接、解锁与开发者模式，保留旧版后重试。",
    );
  }
}

function preflight(
  root: string,
  work: string,
  run: typeof command,
  install: boolean,
  team?: string,
  bundle?: string,
  device?: string,
): Config {
  const missing: string[] = [];
  if (!team && !install)
    missing.push(
      "预检不访问钥匙串。请提供 --team，或在首次 --install 时自动识别唯一签名团队。",
    );
  const probe = (name: string, ...args: string[]) => {
    try {
      run(name, args, root);
      return true;
    } catch {
      return false;
    }
  };
  for (const tool of ["npm", "flutter"]) {
    if (!probe("which", tool)) missing.push(`在 PATH 中找不到 ${tool}。`);
  }
  let udid: string | undefined;
  const xcode = probe("xcrun", "xcodebuild", "-version");
  const sdk = probe("xcrun", "--sdk", "iphoneos", "--show-sdk-path");
  if (!xcode || !sdk)
    missing.push(
      "请安装并选用完整 Xcode，打开 Xcode 完成初始化并安装 iOS 平台组件。",
    );
  else {
    const output = join(work, "devices.json");
    try {
      run(
        "xcrun",
        [
          "devicectl",
          "list",
          "devices",
          "--timeout",
          "10",
          "--json-output",
          output,
        ],
        root,
      );
      const report = JSON.parse(readFileSync(output, "utf8"));
      if (
        report.info?.outcome !== "success" ||
        !Array.isArray(report.result?.devices)
      )
        throw Error("Invalid device report");
      const devices: Phone[] = report.result.devices;
      const needsLookup = devices.some(
        (phone) =>
          phone.hardwareProperties?.deviceType === "iPhone" &&
          phone.connectionProperties?.pairingState === "paired" &&
          phone.connectionProperties.tunnelState !== "connected",
      );
      udid = selectPhone(
        devices,
        device,
        needsLookup ? availablePhones(root, run) : undefined,
      );
    } catch (error) {
      missing.push(
        error instanceof Blocked
          ? error.message
          : "无法通过 Xcode 的 devicectl 列出真机。请检查 Xcode 和设备支持。",
      );
    }
  }
  if (!udid || missing.length) throw new Blocked(missing.join("\n"));
  if (install && team === undefined) team = keychainTeam(root, run);
  const app = identity(team, bundle);
  return { ...app, device: udid };
}

function profileExpiry(app: string, work: string, run: typeof command) {
  const profile = join(work, "profile.plist");
  try {
    run(
      "security",
      ["cms", "-D", "-i", join(app, "embedded.mobileprovision"), "-o", profile],
      work,
    );
    const date = run(
      "plutil",
      ["-extract", "ExpirationDate", "raw", profile],
      work,
    );
    if (Number.isFinite(Date.parse(date))) return date;
  } catch {
    // An unavailable reminder does not make a successful install fail.
  }
}

function buildApp(
  root: string,
  work: string,
  config: Config,
  run: typeof command,
): string {
  const client = join(root, "apps/client");
  const derived = join(work, "DerivedData");
  console.log("正在生成离线界面并准备 Flutter Release…");
  run(
    process.execPath,
    ["--experimental-strip-types", "scripts/verify.ts", "--build-web"],
    root,
    true,
  );
  run("flutter", ["pub", "get", "--enforce-lockfile"], client, true);
  run(
    "flutter",
    ["build", "ios", "--release", "--config-only", "--no-codesign", "--no-pub"],
    client,
    true,
  );
  // The Runner target alone consumes these two custom build settings. Global
  // PRODUCT_BUNDLE_IDENTIFIER or DEVELOPMENT_TEAM overrides also affect plugins.
  console.log("正在用 Xcode 构建并自动签名…");
  run(
    "xcrun",
    [
      "xcodebuild",
      "-quiet",
      "-workspace",
      "Runner.xcworkspace",
      "-scheme",
      "Runner",
      "-configuration",
      "Release",
      "-sdk",
      "iphoneos",
      "-destination",
      "platform=iOS,id=" + config.device,
      "-derivedDataPath",
      derived,
      "-allowProvisioningUpdates",
      "-allowProvisioningDeviceRegistration",
      "JIAYOU_BUNDLE_ID=" + config.bundle,
      "JIAYOU_DEVELOPMENT_TEAM=" + config.team,
      "build",
    ],
    join(client, "ios"),
    true,
  );

  const app = join(derived, "Build/Products/Release-iphoneos/Runner.app");
  run("codesign", ["--verify", "--strict", app], root);
  const plist = (key: string) =>
    run("plutil", ["-extract", key, "raw", join(app, "Info.plist")], root);
  const version = readFileSync(join(client, "pubspec.yaml"), "utf8").match(
    /^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$/m,
  );
  if (
    !version ||
    plist("CFBundleIdentifier") !== config.bundle ||
    plist("CFBundleShortVersionString") !== version[1] ||
    plist("CFBundleVersion") !== version[2]
  )
    throw Error("签名产物的 Bundle ID 或版本号不匹配，已停止安装。");
  const page = readFileSync(join(client, "assets/jiayou.html"));
  if (
    !page.length ||
    !page.equals(
      readFileSync(
        join(app, "Frameworks/App.framework/flutter_assets/assets/jiayou.html"),
      ),
    )
  )
    throw Error("签名产物中的离线页面与当前版本不符，已停止安装。");
  return app;
}

export function installIPhone(
  root: string,
  args: string[],
  env: NodeJS.ProcessEnv,
  run = command,
  settingsRoot = root,
) {
  const { values } = parseArgs({
    args,
    options: {
      check: { type: "boolean" },
      install: { type: "boolean" },
      help: { type: "boolean", short: "h" },
      team: { type: "string" },
      bundle: { type: "string" },
      device: { type: "string" },
    },
  });
  if (values.help) return console.log(usage);
  if (values.check && values.install)
    throw Error("--check 和 --install 只能选一个。");
  const path = join(settingsRoot, ".local/iphone.json");
  const saved = loadConfig(path);
  const team = values.team ?? env.JIAYOU_IOS_TEAM ?? saved?.team;
  const bundle = values.bundle ?? env.JIAYOU_IOS_BUNDLE ?? saved?.bundle;
  const device = values.device ?? env.JIAYOU_IOS_DEVICE ?? saved?.device;
  if (saved && (team !== saved.team || bundle !== saved.bundle))
    throw Error(
      "与 .local/iphone.json 的 Team ID 或 Bundle ID 不一致。为保留本机数据，请沿用上次签名标识。",
    );

  const work = mkdtempSync(join(tmpdir(), "jiayou-iphone-"));
  try {
    const config = preflight(
      root,
      work,
      run,
      !!values.install,
      team,
      bundle,
      device,
    );
    if (!values.install) {
      console.log(
        "PASS 工具、标识和 iPhone 连接预检通过。未核验账号或签名，未安装。",
      );
      return;
    }
    const app = buildApp(root, work, config, run);
    // Remember the identity before the device can accept the app, even if
    // devicectl loses the connection before returning its receipt.
    mkdirSync(join(settingsRoot, ".local"), { recursive: true, mode: 0o700 });
    saveConfig(path, config, saved);
    const receipt = join(work, "install.json");
    console.log("正在安装「家有」，不会卸载旧版…");
    run(
      "xcrun",
      [
        "devicectl",
        "device",
        "install",
        "app",
        "--device",
        config.device,
        app,
        "--json-output",
        receipt,
      ],
      root,
      true,
    );
    let result;
    try {
      result = JSON.parse(readFileSync(receipt, "utf8"));
    } catch {
      throw Error("无法读取安装回执，请在 iPhone 上核对「家有」。");
    }
    if (
      result.info?.outcome !== "success" ||
      !result.result?.installedApplications?.some(
        (item: { bundleID: string }) => item.bundleID === config.bundle,
      )
    )
      throw Error("未收到匹配的安装回执，请在 iPhone 上核对「家有」。");
    console.log("PASS iPhone 安装完成。请打开「家有」核对记录和照片。");
    if (!saved)
      console.log(
        "若首次打开提示未受信任，请在 iPhone「设置 → 通用 → VPN 与设备管理」核对「家有」并信任自己的开发者身份。",
      );
    const expiration = profileExpiry(app, work, run);
    if (expiration)
      console.log(
        `本次描述文件到期时间为 ${new Date(expiration).toLocaleString("zh-CN", { timeZoneName: "short", hour12: false })}。请核对有效期，临近到期时在 Mac 双击「安装或更新家有.command」。`,
      );
    else console.log("未读到描述文件到期时间，请在签名到期前重新覆盖安装。");
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

if (
  process.argv[1] &&
  realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  try {
    installIPhone(
      fileURLToPath(new URL("../", import.meta.url)),
      process.argv.slice(2),
      process.env,
    );
  } catch (error) {
    process.exitCode = error instanceof Blocked ? 2 : 1;
    console.error(
      process.exitCode === 2 ? "BLOCKED" : "FAIL",
      error instanceof Error ? error.message : "iPhone 安装失败",
    );
  }
}
