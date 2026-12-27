"""Build the client's locked macOS Swift plugins using Command Line Tools."""

from __future__ import annotations

import json
from pathlib import Path
import plistlib
import shutil
import subprocess


# These plugins use Swift sources only. The SQLite plugin's register() is empty:
# the CLT runner links the macOS system SQLite instead of fetching CSQLite via SPM.
_NATIVE = {"file_selector_macos", "flutter_secure_storage_darwin", "sqlite3_flutter_libs"}


def _sources(client: Path) -> dict[str, Path]:
    metadata = client / ".flutter-plugins-dependencies"
    if not metadata.is_file():
        raise RuntimeError(f"Run flutter pub get in {client} before compiling plugins")
    plugins = json.loads(metadata.read_text(encoding="utf-8"))["plugins"]["macos"]
    roots = {}
    for plugin in plugins:
        if not plugin.get("native_build", True):
            continue
        name = plugin["name"]
        platform = "darwin" if plugin.get("shared_darwin_source") else "macos"
        roots[name] = Path(plugin["path"]) / platform / name / "Sources" / name
    if roots.keys() != _NATIVE:
        raise RuntimeError(f"Review native plugin changes for CLT: {sorted(roots.keys() ^ _NATIVE)}")
    return roots


def build_plugins(client: Path, work: Path, engine: Path, deployment: str) -> list[Path]:
    """Return object files. Pass -I work and -lsqlite3 to the final swiftc link."""
    work.mkdir(parents=True, exist_ok=True)
    sdk = subprocess.check_output(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True
    ).strip()
    objects = []
    for name, root in _sources(client).items():
        sources = sorted(root.rglob("*.swift"))
        if not sources:
            raise FileNotFoundError(f"No Swift sources in {root}. Run flutter pub get.")
        output = work / f"{name}.o"
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "5", "-sdk", sdk,
            "-target", f"arm64-apple-macosx{deployment}", "-F", engine,
            "-module-cache-path", work / "swift-module-cache",
            "-parse-as-library", "-module-name", name,
            "-emit-module", "-emit-module-path", work / f"{name}.swiftmodule",
            "-O", "-whole-module-optimization", "-c", "-o", output, *sources,
        ], check=True)
        objects.append(output)
    return objects


def copy_plugin_resources(client: Path, resources: Path) -> None:
    """Keep each plugin's privacy manifest in its own SwiftPM-style bundle."""
    for name, root in _sources(client).items():
        source = root / "Resources"
        if not source.is_dir():
            continue
        contents = resources / f"{name}_{name}.bundle" / "Contents"
        shutil.copytree(source, contents / "Resources", dirs_exist_ok=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "app.jiayou.resources." + name.replace("_", "-"),
            "CFBundleName": name,
            "CFBundlePackageType": "BNDL",
            "CFBundleVersion": "1",
        }))
