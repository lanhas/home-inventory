"""Exercise an actual sandboxed Sparkle install and relaunch on Apple Silicon.

Run on the local signing Mac with python3 -B scripts/sparkle_smoke.py. Only the
temporary test application uses the isolated updatetest bundle ID. This tests
the native installer and does not make any GitHub Release requests.
"""
import platform
from pathlib import Path
import plistlib
import secrets
import shutil
import subprocess
import tempfile
import time

import sparkle

ROOT = sparkle.ROOT
BUNDLE = "app.jiayou.homeInventory.updatetest"
SOURCES = ROOT / "packaging/macos"


def run(*command):
    subprocess.run(command, cwd=ROOT, check=True)


def build(work, version, nonce, newer=None):
    app = work / str(version) / "UpdateTest.app"
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Resources").mkdir()
    sparkle.add_sparkle(contents)
    exe = contents / "MacOS/UpdateTest"
    info = dict(CFBundleIdentifier=BUNDLE, CFBundleName="UpdateTest",
                CFBundleVersion=str(version), CFBundleShortVersionString=f"0.3.{version - 3}",
                CFBundlePackageType="APPL", CFBundleExecutable="UpdateTest", LSUIElement=True,
                NSPrincipalClass="NSApplication", TestNonce=nonce, **sparkle.metadata())
    if newer is None:
        run("xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macosx14.0",
            "-F", contents / "Frameworks", "-framework", "Sparkle", "-Xlinker", "-rpath",
            "-Xlinker", "@executable_path/../Frameworks", SOURCES / "UpdateSmoke.swift",
            SOURCES / "UpdateInstaller.swift", "-o", exe)
    else:
        shutil.copy2(newer / "Contents/MacOS/UpdateTest", exe)
        archive = contents / "Resources/Payload.zip"
        run("ditto", "-c", "-k", "--keepParent", newer, archive)
        info["TestSignature"] = subprocess.check_output(
            ["go", "run", "scripts/release/main.go", "sign", archive], cwd=ROOT, text=True
        ).strip()
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--sign", "-", "--timestamp=none",
        "--entitlements", work / "test.entitlements", app)
    run("codesign", "--verify", "--deep", "--strict", app)
    return app


def verify(work):
    nonce = secrets.token_hex(12)
    marker = Path.home() / "Library/Containers" / BUNDLE / "Data/Library/Caches" / f"restart-{nonce}"
    (work / "test.entitlements").write_bytes(plistlib.dumps(sparkle.sandbox(BUNDLE)))
    newer = build(work, 4, nonce)
    original = build(work, 3, nonce, newer)
    # Leave no other copy to launch.
    shutil.rmtree(newer)
    try:
        subprocess.run([original / "Contents/MacOS/UpdateTest"], stdin=subprocess.DEVNULL,
                       check=True, timeout=65)
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            if marker.exists() and marker.read_text() == f"relaunched {original}":
                break
            time.sleep(0.25)
        else:
            raise RuntimeError("No relaunch confirmation from updated sandbox")
        run("codesign", "--verify", "--deep", "--strict", original)
        installed = plistlib.loads((original / "Contents/Info.plist").read_bytes())
        if installed["CFBundleIdentifier"] != BUNDLE or installed["CFBundleVersion"] != "4":
            raise RuntimeError("Unexpected installed version")
        print("PASS invalid signature rejected, sandbox updated 0.3.0 -> 0.3.1 and relaunched at original path")
    finally:
        marker.unlink(missing_ok=True)


if __name__ == "__main__":
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("Requires an Apple Silicon Mac")
    (ROOT / ".build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / ".build", prefix="update-smoke-") as tmp:
        verify(Path(tmp))
