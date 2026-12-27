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
import shutil
import signal
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import time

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
    env = dict(os.environ, HOME_SMOKE_MODE=mode, HOME_SMOKE_DIR=str(work),
               HOME_SMOKE_PORT=str(port), HOME_SMOKE_ID=run_id)
    if mode == "health":
        env["HOME_SMOKE_LAN_IP"] = str(lan_ip)
        env["HOME_SMOKE_PIN"] = pin
    with subprocess.Popen([binary], cwd=work, env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
        try:
            if invite is not None:
                proc.stdin.write(invite)
            proc.stdin.close()
            if mode == "retry":
                deadline = time.monotonic() + 35
                while not (work / "ready").exists():
                    if proc.poll() is not None:
                        break
                    if time.monotonic() >= deadline:
                        raise RuntimeError("Offline queue restore timed out")
                    time.sleep(0.1)
                if (work / "ready").exists():
                    # Only the hub restarts. The client schedules its own retry.
                    with serve(hub, work, port):
                        proc.wait(timeout=40)
            proc.wait(timeout=45)
            report = work / f"{mode}.result"
            outcome = report.read_text() if report.is_file() else "no result"
            if proc.returncode != 0 or outcome != "PASS":
                raise RuntimeError(f"Mac Release {mode}: exit {proc.returncode}, {outcome}")
        finally:
            if proc.poll() is None:
                proc.kill()
    print(f"PASS Mac Release {mode}", flush=True)


def verify(binary, hub, work, run_id):
    host = work / "host"
    source = work / "picker.png"
    shutil.copyfile(SAMPLE, source)
    subprocess.run([hub, "init-db", "-data", host], check=True, stdout=subprocess.DEVNULL)
    db_path = work / "client/inventory.sqlite"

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
        source.unlink()
        with closing(sqlite3.connect(db_path.as_uri() + "?mode=ro", uri=True)) as db:
            [(op_id,)] = db.execute("SELECT op_id FROM outbox")
        client("retry")

        # Replay exactly the same operation after a lost acknowledgement.
        # Only modify the disposable client, never the host.
        with closing(sqlite3.connect(db_path.as_uri() + "?mode=rw", uri=True)) as db:
            with db:
                if db.execute("SELECT COUNT(*) FROM outbox").fetchone() != (0,):
                    raise RuntimeError("Retry did not acknowledge the upload")
                db.execute("INSERT INTO outbox(op_id) VALUES (?)", (op_id,))
                db.execute("UPDATE sync_state SET last_seq=0")
        with serve(hub, work, port):
            client("replay")
    finally:
        if port:
            client("clean")

    uri = (host / "inventory.sqlite").as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db:
        for table in ["devices", "items", "media", "op_receipts", "changelog"]:
            if db.execute(f"SELECT COUNT(*) FROM {table}").fetchone() != (1,):
                raise RuntimeError(f"Unexpected {table} count")
        if db.execute("SELECT op_id FROM op_receipts").fetchone() != (op_id,):
            raise RuntimeError("Unexpected receipt ID")
        (item_json, photo) = db.execute("SELECT item_json, photo_hash FROM items").fetchone()
        item = json.loads(item_json)
        if (item["location"] != "主卧 / 衣柜 / 上层" or item["name"] != "格纹围巾" or
                item["tags"] != ["冬季"] or item["purchased_on"] != "2026-11-05"):
            raise RuntimeError("Item metadata changed")
        expected = SAMPLE.read_bytes()
        if (hashlib.sha256(expected).hexdigest() != photo or item["photo_hash"] != photo or
                (host / "media" / photo).read_bytes() != expected):
            raise RuntimeError("Photo differs from original")
    print("PASS restored Keychain pairing, automatic retry, replay deduplication, "
          "one receipt and byte-identical photo")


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
