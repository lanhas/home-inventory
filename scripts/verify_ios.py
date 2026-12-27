"""Read-only iOS preflight by default. --build also resolves dependencies and
builds an unsigned device app. No signing, installation, pairing or service calls.
"""
import argparse
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET


CLIENT = Path(__file__).resolve().parents[1] / "apps" / "client"
IOS = CLIENT / "ios"
PERMISSIONS = ("NSCameraUsageDescription", "NSPhotoLibraryUsageDescription",
               "NSLocalNetworkUsageDescription")
PLUGINS = {"image_picker_ios", "flutter_secure_storage_darwin",
           "sqlite3_flutter_libs", "path_provider_foundation"}


def require(valid, reason):
    if not valid:
        raise ValueError(reason)


def version(value):
    parts = [int(x) for x in value.split(".")]
    return tuple((parts + [0, 0])[:3])


def info_plist(path):
    info = plistlib.loads(path.read_bytes())
    for key in PERMISSIONS:
        require(info.get(key, "").strip(), f"{path.name} missing {key}")
    return info


def check_project():
    workspace = ET.parse(IOS / "Runner.xcworkspace/contents.xcworkspacedata")
    require(any(ref.get("location", "").endswith(":Runner.xcodeproj")
                for ref in workspace.iter("FileRef")), "Runner.xcodeproj missing from workspace")
    info_plist(IOS / "Runner/Info.plist")
    path = IOS / "Runner.xcodeproj/project.pbxproj"
    project = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", path]))
    objects = project["objects"]
    owner = objects[project["rootObject"]]
    runner = next((objects[k] for k in owner["targets"] if objects[k]["name"] == "Runner"), None)
    require(runner, "Runner target missing")

    def configs(target):
        ids = objects[target["buildConfigurationList"]]["buildConfigurations"]
        return {objects[k]["name"]: objects[k]["buildSettings"] for k in ids}

    common, app = configs(owner), configs(runner)
    minimums = []
    for name in ("Debug", "Profile", "Release"):
        settings = {**common[name], **app[name]}
        minimums.append(settings["IPHONEOS_DEPLOYMENT_TARGET"])
        require(settings.get("PRODUCT_BUNDLE_IDENTIFIER"), f"{name} bundle ID missing")
        require(settings["INFOPLIST_FILE"] == "Runner/Info.plist", f"{name} unexpected Info.plist")
        entitlements = plistlib.loads((IOS / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
        require("keychain-access-groups" in entitlements, f"{name} missing Keychain configuration")
    target = min(minimums, key=version)
    print(f"PASS Runner Debug/Profile/Release (minimum iOS {target}), permissions and entitlements")
    return target


def check_plugins(target):
    metadata = json.loads((CLIENT / ".flutter-plugins-dependencies").read_text(encoding="utf-8"))
    plugins = {entry["name"]: entry for entry in metadata["plugins"]["ios"]}
    require(PLUGINS <= plugins.keys(), f"Missing iOS plugins: {sorted(PLUGINS - plugins.keys())}")
    lock = (CLIENT / "pubspec.lock").read_text(encoding="utf-8")
    for name, plugin in sorted(plugins.items()):
        root = Path(plugin["path"])
        source = (root / "pubspec.yaml").read_text(encoding="utf-8")
        installed = re.search(r"^version:\s*([\w.+-]+)", source, re.M)
        locked = re.search(rf'^  {re.escape(name)}:\n(?:    .*\n)*?    version: "([^"]+)"', lock, re.M)
        require(installed and locked and installed[1] == locked[1], f"Plugin version mismatch: {name}")
        if not plugin["native_build"]:
            require("dartPluginClass:" in source, f"{name} Dart plugin class missing")
            print(f"PASS {name} {installed[1]} (Dart registration)")
            continue
        folder = root / ("darwin" if plugin.get("shared_darwin_source") else "ios")
        patterns = ((folder / name / "Package.swift", r'\.iOS\("([0-9.]+)"\)'),
                    (folder / f"{name}.podspec", r"""(?:ios\.deployment_target\s*=|platform\s*=\s*:ios,)\s*['"]([0-9.]+)"""))
        minimums = []
        for path, regex in patterns:
            if path.exists():
                match = re.search(regex, path.read_text(encoding="utf-8"))
                require(match, f"Check deployment target manually: {path.name} of {name}")
                minimums.append(match[1])
        require(minimums, f"No iOS platform declaration found for {name}")
        minimum = max(minimums, key=version)
        require(version(target) >= version(minimum), f"{name} requires iOS {minimum}, found {target}")
        print(f"PASS {name} {installed[1]} (declared minimum iOS {minimum})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true", help="also run flutter build ios --release --no-codesign")
    args = parser.parse_args()
    if sys.platform != "darwin":
        print("BLOCKED iOS verification requires macOS")
        return 2
    target = check_project()
    missing = []
    flutter = shutil.which("flutter")
    if not flutter:
        missing.append("Flutter SDK not on PATH")
    for label, command in [
        ("full Xcode", ["xcrun", "xcodebuild", "-version"]),
        ("iPhoneOS SDK", ["xcrun", "--sdk", "iphoneos", "--show-sdk-path"]),
    ]:
        result = subprocess.run(command, text=True, capture_output=True)
        if result.returncode:
            missing.append(label + " unavailable: " + result.stderr.strip().split("\n")[0])
        else:
            print(f"PASS {label}: {result.stdout.strip().splitlines()[0]}")

    if args.build and not missing:
        subprocess.run(["node", "--experimental-strip-types", "scripts/verify.ts", "--build-web"],
                       cwd=CLIENT.parents[1], check=True)
        subprocess.run([flutter, "pub", "get", "--enforce-lockfile"], cwd=CLIENT, check=True)
    try:
        check_plugins(target)
    except FileNotFoundError:
        missing.append("Plugin metadata or cache missing. Run flutter pub get --enforce-lockfile in apps/client")
    if missing:
        for reason in missing:
            print(f"BLOCKED {reason}")
        return 2
    if args.build:
        subprocess.run([flutter, "build", "ios", "--no-pub", "--release", "--no-codesign"],
                       cwd=CLIENT, check=True)
        app = CLIENT / "build/ios/iphoneos/Runner.app"
        binary = app / info_plist(app / "Info.plist")["CFBundleExecutable"]
        archs = subprocess.check_output(["xcrun", "lipo", "-archs", binary], text=True)
        require("arm64" in archs.split(), "Device binary missing arm64")
        print(f"PASS unsigned arm64 build: {app}")
    else:
        print("PASS preflight only. Use --build to compile.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError, ET.ParseError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as exc:
        print(f"FAIL {exc}", file=sys.stderr)
        sys.exit(1)
