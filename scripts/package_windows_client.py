"""Package a Flutter Windows x64 Release as a self-updating desktop client."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
CLIENT = ROOT / "apps/client"
EXE = "home_inventory.exe"
HELPER = "jiayou-update.exe"
MARKER = "jiayou-install.json"
REQUIRED = {
    EXE, "flutter_windows.dll", "sqlite3.dll", "data/icudtl.dat", "data/app.so",
    "data/flutter_assets/AssetManifest.bin", "file_selector_windows_plugin.dll",
    "flutter_secure_storage_windows_plugin.dll", "sqlite3_flutter_libs_plugin.dll",
}


def version():
    text = (CLIENT / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", text, re.MULTILINE)
    if not match:
        raise ValueError("Expected release version X.Y.Z+build")
    return match[1], int(match[2])


def digest(path):
    with path.open("rb") as fp:
        h = hashlib.sha256()
        for block in iter(lambda: fp.read(1024 * 1024), b""):
            h.update(block)
        return h.hexdigest()


def check_executable(path):
    with path.open("rb") as fp:
        header = fp.read(64)
        if len(header) != 64 or header[:2] != b"MZ":
            raise ValueError("Expected a Windows executable")
        fp.seek(struct.unpack_from("<I", header, 60)[0])
        if fp.read(6) != b"PE\0\0\x64\x86":
            raise ValueError("Expected a Windows x64 executable")


def files(release):
    # Include only Flutter runtime files. Reject links or junctions in the
    # asset tree before walking into them. Ignore debugger and build metadata.
    assets = {}
    seen = set()

    def collect(folder):
        for entry in folder.iterdir():
            rel = entry.relative_to(release).as_posix()
            info = entry.lstat()
            if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                raise ValueError("Unexpected link in Windows build")
            if stat.S_ISDIR(info.st_mode):
                if rel == "data" or rel == "data/flutter_assets" or rel.startswith("data/flutter_assets/"):
                    collect(entry)
            elif (rel in REQUIRED or rel.startswith("data/flutter_assets/") or
                  (folder == release and entry.suffix.lower() == ".dll")):
                if not stat.S_ISREG(info.st_mode) or rel.casefold() in seen:
                    raise ValueError("Unexpected or duplicate asset")
                if rel in REQUIRED and not info.st_size:
                    raise ValueError("Empty required runtime file")
                seen.add(rel.casefold())
                assets[rel] = entry

    collect(release)
    missing = REQUIRED - assets.keys()
    if missing:
        raise ValueError("Incomplete Windows build, missing " + ", ".join(sorted(missing)))
    check_executable(assets[EXE])
    return assets


def build_helper(path):
    key = (ROOT / "release/public-key.txt").read_text(encoding="ascii").strip()
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("Expected the release signing public key")
    env = dict(os.environ, GOOS="windows", GOARCH="amd64", CGO_ENABLED="0")
    subprocess.run(["go", "build", "-trimpath", "-buildvcs=false",
                    "-ldflags", f"-s -w -H=windowsgui -X main.releaseKey={key}",
                    "-o", path, "."], cwd=ROOT / "apps/updater", env=env, check=True)
    check_executable(path)


def package(release, output):
    if output.suffix.lower() != ".zip":
        raise ValueError("Expected a ZIP destination")
    assets = files(release)
    release_version, build = version()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        helper = Path(tmp).resolve() / HELPER
        build_helper(helper)
        assets[HELPER] = helper
        sdk = Path(subprocess.check_output(["go", "env", "GOROOT"], text=True).strip())
        assets["licenses/go-LICENSE"] = sdk / "LICENSE" if (sdk / "LICENSE").is_file() else sdk.parent / "LICENSE"
        temp = helper.parent / "client.zip"
        metadata = dict(product="app.jiayou.homeInventory", version=release_version, build=build, files={})
        with zipfile.ZipFile(temp, "w", zipfile.ZIP_DEFLATED) as bundle:
            for name, path in sorted(assets.items()):
                metadata["files"][name] = digest(path)
                bundle.write(path, name)
            bundle.writestr(MARKER, json.dumps(metadata, sort_keys=True))
        with zipfile.ZipFile(temp) as bundle:
            if (temp.stat().st_size > 512 << 20 or len(bundle.filelist) > 20000 or
                    sum(entry.file_size for entry in bundle.filelist) > 768 << 20 or
                    bundle.testzip() is not None):
                raise ValueError("Invalid or oversized Windows archive")
        checksum = digest(temp)
        temp.replace(output)
        output.with_suffix(".zip.sha256").write_text(checksum + "\n", encoding="ascii")
    print(output, checksum)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release", type=Path, default=CLIENT / "build/windows/x64/runner/Release")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/jiayou-windows-x64.zip")
    args = parser.parse_args()
    package(args.release, args.output)
