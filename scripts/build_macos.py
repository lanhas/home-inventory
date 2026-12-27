"""Build a local Apple Silicon Release app with Flutter + Apple CLT, without Xcode.

Run after 'flutter pub get --enforce-lockfile' in apps/client. No SDK files are
modified. Only the optional smoke runner uses the isolated alternate entrypoint.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

import sparkle
from macos_plugins import build_plugins, copy_plugin_resources

ROOT = Path(__file__).resolve().parents[1]
CLIENT = ROOT / "apps/client"
MACOS = CLIENT / "macos"
DEPLOYMENT = "14.0"
EXE = "home_inventory"


def run(*cmd):
    subprocess.run(cmd, cwd=CLIENT, check=True)


def add_icon(work: Path, resources: Path):
    icons = MACOS / "Runner/Assets.xcassets/AppIcon.appiconset"
    iconset = work / "AppIcon.iconset"
    iconset.mkdir()
    for entry in json.loads((icons / "Contents.json").read_text())["images"]:
        scale = "@2x" if entry["scale"] == "2x" else ""
        shutil.copy(icons / entry["filename"], iconset / f"icon_{entry['size']}{scale}.png")
    run("iconutil", "-c", "icns", iconset, "-o", resources / "AppIcon.icns")


def add_metadata(contents: Path, smoke: bool):
    info = plistlib.loads((MACOS / "Runner/Info.plist").read_bytes())
    info.pop("NSMainNibFile", None)
    info.pop("NSHumanReadableCopyright", None)
    version = re.search(r"(?m)^version:\s*([0-9.]+)\+([0-9]+)", (CLIENT / "pubspec.yaml").read_text())
    bundle = re.search(r"(?m)^PRODUCT_BUNDLE_IDENTIFIER\s*=\s*(\S+)",
                       (MACOS / "Runner/Configs/AppInfo.xcconfig").read_text())
    if not version or not bundle:
        raise RuntimeError("Missing application version or bundle ID")
    name = "家有联调" if smoke else "家有"
    info.update(
        CFBundleDevelopmentRegion="zh_CN",
        CFBundleExecutable=EXE,
        CFBundleIdentifier=bundle[1] + (".smoke" if smoke else ""),
        CFBundleName=name, CFBundleDisplayName=name,
        CFBundleIconFile="AppIcon.icns",
        CFBundleShortVersionString=version[1],
        CFBundleVersion=version[2],
        LSMinimumSystemVersion=DEPLOYMENT,
        NSHighResolutionCapable=True,
        **sparkle.metadata(),
    )
    if smoke:
        info["LSUIElement"] = True
    blob = plistlib.dumps(info)
    if b"$(" in blob:
        raise RuntimeError("Info.plist has unresolved build settings")
    (contents / "Info.plist").write_bytes(blob)
    return info["CFBundleIdentifier"]


def build(smoke: bool):
    if sys.platform != "darwin" or platform.machine() != "arm64":
        raise SystemExit("Use an Apple Silicon Mac for the CLT build")
    flutter = shutil.which("flutter")
    if not flutter:
        raise SystemExit("Add the Flutter SDK bin directory to PATH")
    run("node", "--experimental-strip-types", ROOT / "scripts/verify.ts", "--build-web")
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    work = ROOT / ".build" / ("macos-smoke" if smoke else "macos")
    work.mkdir(parents=True, exist_ok=True)
    engine = work / "assembled"
    target = "tool/mac_release_smoke.dart" if smoke else "lib/main.dart"
    print("Flutter ARM64 Release:", target, flush=True)
    run(flutter, "assemble", "--no-version-check", f"--output={engine}",
        "-dTargetPlatform=darwin", "-dDarwinArchs=arm64", "-dBuildMode=release",
        "-dTreeShakeIcons=false", f"-dTargetFile={target}", "release_macos_bundle_flutter_assets")

    modules = work / "plugins"
    objects = build_plugins(CLIENT, modules, engine, DEPLOYMENT)
    with tempfile.TemporaryDirectory(dir=work) as staging:
        stage = Path(staging)
        app = stage / ("家有联调.app" if smoke else "家有.app")
        contents = app / "Contents"
        resources = contents / "Resources"
        frameworks = contents / "Frameworks"
        executable = contents / "MacOS" / EXE
        for folder in [resources, frameworks, executable.parent]:
            folder.mkdir(parents=True, exist_ok=True)
        identifier = add_metadata(contents, smoke)
        entitlements = stage / "Release.entitlements"
        entitlements.write_bytes(plistlib.dumps(sparkle.sandbox(identifier)))
        sparkle.add_sparkle(contents)
        add_icon(stage, resources)
        copy_plugin_resources(CLIENT, resources)
        for src in [engine / "FlutterMacOS.framework", engine / "App.framework",
                    *(engine / "native_assets").glob("*.framework")]:
            dst = frameworks / src.name
            shutil.copytree(src, dst, symlinks=True)
            run("codesign", "--force", "--sign", "-", "--timestamp=none", dst)
        if not (frameworks / "objective_c.framework/objective_c").is_file():
            raise RuntimeError("Missing path_provider native asset")
        run("xcrun", "swiftc", "-swift-version", "5", "-sdk", sdk,
            "-target", f"arm64-apple-macosx{DEPLOYMENT}", "-O", "-whole-module-optimization",
            "-module-cache-path", modules / "swift-module-cache",
            "-I", modules, "-F", frameworks, "-framework", "FlutterMacOS", "-framework", "Sparkle",
            "-framework", "WebKit", "-lsqlite3",
            "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
            *(["-D", "SMOKE_TEST"] if smoke else []),
            ROOT / "packaging/macos/main.swift", ROOT / "packaging/macos/UpdateInstaller.swift",
            CLIENT / "apple/InventoryWebView.swift", MACOS / "Flutter/GeneratedPluginRegistrant.swift",
            *objects, "-o", executable)
        run("codesign", "--force", "--sign", "-", "--timestamp=none",
            "--entitlements", entitlements, app)
        run("codesign", "--verify", "--deep", "--strict", app)
        destination = work / app.name
        if destination.exists():
            if destination.is_symlink() or not (destination / "Contents/MacOS" / EXE).is_file():
                raise RuntimeError(f"Unexpected destination: {destination}")
            destination.rename(stage / "previous.app")
        app.rename(destination)
    print("Built", destination)
    if not smoke:
        dist = ROOT / "dist"
        dist.mkdir(exist_ok=True)
        archive = dist / "jiayou-macos-arm64.zip"
        run("ditto", "-c", "-k", "--keepParent", destination, archive)
        archive.with_suffix(".zip.sha256").write_text(
            hashlib.sha256(archive.read_bytes()).hexdigest() + "\n", encoding="ascii")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="build the separate verification runner")
    options = parser.parse_args()
    os.environ["FLUTTER_SUPPRESS_ANALYTICS"] = "true"
    build(options.smoke)
