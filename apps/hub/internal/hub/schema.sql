-- v1 only supports creation. Preserve the full wire snapshot, including tags,
-- so the change feed never has to reconstruct an old version from live rows.
CREATE TABLE server_state (
    singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
    family_id TEXT NOT NULL,
    epoch TEXT NOT NULL
) STRICT;
CREATE TABLE invites (
    token_hash BLOB PRIMARY KEY,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE TABLE devices (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    token_hash BLOB NOT NULL UNIQUE,
    paired_at INTEGER NOT NULL DEFAULT (unixepoch()),
    revoked_at INTEGER
) STRICT;
CREATE TABLE media (
    hash TEXT PRIMARY KEY,
    content_type TEXT NOT NULL,
    size_bytes INTEGER NOT NULL CHECK(size_bytes > 0)
) STRICT;
CREATE TABLE items (
    id TEXT PRIMARY KEY COLLATE NOCASE,
    revision INTEGER NOT NULL CHECK(revision > 0),
    photo_hash TEXT REFERENCES media(hash),
    item_json TEXT NOT NULL CHECK(json_valid(item_json))
) STRICT;
CREATE TABLE changelog (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    op_id TEXT NOT NULL COLLATE NOCASE UNIQUE,
    item_id TEXT NOT NULL REFERENCES items(id),
    revision INTEGER NOT NULL CHECK(revision > 0),
    item_json TEXT NOT NULL CHECK(json_valid(item_json)),
    UNIQUE(item_id, revision)
) STRICT;
CREATE TABLE op_receipts (
    op_id TEXT PRIMARY KEY COLLATE NOCASE,
    device_id TEXT NOT NULL REFERENCES devices(id),
    request_hash BLOB NOT NULL,
    seq INTEGER NOT NULL UNIQUE REFERENCES changelog(seq),
    revision INTEGER NOT NULL CHECK(revision > 0),
    committed_at INTEGER NOT NULL DEFAULT (unixepoch())
) STRICT;
PRAGMA user_version = 1;
