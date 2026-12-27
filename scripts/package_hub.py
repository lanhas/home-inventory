"""Build and bundle the standalone Windows home service and setup scripts."""
import hashlib
import os
import re
from pathlib import Path
import subprocess
import zipfile

root = Path(__file__).resolve().parents[1]
build = root / ".build"
build.mkdir(exist_ok=True)
dist = root / "dist"
dist.mkdir(exist_ok=True)
exe = build / "homehub.exe"
source = root / "packaging" / "windows"
version = (root / "apps/hub/cmd/homehub/VERSION.txt").read_text(encoding="ascii").strip()
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    raise RuntimeError("Invalid homehub version")
build_env = {**os.environ, "GOOS": "windows", "GOARCH": "amd64", "CGO_ENABLED": "0"}
subprocess.run(
    ["go", "build", "-trimpath", "-buildvcs=false", "-o", str(exe), "./cmd/homehub"],
    env=build_env,
    cwd=root / "apps" / "hub", check=True,
)
bundle = dist / "homehub-windows-x64.zip"
modules = subprocess.check_output(
    ["go", "list", "-deps", "-f", "{{if .Module}}{{.Module.Path}} {{.Module.Dir}}{{end}}", "./cmd/homehub"],
    cwd=root / "apps" / "hub", env=build_env, text=True)
with zipfile.ZipFile(bundle, "w", zipfile.ZIP_DEFLATED) as output:
    output.write(exe, exe.name)
    output.writestr("VERSION.txt", version + "\n")
    go_root = Path(subprocess.check_output(["go", "env", "GOROOT"], text=True).strip())
    go_license = go_root / "LICENSE"
    if not go_license.exists():  # Homebrew installs it beside libexec.
        go_license = go_root.parent / "LICENSE"
    output.write(go_license, "licenses/go-LICENSE")
    for line in sorted(set(modules.splitlines())):
        if line and not line.startswith("homeinventory/hub "):
            module, path = line.split(" ", 1)
            for file in Path(path).iterdir():
                if file.is_file() and file.name.upper().startswith(("LICENSE", "NOTICE", "COPYING")):
                    output.write(file, "licenses/" + module + "/" + file.name)
    for path in sorted(source.glob("*.ps1")) + [source / "check-health.py", source / "README.md"]:
        output.write(path, path.name)
    output.writestr("SHA256SUMS.txt", hashlib.sha256(exe.read_bytes()).hexdigest() + "  homehub.exe\n")
with zipfile.ZipFile(bundle) as package:
    if package.testzip() is not None or "upgrade-hub.ps1" not in package.namelist():
        raise RuntimeError("ZIP validation failed")
checksum = hashlib.sha256(bundle.read_bytes()).hexdigest()
bundle.with_suffix(".zip.sha256").write_text(checksum + "\n", encoding="ascii")
print("homehub", version, bundle, checksum)
