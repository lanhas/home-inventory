"""Exercise check_sync.py against disposable databases built from the host schema."""

import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name("check_sync.py")
SCHEMA = SCRIPT.parents[1] / "apps/hub/internal/hub/schema.sql"


class CheckSyncTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="sync # 临时 ")
        self.addCleanup(work.cleanup)
        self.data = Path(work.name) / "HomeInventoryHub"
        self.data.mkdir()
        self.path = self.data / "inventory.sqlite"
        self.writer = sqlite3.connect(self.path)
        self.addCleanup(self.writer.close)
        self.writer.executescript(SCHEMA.read_text(encoding="utf-8"))
        self.writer.execute("INSERT INTO server_state VALUES (1, 'private-family', 'private-epoch')")
        self.writer.commit()

    def cli(self, *args, success=True):
        # On Windows os.environ normalizes keys to upper case. Never pass two
        # differently cased ProgramData values or inherit the real location.
        env = {k: v for k, v in os.environ.items() if k.upper() != "PROGRAMDATA"}
        env["ProgramData"] = str(self.data.parent)
        result = subprocess.run(
            [sys.executable, "-I", "-B", SCRIPT, *args], timeout=15,
            env=env, text=True, capture_output=True,
        )
        for secret in ("private-", self.data.parent.name, "Traceback"):
            self.assertNotIn(secret, result.stdout + result.stderr)
        if not success:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            self.assertIn("check-db", result.stderr)
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        return json.loads(result.stdout)

    def test_empty_and_missing(self):
        zero = dict(macos=0, windows=0, ios=0, other=0, total=0)
        self.assertEqual(self.cli(), dict(schema=1, paired=zero, receipts=zero,
                                         items=0, photos=0, changes=0, latest_seq=0))
        missing = self.data / "private-absent"
        self.cli("--data", missing, success=False)
        self.assertFalse(missing.exists())

    def test_live_wal(self):
        db = self.writer
        self.assertEqual(db.execute("PRAGMA journal_mode = WAL").fetchone()[0], "wal")
        db.execute("PRAGMA wal_autocheckpoint = 0")
        db.execute("PRAGMA foreign_keys = ON")
        db.executescript("""
            BEGIN;
            INSERT INTO devices(id, name, token_hash, revoked_at) VALUES
                ('m', 'macos', X'01', NULL), ('w', 'windows', X'02', NULL),
                ('i', 'ios', X'03', NULL), ('r', 'macos', X'04', 1),
                ('c', 'private-custom', X'05', NULL);
            INSERT INTO media VALUES ('private-hash','image/png',42), ('unused','image/png',19);
            INSERT INTO items VALUES
                ('a',1,'private-hash','{"name":"private-item"}'),
                ('b',1,'private-hash','{}'), ('c',1,NULL,'{}');
            INSERT INTO changelog VALUES
                (1,'oa','a',1,'{"name":"private-item"}'), (2,'ob','b',1,'{}'), (4,'oc','c',1,'{}');
            INSERT INTO op_receipts(op_id,device_id,request_hash,seq,revision) VALUES
                ('oa','m',X'01',1,1), ('ob','w',X'02',2,1), ('oc','r',X'03',4,1);
            COMMIT;
        """)
        # An in-flight write is invisible, committed rows are in the live WAL.
        db.execute("INSERT INTO devices(id,name,token_hash) VALUES ('n','ios',X'06')")
        wal = self.path.with_name("inventory.sqlite-wal")
        self.assertGreater(wal.stat().st_size, 0)
        before = self.path.read_bytes(), wal.read_bytes()
        self.assertEqual(self.cli("--data", self.data), dict(
            schema=1, paired=dict(macos=1, windows=1, ios=1, other=1, total=4),
            receipts=dict(macos=2, windows=1, ios=0, other=0, total=3),
            items=3, photos=1, changes=3, latest_seq=4,
        ))
        self.assertEqual(before, (self.path.read_bytes(), wal.read_bytes()))
        db.commit()
        self.assertEqual(self.cli()["paired"]["ios"], 2)

    def reject(self, statement):
        self.writer.execute(statement)
        self.writer.commit()
        self.cli("--data", self.data, success=False)

    def test_wrong_version(self):
        self.reject("PRAGMA user_version = 2")

    def test_missing_table(self):
        self.reject("DROP TABLE invites")

    def test_uninitialized(self):
        self.reject("DELETE FROM server_state")

    def test_broken_foreign_key(self):
        self.writer.execute("PRAGMA foreign_keys = OFF")
        self.reject("INSERT INTO items VALUES ('a', 1, 'private-missing', '{}')")


if __name__ == "__main__":
    unittest.main()
