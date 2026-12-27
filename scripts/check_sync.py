"""Report aggregate v1 household sync counts without printing device or item data.

On Windows run from an administrator console. A pairing is a registration, not
an active connection. Receipts count committed writes, not client downloads.
"""

import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import sys


def by_platform(db, source):
    # Only fixed keys and integer counts leave the database. Some older or test
    # clients register a custom device name instead of Platform.operatingSystem.
    mac, win, ios, total = db.execute("""
        SELECT count(CASE WHEN d.name = 'macos' THEN 1 END),
               count(CASE WHEN d.name = 'windows' THEN 1 END),
               count(CASE WHEN d.name = 'ios' THEN 1 END),
               count(*)
        FROM devices d
    """ + source).fetchone()
    return dict(macos=mac, windows=win, ios=ios, other=total - mac - win - ios, total=total)


def snapshot(data):
    # Do not use immutable=1 or copy the main file. A live writer may have
    # committed changes in the WAL. Read all counts in a single transaction.
    uri = (data.absolute() / "inventory.sqlite").as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True, timeout=5)) as db:
        db.execute("PRAGMA query_only = ON")
        db.execute("BEGIN")
        valid = db.execute("""
            SELECT (SELECT user_version FROM pragma_user_version) = 1
               AND (SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name IN
                    ('server_state','invites','devices','media','items','changelog','op_receipts')) = 7
               AND (SELECT count(*) FROM server_state) = 1
               AND EXISTS (SELECT 1 FROM server_state
                           WHERE singleton = 1 AND family_id <> '' AND epoch <> '')
               AND NOT EXISTS (SELECT 1 FROM pragma_foreign_key_check)
        """).fetchone()[0]
        if not valid:
            raise ValueError("Expected an initialized v1 household database")
        paired = by_platform(db, "WHERE d.revoked_at IS NULL")
        receipts = by_platform(db, "JOIN op_receipts r ON r.device_id = d.id")
        items, photos = db.execute("SELECT count(*), count(DISTINCT photo_hash) FROM items").fetchone()
        changes, head = db.execute("SELECT count(*), coalesce(max(seq), 0) FROM changelog").fetchone()
        if type(head) is not int or head < 0:
            raise ValueError("Unexpected change sequence")
        return dict(schema=1, paired=paired, receipts=receipts, items=items,
                    photos=photos, changes=changes, latest_seq=head)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", type=Path, help="Hub directory containing inventory.sqlite")
    data = parser.parse_args().data
    if data is None:
        base = os.environ.get("ProgramData")
        if not base or not Path(base).is_absolute():
            parser.error("Provide --data or run on the Windows household host")
        data = Path(base) / "HomeInventoryHub"
    try:
        report = snapshot(data)
    except (OSError, sqlite3.Error, ValueError):
        # SQLite errors may contain a path or a fragment of the stored data.
        print("Cannot read a valid v1 hub. Check permissions and run check-db.", file=sys.stderr)
        return 1
    print(json.dumps(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
