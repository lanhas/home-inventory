// macOS 14+, Apple Silicon. Run after preparing the signed v0.4.0 directory:
// node --experimental-strip-types scripts/check_mac_upgrade.ts
// --local inspects the just-built ZIP before signing, without claiming that its
// publisher was verified. Both modes only launch test-only, re-signed copies.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import {
  createHash,
  createPublicKey,
  generateKeyPairSync,
  randomBytes,
  sign,
  verify,
} from "node:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const local = process.argv[2] === "--local";
assert.equal(process.argv.length, local ? 3 : 2);
assert.equal(process.platform, "darwin");
assert.equal(process.arch, "arm64");
const root = fileURLToPath(new URL("../", import.meta.url));
const baseline = "v0.3.0";
const asset = "jiayou-macos-arm64.zip";
const releasedID = "app.jiayou.homeInventory";
const testID = releasedID + ".webupgradecheck";
const nonce = randomBytes(12).toString("hex");
const library = join(homedir(), "Library/Containers", testID, "Data/Library");
const marker = join(library, "Caches", nonce);
const storage = join(library, "Application Support", testID, "household-v1");
mkdirSync(join(root, ".build"), { recursive: true });
const work = mkdtempSync(join(root, ".build/mac-upgrade-"));

function run(binary: string, ...args: string[]) {
  return execFileSync(binary, args, {
    cwd: root,
    encoding: "utf8",
    timeout: 90_000,
  }).trim();
}
const old = (name: string) => run("git", "show", baseline + ":" + name);
const sha = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");
const pair = generateKeyPairSync("ed25519");
const publicKey = Buffer.from(
  pair.publicKey.export({ format: "jwk" }).x!,
  "base64url",
).toString("base64");

function unpack(version: string, build: number) {
  const target = join(work, version);
  const folder = join(root, "dist", local && build === 4 ? "" : "v" + version);
  const path = join(folder, asset);
  const payload = readFileSync(path);
  const key = old("release/public-key.txt");
  if (build === 3 || !local) {
    const verifier = createPublicKey({
      key: {
        kty: "OKP",
        crv: "Ed25519",
        x: Buffer.from(key, "base64").toString("base64url"),
      },
      format: "jwk",
    });
    const manifest = join(folder, "jiayou-update.json");
    const bytes = readFileSync(manifest);
    assert(
      verify(
        null,
        bytes,
        verifier,
        Buffer.from(readFileSync(manifest + ".sig", "ascii").trim(), "base64"),
      ),
    );
    const release = JSON.parse(bytes.toString("utf8"));
    assert.equal(release.schema, 1);
    assert.equal(release.app, releasedID);
    assert.equal(release.version, version);
    assert.equal(release.build, build);
    const entry = release.assets[asset];
    assert.equal(entry.size, payload.length);
    assert.equal(entry.sha256, sha(payload));
    assert(
      verify(null, payload, verifier, Buffer.from(entry.signature, "base64")),
    );
    console.log(
      "PASS original " +
        version +
        " manifest and ZIP verified by the 0.3.0 key",
    );
  }
  run("ditto", "-x", "-k", path, target);
  const app = join(target, "家有.app");
  run("codesign", "--verify", "--deep", "--strict", app);
  const info = join(app, "Contents/Info.plist");
  const field = (name: string) => run("plutil", "-extract", name, "raw", info);
  assert.equal(field("CFBundleIdentifier"), releasedID);
  assert.equal(field("CFBundleVersion"), String(build));
  assert.equal(field("CFBundleShortVersionString"), version);
  assert.equal(field("SUPublicEDKey"), key);
  assert.equal(field("CFBundleExecutable"), "home_inventory");
  if (build === 4) {
    const html = join(
      app,
      "Contents/Frameworks/App.framework/Resources/flutter_assets/assets/jiayou.html",
    );
    assert(
      readFileSync(html, "utf8").includes("__jiayouReceive"),
      "Missing bundled TypeScript app",
    );
  }
  // Never run the original executable. The new launcher deliberately skips
  // plugin registration, so it has no Keychain or image-picker capability.
  rmSync(join(app, "Contents/MacOS/home_inventory"));
  run("plutil", "-replace", "CFBundleIdentifier", "-string", testID, info);
  run("plutil", "-replace", "CFBundleExecutable", "-string", "Probe", info);
  run("plutil", "-replace", "SUPublicEDKey", "-string", publicKey, info);
  run("plutil", "-insert", "LSUIElement", "-bool", "true", info);
  return app;
}

