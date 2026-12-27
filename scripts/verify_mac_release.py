"""Exercise the isolated macOS AOT test entry point, never the household app.

Run scripts/build_macos.py --smoke and build .build/homehub first. Each run
uses a temporary local hub, a separate SQLite directory and a random Keychain
service. Optional --public-cert and --lan-ip perform a separate read-only
HTTPS health check using a single trusted PEM certificate, never identity.pem.
"""

import argparse
from contextlib import closing, contextmanager
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import secrets
import select
import signal
import sqlite3
import ssl
import subprocess
import sys
import tempfile

import sparkle

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / ".build/macos-smoke/家有联调.app"
SAMPLE = ROOT / "prototype/catalog.png"


@contextmanager
def serve(hub, work, port):
    cmd = [hub, "serve", "-data", work / "host", "-listen", f"127.0.0.1:{port}",
           "-require-existing"]
    if port:
        cmd.append("-require-identity")
    with subprocess.Popen(cmd, cwd=work, stderr=subprocess.PIPE) as server:
        try:
            if not select.select([server.stderr], [], [], 12)[0]:
                raise RuntimeError("Temporary homehub startup timed out")
            line = server.stderr.readline()
            if b"HTTPS 127.0.0.1:" not in line:
                raise RuntimeError("Temporary homehub failed to start")
            yield int(line.split(b"HTTPS 127.0.0.1:")[1].split()[0])
            if server.poll() is not None:
                raise RuntimeError("Temporary hub exited prematurely")
        finally:
            if server.poll() is None:
                server.send_signal(signal.SIGINT)
                try:
                    server.wait(timeout=16)
                except subprocess.TimeoutExpired:
                    server.kill()
                    raise


