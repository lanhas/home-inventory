"""Run from a source checkout with Go, Flutter and Python installed."""
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
hub = root / "apps" / "hub"
app = root / "apps" / "client"
artifacts = root / ".build"
artifacts.mkdir(exist_ok=True)
binary = artifacts / ("homehub.exe" if os.name == "nt" else "homehub")
flutter = "flutter.bat" if os.name == "nt" else "flutter"
dart = "dart.bat" if os.name == "nt" else "dart"


def run(folder, *command, **settings):
    print(">", *command, flush=True)
    subprocess.run(command, cwd=folder, env={**os.environ, **settings}, check=True)


run(root, sys.executable, "-I", "-B", "scripts/release_client.py", "check")
run(root, sys.executable, "-I", "-B", "scripts/test_check_sync.py")
run(root / "apps/updater", "go", "test", "-count=1", "./...")
run(root / "apps/updater", "go", "vet", "./...")
run(root / "apps/updater", "go", "vet", "./...", GOOS="windows", GOARCH="amd64")
run(hub, "go", "test", "-count=1", "./...")
run(hub, "go", "vet", "./...")
run(hub, "go", "build", "-trimpath", "-o", str(binary), "./cmd/homehub", CGO_ENABLED="0")
if sys.platform != "win32":
    run(hub, "go", "build", "-trimpath", "-o", str(artifacts / "homehub.exe"),
        "./cmd/homehub", CGO_ENABLED="0", GOOS="windows", GOARCH="amd64")
run(app, flutter, "pub", "get")
run(app, flutter, "analyze", "--no-pub")
run(app, flutter, "test", "--no-pub", "--reporter", "expanded")
run(app, dart, "run", "tool/replication_smoke.dart", str(binary))