// Compile a launcher for each end of the upgrade. Only the old launcher invokes
// Sparkle. The new one uses the candidate's real App.framework, Flutter engine,
// InventoryWebView and embedded TypeScript. Its hidden view must render the
// pending item created under the previous schema, not just start a process.
const preamble = String.raw`
import Cocoa
let files = FileManager.default
let bundle = Bundle.main
let product = "app.jiayou.homeInventory.webupgradecheck"
guard bundle.bundleIdentifier == product,
      bundle.executableURL?.lastPathComponent == "Probe" else { exit(10) }
let nonce = "__NONCE__"
let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
let dbRoot = support.appendingPathComponent(product + "/household-v1")
guard support.path.hasSuffix("/Containers/" + product + "/Data/Library/Application Support"),
      caches.path.hasSuffix("/Containers/" + product + "/Data/Library/Caches") else { exit(11) }
let marker = caches.appendingPathComponent(nonce)
@Sendable func record(_ message: String) {
    try! files.createDirectory(at: caches, withIntermediateDirectories: true)
    try! Data(message.utf8).write(to: marker, options: .atomic)
}
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
`.replace("__NONCE__", nonce);

const installer = String.raw`
import SQLite3
guard !files.fileExists(atPath: dbRoot.path) else { exit(12) }
try files.createDirectory(at: dbRoot, withIntermediateDirectories: true)
try Data(nonce.utf8).write(to: dbRoot.appendingPathComponent("test-owner"))
let schema = try String(contentsOf: bundle.url(forResource: "Fixture", withExtension: "sql")!, encoding: .utf8)
var db: OpaquePointer?
guard sqlite3_open(dbRoot.appendingPathComponent("inventory.sqlite").path, &db) == SQLITE_OK,
      sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK,
      sqlite3_close(db) == SQLITE_OK else { exit(13) }
MainActor.assumeIsolated {
let update = UpdateInstaller()
let fields: [String: Any] = [
    "archive": bundle.url(forResource:"Probe",withExtension:"zip")!.path,
    "signature": bundle.infoDictionary!["TestSignature"]!, "version":"0.4.0", "build":4
]
record("created")
DispatchQueue.main.async {
    update.install(fields) { message in
        if let error = message { FileHandle.standardError.write(Data(error.utf8)); exit(14) }
    }
}
DispatchQueue.main.asyncAfter(deadline:.now() + 60) { exit(15) }
withExtendedLifetime(update) { application.run() }
}
`;

const viewer = String.raw`
import FlutterMacOS
import WebKit

// Forward the actual standard method channel, observing only the ready event.
final class Observer: NSObject, FlutterBinaryMessenger {
    let target: FlutterBinaryMessenger
    var ready = false
    init(_ target: FlutterBinaryMessenger) { self.target = target; super.init() }
    func send(onChannel channel:String, message:Data?) {
        send(onChannel:channel, message:message,binaryReply:nil)
    }
    func send(onChannel channel:String, message:Data?, binaryReply reply:FlutterBinaryReply?) {
        if channel == "app.jiayou/web", let data = message {
            let call = FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(data)
            if call.method == "message" && (call.arguments as? String) == #"{"type":"ready"}"# { ready = true }
        }
        target.send(onChannel:channel, message:message, binaryReply:reply)
    }
    func setMessageHandlerOnChannel(_ channel:String, binaryMessageHandler handler:FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection {
        target.setMessageHandlerOnChannel(channel,binaryMessageHandler:handler)
    }
    func cleanUpConnection(_ connection:FlutterBinaryMessengerConnection) { target.cleanUpConnection(connection) }
}
guard try String(contentsOf: marker, encoding: .utf8) == "created" else { exit(16) }
record("restarting")
MainActor.assumeIsolated {
let win = NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
let controller = FlutterViewController()
win.contentViewController = controller
win.setContentSize(NSSize(width:1000,height:720))
let observer = Observer(controller.engine.binaryMessenger)
let bridge = InventoryWebView(messenger:observer) { controller.view }
win.alphaValue = 0
win.orderFront(nil)
@MainActor func probe() {
    guard observer.ready, let web = controller.view.subviews.compactMap({$0 as? WKWebView}).first else {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { probe() }
        return
    }
    record("ready")
    web.evaluateJavaScript(#"['隔离验收围巾','衣柜验收层','待同步'].every(t => document.body.textContent.includes(t))"#) { ok,_ in
        if ok as? Bool == true {
            record("loaded " + bundle.bundlePath)
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { probe() }
    }
}
DispatchQueue.main.async { probe() }
DispatchQueue.main.asyncAfter(deadline:.now()+30) { exit(17) }
withExtendedLifetime((win, controller, observer, bridge)) { application.run() }
}
`;