def run_client(binary, hub, work, run_id, port, mode, invite=None, lan_ip=None, pin=None):
    env = dict(os.environ, HOME_SMOKE_MODE=mode,
               HOME_SMOKE_PORT=str(port), HOME_SMOKE_ID=run_id)
    if mode == "health":
        env["HOME_SMOKE_LAN_IP"] = str(lan_ip)
        env["HOME_SMOKE_PIN"] = pin
    # The CLI drives the test over pipes only. The signed app creates and
    # cleans its own disposable store inside the smoke bundle's sandbox.
    with subprocess.Popen([binary], env=env, stdin=subprocess.PIPE, bufsize=0,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        try:
            if mode in ("retry", "retry-edit"):
                if not select.select([proc.stdout], [], [], 35)[0]:
                    raise RuntimeError("Offline queue restore timed out")
                first = proc.stdout.readline()
                if first.strip() == b"HOME_SMOKE READY":
                    # Only the hub restarts. The client schedules its own retry.
                    with serve(hub, work, port):
                        output, _ = proc.communicate(timeout=40)
                else:
                    output = first
                    proc.wait(timeout=5)
            else:
                payload = SAMPLE.read_bytes() if mode == "offline" else invite
                output, _ = proc.communicate(input=payload, timeout=45)
            signals = [s for s in output.splitlines() if s.startswith(b"HOME_SMOKE ")]
            if proc.returncode != 0 or signals != [b"HOME_SMOKE PASS"]:
                failure = next((s for s in signals if s.startswith(b"HOME_SMOKE FAIL ")), b"no result")
                raise RuntimeError(f"Mac Release {mode}: exit {proc.returncode}, {failure!r}")
        finally:
            if proc.poll() is None:
                proc.kill()
    print(f"PASS Mac Release {mode}", flush=True)


def verify(binary, hub, work, run_id):
    host = work / "host"
    subprocess.run([hub, "init-db", "-data", host], check=True, stdout=subprocess.DEVNULL)
    uri = (host / "inventory.sqlite").as_uri() + "?mode=ro"

    def client(mode, invite=None):
        run_client(binary, hub, work, run_id, port, mode, invite)

    port = 0
    try:
        with serve(hub, work, 0) as port:
            invite = subprocess.check_output(
                [hub, "invite", "-data", host, "-address", f"https://127.0.0.1:{port}"],
                timeout=12,
            )
            client("pair", invite)
            del invite
        client("offline")
        client("retry")
        with closing(sqlite3.connect(uri, uri=True)) as db:
            [(op_id,)] = db.execute("SELECT op_id FROM op_receipts")
        with serve(hub, work, port):
            client("replay")
            # Cross-check the same read-only report used on the Windows hub
            # while the real Go service still has the disposable database open.
            summary = json.loads(subprocess.check_output([
                sys.executable, "-I", "-B", ROOT / "scripts/check_sync.py",
                "--data", host,
            ], timeout=15))
            if (summary["paired"]["macos"] != 1 or summary["receipts"]["macos"] != 1 or
                    any(summary[key] != 1 for key in ("items", "photos", "changes", "latest_seq"))):
                raise RuntimeError("Aggregate counts did not match the Mac upload")
            print("PASS read-only host report matches Mac registration and single upload")
        client("offline-edit")
        client("retry-edit")
        with serve(hub, work, port):
            client("replay-edit")
    finally:
        if port:
            client("clean")

    with closing(sqlite3.connect(uri, uri=True)) as db:
        for table in ["devices", "items", "media", "op_receipts", "changelog"]:
            count = 2 if table in ("changelog", "op_receipts") else 1
            if db.execute(f"SELECT COUNT(*) FROM {table}").fetchone() != (count,):
                raise RuntimeError(f"Unexpected {table} count")
        if db.execute("SELECT op_id FROM op_receipts WHERE revision=1").fetchone() != (op_id,):
            raise RuntimeError("Unexpected receipt ID")
        initial, edited = [json.loads(row[0]) for row in db.execute(
            "SELECT item_json FROM changelog ORDER BY seq")]
        if (initial["location"] != "主卧 / 衣柜 / 上层" or
                any(initial[key] != edited[key] for key in ("id", "created_at", "photo_hash"))):
            raise RuntimeError("Edit did not preserve original identity and cover")
        (item_json, photo) = db.execute("SELECT item_json, photo_hash FROM items").fetchone()
        item = json.loads(item_json)
        if (item != edited or item["location"] != "玄关 / 挂架" or item["name"] != "格纹羊毛围巾" or
                item["tags"] != ["冬季", "通勤"] or item["purchased_on"] != "2026-11-05"):
            raise RuntimeError("Item metadata changed")
        expected = SAMPLE.read_bytes()
        if (hashlib.sha256(expected).hexdigest() != photo or item["photo_hash"] != photo or
                (host / "media" / photo).read_bytes() != expected):
            raise RuntimeError("Photo differs from original")
    print("PASS sandboxed Keychain pairing, automatic retry, replay deduplication, "
          "audit, one creation, one edit and byte-identical photo")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=APP)
    parser.add_argument("--hub", type=Path, default=ROOT / ".build/homehub")
    parser.add_argument("--public-cert", type=Path, help="Trusted public-only PEM file")
    parser.add_argument("--lan-ip", type=ipaddress.IPv4Address)
    parser.add_argument("--lan-port", type=int, default=8443)
    parser.add_argument("--health-only", action="store_true",
                        help="Skip the isolated local pairing and upload test")
    args = parser.parse_args()
    binary = args.app.resolve() / "Contents/MacOS/home_inventory"
    if sys.platform != "darwin" or not binary.is_file():
        parser.error("Build the macOS smoke application with --smoke first")
    info = plistlib.loads((binary.parents[1] / "Info.plist").read_bytes())
    if not info.get("CFBundleIdentifier", "").endswith(".smoke"):
        parser.error("Refusing to launch a non-test app; use build_macos.py --smoke")
    signed = subprocess.check_output(
        ["codesign", "-d", "--entitlements", "-", "--xml", args.app], stderr=subprocess.DEVNULL)
    expected = sparkle.sandbox(info["CFBundleIdentifier"])
    if not expected.get("com.apple.security.app-sandbox") or plistlib.loads(signed) != expected:
        parser.error("Rebuild --smoke with the same sandbox entitlements as the Release client")
    if not args.health_only and not args.hub.is_file():
        parser.error("Build .build/homehub first or provide --hub")
    if bool(args.public_cert) != bool(args.lan_ip) or (args.health_only and not args.public_cert):
        parser.error("--public-cert and --lan-ip are both required for health checks")
    if not 1 <= args.lan_port <= 65535:
        parser.error("Invalid LAN port")
    run_id = secrets.token_hex(16)
    with tempfile.TemporaryDirectory(prefix=f"home-mac-{run_id}-") as tmp:
        work = Path(tmp).resolve()
        if args.public_cert:
            if args.public_cert.name.lower() == "identity.pem":
                parser.error("Only a public certificate is accepted")
            pem = args.public_cert.read_text(encoding="ascii").strip()
            if ("PRIVATE KEY" in pem or pem.count("-----BEGIN ") != 1 or
                    not pem.startswith("-----BEGIN CERTIFICATE-----") or
                    not pem.endswith("-----END CERTIFICATE-----")):
                parser.error("Expected exactly one public PEM certificate")
            der = ssl.PEM_cert_to_DER_cert(pem)
            run_client(binary, args.hub, work, run_id, args.lan_port, "health",
                       lan_ip=args.lan_ip, pin=hashlib.sha256(der).hexdigest())
        if not args.health_only:
            verify(binary, args.hub.resolve(), work, run_id)
