// No real Xcode, signing identity, network access or device is used here.
import assert from "node:assert/strict";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test, type TestContext } from "node:test";
import { installIPhone, selectPhone, uniqueTeam } from "../install_iphone.ts";

const team = "A1BCDE2345";
const bundle = "app.jiayou.homeInventory.a1bcde2345";
const first = "MOCK-DEVICE-A";
const second = "MOCK-DEVICE-B";
const phone = (udid: string) => ({
  hardwareProperties: { deviceType: "iPhone", udid },
  connectionProperties: { pairingState: "paired", tunnelState: "connected" },
  deviceProperties: { developerModeStatus: "enabled" },
});

test("choose a single connected, paired iPhone and never silently switch devices", () => {
  const devices = [
    {
      ...phone(second),
      hardwareProperties: { deviceType: "iPad", udid: second },
    },
    {
      ...phone(second),
      connectionProperties: {
        pairingState: "paired",
        tunnelState: "disconnected",
      },
    },
    {
      ...phone(second),
      connectionProperties: {
        pairingState: "unpaired",
        tunnelState: "connected",
      },
    },
    { ...phone(second), deviceProperties: { developerModeStatus: "disabled" } },
    phone(first),
  ];
  assert.equal(selectPhone(devices), first);
  assert.throws(() => selectPhone(devices, second), /尚未开启开发者模式/);
  devices.push(phone(second));
  assert.throws(() => selectPhone(devices), /--device/);
  assert.equal(selectPhone(devices, second.toLowerCase()), second);
});

test("only OU from a matching valid development identity can select a team", () => {
  const a = "AB".repeat(20);
  const b = "CD".repeat(20);
  const identities = `  1) ${a} "Apple Development: (WRONGCN123)"
  2) ${b} "Apple Development: (WRONGCN456)"
  3) ${"EF".repeat(20)} "Apple Distribution: (WRONGCN789)"`;
  const cert = {
    fingerprint: Array(20).fill("ab").join(":"),
    subject: "CN=Apple Development: (WRONGCN123)\nOU=" + team + "\nC=US",
  };
  const another = { ...cert, fingerprint: b };
  assert.equal(uniqueTeam(identities, [cert, another]), team);
  assert.equal(uniqueTeam(identities, [cert]), undefined);
  assert.equal(uniqueTeam("", [cert]), undefined);
  assert.equal(
    uniqueTeam(identities, [{ ...cert, subject: "CN=WRONGCN123" }]),
    undefined,
  );
  assert.equal(
    uniqueTeam(identities, [{ ...cert, fingerprint: "EF".repeat(20) }]),
    undefined,
  );
  assert.equal(
    uniqueTeam(identities, [cert, { ...another, subject: "OU=ZZZZZZZZZZ" }]),
    undefined,
  );
});

function fixture(t: TestContext, settingsRoot?: string) {
  const output: string[] = [];
  t.mock.method(console, "log", (message: string) => output.push(message));
  const root = mkdtempSync(join(tmpdir(), "家有 iPhone "));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const config = join(settingsRoot ?? root, ".local/iphone.json");
  const web = "离线页面";
  const client = join(root, "apps/client");
  mkdirSync(join(client, "assets"), { recursive: true });
  writeFileSync(join(client, "pubspec.yaml"), "version: 1.0.1+9\n");
  const calls: string[][] = [];
  const mock = {
    devices: [phone(first)],
    bundle,
    version: "9",
    page: web,
    fail: "",
    receipt: bundle,
    expiry: "2030-12-31T18:13:42Z",
    xcdevice: "[]",
  };
  const run = (name: string, args: string[], cwd: string) => {
    calls.push([name, ...args]);
    const action = [name, ...args].join(" ");
    if (mock.fail && action.startsWith(mock.fail)) throw Error("模拟命令失败");
    if (action.startsWith("xcrun xcdevice list")) return mock.xcdevice;
    if (action.startsWith("xcrun devicectl list devices")) {
      writeFileSync(
        args.at(-1)!,
        JSON.stringify({
          info: { outcome: "success" },
          result: { devices: mock.devices },
        }),
      );
    } else if (name === process.execPath) {
      assert.equal(cwd, root);
      assert.deepEqual(args, [
        "--experimental-strip-types",
        "scripts/verify.ts",
        "--build-web",
      ]);
      writeFileSync(join(client, "assets/jiayou.html"), web);
    } else if (action.startsWith("xcrun xcodebuild -quiet")) {
      assert.equal(cwd, join(client, "ios"));
      const derived = args[args.indexOf("-derivedDataPath") + 1];
      const content = join(
        derived,
        "Build/Products/Release-iphoneos/Runner.app/Frameworks/App.framework/flutter_assets/assets/jiayou.html",
      );
      mkdirSync(dirname(content), { recursive: true });
      writeFileSync(content, mock.page);
    } else if (name === "plutil") {
      return (
        {
          CFBundleIdentifier: mock.bundle,
          CFBundleShortVersionString: "1.0.1",
          CFBundleVersion: mock.version,
          ExpirationDate: mock.expiry,
        } as Record<string, string>
      )[args[1]];
    } else if (action.startsWith("xcrun devicectl device install")) {
      assert.ok(existsSync(config));
      assert.equal(args[5], JSON.parse(readFileSync(config, "utf8")).device);
      assert.ok(existsSync(args[6]));
      writeFileSync(
        args.at(-1)!,
        JSON.stringify({
          info: { outcome: "success" },
          result: { installedApplications: [{ bundleID: mock.receipt }] },
        }),
      );
    }
    return "";
  };
  return {
    invoke: (args: string[], env: NodeJS.ProcessEnv = {}) =>
      installIPhone(root, args, env, run, settingsRoot),
    root,
    mock,
    calls,
    config,
    output,
    installs: () =>
      calls.filter((call) =>
        call.join(" ").startsWith("xcrun devicectl device install app "),
      ),
  };
}