function compile(app: string, source: string, extra: string) {
  const main = join(work, "main.swift");
  writeFileSync(main, preamble + source);
  const contents = join(app, "Contents");
  const fw = join(contents, "Frameworks");
  const executable = join(contents, "MacOS/Probe");
  run(
    "xcrun",
    "swiftc",
    "-swift-version",
    "5",
    "-target",
    "arm64-apple-macosx14.0",
    "-F",
    fw,
    "-Xlinker",
    "-rpath",
    "-Xlinker",
    "@executable_path/../Frameworks",
    "-framework",
    "Sparkle",
    "-framework",
    "FlutterMacOS",
    "-framework",
    "WebKit",
    "-lsqlite3",
    main,
    extra,
    "-o",
    executable,
  );
  const entitlements = join(work, "test.plist");
  run(
    "codesign",
    "--force",
    "--sign",
    "-",
    "--timestamp=none",
    "--entitlements",
    entitlements,
    app,
  );
  run("codesign", "--verify", "--deep", "--strict", app);
  assert.equal(
    run(
      "plutil",
      "-extract",
      "CFBundleIdentifier",
      "raw",
      join(contents, "Info.plist"),
    ),
    testID,
  );
  return executable;
}

function fixture() {
  const source = old("apps/client/lib/data/store.dart");
  const schema = source.match(
    /db\.execute\('''\s*(CREATE TABLE items [\s\S]*?)'''\);/,
  );
  const outfits = old("apps/client/lib/data/outfit.dart").match(
    /_outfitSchema = '''([\s\S]*?)''';/,
  );
  assert(schema && outfits, "Old schema missing");
  const json = JSON.stringify({
    id: "ce9ed3cc-0738-4768-9a54-731af08ebd35",
    name: "隔离验收围巾",
    category: "衣橱",
    subcategory: "围巾",
    location: "衣柜验收层",
    tags: ["冬季"],
    purchased_on: "",
    photo_hash: "",
    created_at: "2026-01-01T00:00:00.000Z",
  });
  return (
    schema[1] +
    outfits[1] +
    `
      PRAGMA user_version=1;
      INSERT INTO items VALUES ('ce9ed3cc-0738-4768-9a54-731af08ebd35',
        'b942169f-f35b-42de-92c9-ae9132b16329',1767225600000000,'${json}');
      INSERT INTO outbox SELECT op_id FROM items;`
  );
}

async function check() {
  assert.equal(
    run("git", "rev-parse", baseline + "^{commit}"),
    "9deae67e8cdeb432944d42b7781cb4d2889cdda5",
  );
  assert(
    !existsSync(storage),
    "An old test inventory is present. Refusing to change it.",
  );
  const newer = unpack("0.4.0", 4);
  const older = unpack("0.3.0", 3);
  const xml = run(
    "python3",
    "-B",
    "-c",
    'import sys,plistlib; sys.path.insert(0,"scripts"); import sparkle; ' +
      "sys.stdout.buffer.write(plistlib.dumps(sparkle.sandbox(sys.argv[1])))",
    testID,
  );
  writeFileSync(join(work, "test.plist"), xml);
  compile(
    newer,
    viewer,
    join(root, "apps/client/apple/InventoryWebView.swift"),
  );
  const archive = join(older, "Contents/Resources/Probe.zip");
  run("ditto", "-c", "-k", "--keepParent", newer, archive);
  rmSync(newer, { recursive: true });
  const signature = sign(null, readFileSync(archive), pair.privateKey).toString(
    "base64",
  );
  run(
    "plutil",
    "-insert",
    "TestSignature",
    "-string",
    signature,
    join(older, "Contents/Info.plist"),
  );
  writeFileSync(join(older, "Contents/Resources/Fixture.sql"), fixture());
  const swift = join(work, "UpdateInstaller.swift");
  writeFileSync(swift, old("packaging/macos/UpdateInstaller.swift"));
  const exe = compile(older, installer, swift);
  run(exe);
  const deadline = Date.now() + 45_000;
  while (Date.now() < deadline) {
    const outcome = existsSync(marker) ? readFileSync(marker, "utf8") : "";
    if (outcome === "loaded " + older) {
      run("codesign", "--verify", "--deep", "--strict", older);
      const info = join(older, "Contents/Info.plist");
      assert.equal(
        run("plutil", "-extract", "CFBundleIdentifier", "raw", info),
        testID,
      );
      assert.equal(
        run("plutil", "-extract", "CFBundleVersion", "raw", info),
        "4",
      );
      console.log(
        "PASS isolated 0.3.0 Sparkle → 0.4.0 at original path, real AOT, TS ready, pending item and location",
      );
      return;
    }
    await delay(300);
  }
  throw Error(
    "No valid relaunch proof. Last state: " +
      (existsSync(marker) ? readFileSync(marker, "utf8") : "none"),
  );
}
try {
  await check();
} finally {
  if (
    existsSync(join(storage, "test-owner")) &&
    readFileSync(join(storage, "test-owner"), "utf8") === nonce
  ) {
    rmSync(storage, { recursive: true, force: true });
  }
  rmSync(marker, { force: true });
  rmSync(work, { recursive: true, force: true });
}
