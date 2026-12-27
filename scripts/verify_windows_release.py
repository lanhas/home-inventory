"""Use after building the Windows Release client and the Go host from this checkout.

python scripts/verify_windows_release.py [--tools-root ../tools] [--hub .build/homehub.exe]
The production runner and native plugins are copied. Only the test copy gets
a different AOT entry point, which uses LocalHome with isolated application data.
"""
import argparse
from contextlib import closing, contextmanager
import hashlib
import ipaddress
import os
from pathlib import Path
import shutil
import sqlite3
import ssl
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CLIENT = ROOT / "apps/client"
RELEASE = CLIENT / "build/windows/x64/runner/Release"
SAMPLE = ROOT / "prototype/catalog.png"


def prepare(work, args):
    env = dict(os.environ, FLUTTER_SUPPRESS_ANALYTICS="true", DART_SUPPRESS_ANALYTICS="true")
    if args.tools_root:
        tools = args.tools_root.resolve()
        env.update(FLUTTER_ROOT=str(tools / "flutter"), PUB_CACHE=str(tools / "pub"))
        env["PATH"] = str(tools / "flutter/bin") + os.pathsep + env["PATH"]
    flutter = shutil.which("flutter.bat", path=env["PATH"])
    if not flutter:
        raise RuntimeError("Set Flutter on PATH or provide --tools-root")
    # Use the same Flutter SDK and package configuration as the ordinary build.
    for f in RELEASE.iterdir():
        if f.is_file():
            shutil.copyfile(f, work / f.name)
    shutil.copyfile(args.hub, work / "homehub.exe")
    shutil.copyfile(SAMPLE, work / "picker.png")
    bundle = work / "data"
    bundle.mkdir()
    shutil.copyfile(RELEASE / "data/icudtl.dat", bundle / "icudtl.dat")
    subprocess.run([
        flutter, "assemble", "--no-version-check", f"--output={bundle}",
        "-dTargetPlatform=windows-x64", "-dBuildMode=release",
        "-dTargetFile=tool/windows_release_smoke.dart", "release_bundle_windows-x64_assets",
    ], cwd=CLIENT, env=env, check=True)
    shutil.copyfile(bundle / "windows/app.so", bundle / "app.so")


@contextmanager
def serve(work, port=0):
    cmd = [work / "homehub.exe", "serve", "-data", work / "host",
           "-listen", f"127.0.0.1:{port}", "-require-existing"]
    if port:
        cmd.append("-require-identity")
    with subprocess.Popen(cmd, cwd=work, stderr=subprocess.PIPE,
                          creationflags=subprocess.CREATE_NO_WINDOW) as hub:
        try:
            ready = hub.stderr.readline()
            if b"HTTPS 127.0.0.1:" not in ready:
                raise RuntimeError("Temporary homehub failed to start")
            yield int(ready.split(b"HTTPS 127.0.0.1:")[1].split()[0])
            if hub.poll() is not None:
                raise RuntimeError("Temporary homehub exited with the client")
        finally:
            if hub.poll() is None:
                hub.terminate()


def client(work, port, mode, *extra):
    with subprocess.Popen([work / "home_inventory.exe", mode, str(port), *extra], cwd=work) as app:
        try:
            if mode == "retry":
                deadline = time.monotonic() + 30
                while not (work / "ready").exists():
                    if app.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("Client did not recover its offline queue")
                    time.sleep(0.1)
                with serve(work, port):
                    app.wait(timeout=40)
            else:
                app.wait(timeout=45)
            report = work / f"{mode}.result"
            if app.returncode != 0 or report.read_text() != "PASS":
                raise RuntimeError(f"Release client failed during {mode}")
        finally:
            if app.poll() is None:
                app.kill()
    print(f"PASS Windows Release {mode}", flush=True)


def verify(work):
    host = work / "host"
    subprocess.run([work / "homehub.exe", "init-db", "-data", host], check=True)
    with serve(work) as port:
        client(work, port, "pair")
    client(work, port, "offline")
    (work / "picker.png").unlink()
    client(work, port, "retry")

    uri = (host / "inventory.sqlite").as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        for table in ["devices", "items", "op_receipts", "changelog", "media"]:
            if db.execute(f"SELECT COUNT(*) FROM {table}").fetchone() != (1,):
                raise RuntimeError(f"Unexpected {table} count")
        expected = SAMPLE.read_bytes()
        digest = hashlib.sha256(expected).hexdigest()
        if db.execute("SELECT photo_hash FROM items").fetchone() != (digest,):
            raise RuntimeError("Unexpected photo reference")
        if (host / "media" / digest).read_bytes() != expected:
            raise RuntimeError("Uploaded image differs from fixture")
    print("PASS restored pairing, automatic upload, one receipt and byte-identical photo")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tools-root", type=Path)
    parser.add_argument("--hub", type=Path, default=ROOT / ".build/homehub.exe")
    parser.add_argument("--health-host", type=ipaddress.IPv4Address)
    parser.add_argument("--health-port", type=int, default=8443)
    parser.add_argument("--health-cert", type=Path, help="Trusted public-only homehub PEM certificate")
    args = parser.parse_args()
    if bool(args.health_host) != bool(args.health_cert) or not 1 <= args.health_port <= 65535:
        parser.error("Provide both --health-host and --health-cert, and a valid port")
    if os.name != "nt" or not (RELEASE / "home_inventory.exe").is_file():
        parser.error("Build the Windows x64 Release application first")
    if not args.hub.is_file():
        parser.error("Build homehub.exe first or provide --hub")
    (ROOT / ".build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="home-release-", dir=ROOT / ".build") as tmp:
        prepare(Path(tmp), args)
        if args.health_host:
            pem = args.health_cert.read_text(encoding="ascii").strip()
            if "PRIVATE KEY" in pem or pem.count("-----BEGIN CERTIFICATE-----") != 1:
                parser.error("Use a single public certificate, never identity.pem")
            der = ssl.PEM_cert_to_DER_cert(pem)
            (Path(tmp) / "public.crt").write_text(ssl.DER_cert_to_PEM_cert(der), encoding="ascii")
            client(Path(tmp), args.health_port, "health", str(args.health_host))
        verify(Path(tmp))