test("default and --check are read-only, missing tools and conflicting flags stop before building", (t) => {
  const { invoke, mock, calls, config } = fixture(t);
  invoke([], { JIAYOU_IOS_TEAM: team });
  invoke(["--team", team, "--check"]);
  assert.throws(() => invoke(["--check"]), /--team/);
  mock.fail = "xcrun xcodebuild";
  assert.throws(() => invoke(["--install", "--team", team]), /Xcode/);
  assert.throws(() => invoke(["--check", "--install"]), /只能选一个/);
  assert.throws(() => invoke(["--install"]), /Xcode/);
  assert.equal(existsSync(config), false);
  for (const call of calls) {
    assert.match(
      call.join(" "),
      /^(which (npm|flutter)|xcrun (xcodebuild -version|--sdk iphoneos --show-sdk-path|devicectl list devices .+))$/,
    );
    if (call[1] === "devicectl") assert.equal(existsSync(call.at(-1)!), false);
  }
});

test("a paired phone without an open tunnel requires Xcode confirmation", (t) => {
  const { invoke, mock } = fixture(t);
  mock.devices[0].connectionProperties.tunnelState = "disconnected";
  const check = () => invoke(["--check", "--team", team]);
  assert.throws(check, /没有可用/);
  const phone = {
    platform: "com.apple.platform.iphoneos",
    identifier: first,
    available: true,
  };
  mock.xcdevice = JSON.stringify([{ ...phone, simulator: true }]);
  assert.throws(check, /没有可用/);
  mock.xcdevice = JSON.stringify([{ ...phone, simulator: false }]);
  check();
});

test("isolated source archives reuse the original project's local settings", (t) => {
  const project = fixture(t);
  project.invoke(["--install", "--team", team]);
  const archive = fixture(t, project.root);
  archive.invoke(["--install"]);
  assert.equal(archive.installs().length, 1);
  assert.equal(existsSync(join(archive.root, ".local/iphone.json")), false);
  assert.deepEqual(JSON.parse(readFileSync(project.config, "utf8")), {
    team,
    bundle,
    device: first,
  });
});

test("only --install without a team requests public certificate metadata and missing identity blocks the build", (t) => {
  const { invoke, calls, mock, config } = fixture(t);
  assert.throws(() => invoke(["--install"]), /--team/);
  assert.deepEqual(
    calls.filter((call) => call[0] === "security"),
    [
      ["security", "find-identity", "-v", "-p", "codesigning"],
      ["security", "find-certificate", "-a", "-p", "-c", "Apple Development:"],
    ],
  );
  mock.fail = "security find-identity";
  assert.throws(() => invoke(["--install"]), /--team/);
  assert.ok(!calls.some(([command]) => command === process.execPath));
  assert.equal(existsSync(config), false);
});

test("first install and reinstall use the same Runner identity, Release build and in-place install only", (t) => {
  const { invoke, mock, calls, config, installs, output } = fixture(t);
  invoke(["--install", "--team", team]);
  const saved = JSON.parse(readFileSync(config, "utf8"));
  assert.deepEqual(saved, { team, bundle, device: first });
  if (process.platform !== "win32")
    assert.equal(statSync(config).mode & 0o777, 0o600);
  mock.devices = [phone(second), phone(first)];
  invoke(["--install"]);
  assert.equal(installs().length, 2);
  for (const call of installs()) {
    assert.equal(call[6], first);
    assert.equal(existsSync(call[7]), false);
  }
  const builds = calls.filter(
    (call) => call[1] === "xcodebuild" && call.includes("build"),
  );
  assert.equal(builds.length, 2);
  for (const build of builds) {
    for (const value of [
      "Runner",
      "Release",
      "-allowProvisioningUpdates",
      "-allowProvisioningDeviceRegistration",
      "platform=iOS,id=" + first,
      "JIAYOU_DEVELOPMENT_TEAM=" + team,
      "JIAYOU_BUNDLE_ID=" + bundle,
    ]) {
      assert.ok(build.includes(value), value);
    }
    assert.ok(
      !build.some((arg) =>
        /^(DEVELOPMENT_TEAM|PRODUCT_BUNDLE_IDENTIFIER|CODE_SIGN_\w+)=/.test(
          arg,
        ),
      ),
    );
  }
  const flutter = calls
    .filter((call) => call[0] === "flutter")
    .map((call) => call.join(" "));
  assert.deepEqual(flutter, [
    "flutter pub get --enforce-lockfile",
    "flutter build ios --release --config-only --no-codesign --no-pub",
    "flutter pub get --enforce-lockfile",
    "flutter build ios --release --config-only --no-codesign --no-pub",
  ]);
  assert.doesNotMatch(
    JSON.stringify(calls),
    /uninstall|erase|find-identity|find-certificate|license|login/,
  );
  const localTime = new Date(mock.expiry).toLocaleString("zh-CN", {
    timeZoneName: "short",
    hour12: false,
  });
  assert.ok(output.some((message) => message.includes(localTime)));
  assert.equal(
    output.filter((message) => message.includes("VPN 与设备管理")).length,
    1,
  );
  assert.doesNotMatch(output.join("\n"), /MOCK-DEVICE/);
  for (const call of calls.filter((call) => call[0] === "security")) {
    assert.deepEqual(call.slice(1, 4), ["cms", "-D", "-i"]);
    assert.match(call[4], /embedded\.mobileprovision$/);
    assert.equal(existsSync(call.at(-1)!), false);
  }
});

test("unavailable profile expiry never changes the install outcome", (t) => {
  const { invoke, mock, output, installs } = fixture(t);
  mock.fail = "security cms";
  invoke(["--install", "--team", team]);
  assert.equal(installs().length, 1);
  assert.ok(
    output.some((message) => message.includes("未读到描述文件到期时间")),
  );
});

test("explicit bundle and phone win over defaults, saved identity cannot drift", (t) => {
  const { invoke, mock, config, installs } = fixture(t);
  mock.bundle = mock.receipt = "net.example.my-household";
  mock.devices.push(phone(second));
  invoke(["--install", "--device", second], {
    JIAYOU_IOS_TEAM: team,
    JIAYOU_IOS_BUNDLE: mock.bundle,
    JIAYOU_IOS_DEVICE: first,
  });
  assert.deepEqual(JSON.parse(readFileSync(config, "utf8")), {
    team,
    bundle: mock.bundle,
    device: second,
  });
  assert.throws(() => invoke(["--install", "--team", "ZZZZZZZZZZ"]), /沿用/);
  assert.throws(
    () => invoke(["--install"], { JIAYOU_IOS_BUNDLE: bundle }),
    /沿用/,
  );
  mock.devices.pop();
  assert.throws(() => invoke(["--install"]), /指定/);
  invoke(["--install", "--device", first]);
  assert.deepEqual(
    installs().map((call) => call[6]),
    [second, first],
  );
  writeFileSync(config, "{}");
  assert.throws(() => invoke(["--install", "--team", team]), /配置不完整/);
});

test("invalid inputs and mismatched build products stop before installation", (t) => {
  const { invoke, mock, config, installs } = fixture(t);
  const install = () => invoke(["--install", "--team", team]);
  assert.throws(() => invoke(["--install", "--team", "BAD"]), /Team ID/);
  assert.throws(
    () => invoke(["--install", "--team", team, "--bundle", "app.$(x)"]),
    /Bundle ID/,
  );
  mock.fail = "xcrun xcodebuild -quiet";
  assert.throws(install, /模拟命令失败/);
  mock.fail = "codesign --verify";
  assert.throws(install, /模拟命令失败/);
  mock.fail = "";
  mock.version = "8";
  assert.throws(install, /版本号/);
  mock.version = "9";
  mock.bundle = "com.example.another";
  assert.throws(install, /Bundle ID/);
  mock.bundle = bundle;
  mock.page = "旧页面";
  assert.throws(install, /离线页面/);
  assert.equal(installs().length, 0);
  assert.equal(existsSync(config), false);
});

test("an ambiguous device result preserves the signing identity for retry", (t) => {
  const { invoke, mock, config, installs } = fixture(t);
  mock.receipt = "com.example.another";
  assert.throws(() => invoke(["--install", "--team", team]), /回执/);
  assert.ok(existsSync(config));
  mock.receipt = bundle;
  invoke(["--install"]);
  assert.equal(installs().length, 2);
});
