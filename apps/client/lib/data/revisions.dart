part of 'store.dart';

// v1 kept the request body only in items and referenced it by op_id. Copy
// those exact bytes before an editor can replace any visible item. Both the
// table swap and the queue order are covered by the opening transaction.
void _installRevisions(Database db) {
  if (db.select('''
    SELECT 1 FROM sqlite_master WHERE type='table' AND name='item_operations'
  ''').isNotEmpty) {
    return;
  }
  if (db.userVersion != 1) throw StateError('本地物品版本记录缺失');
  db.execute('''
    CREATE TABLE item_operations (
      op_id TEXT PRIMARY KEY NOT NULL,
      item_id TEXT NOT NULL REFERENCES items(id),
      revision INTEGER NOT NULL CHECK(revision >= 1),
      payload TEXT NOT NULL
    );
    CREATE INDEX item_history ON item_operations(item_id, revision);
    INSERT INTO item_operations(op_id, item_id, revision, payload)
      SELECT op_id, id, 1, payload FROM items;

    CREATE TABLE new_outbox (
      op_id TEXT PRIMARY KEY NOT NULL REFERENCES item_operations(op_id)
    );
    INSERT INTO new_outbox(op_id) SELECT op_id FROM outbox ORDER BY rowid;
    DROP TABLE outbox;
    ALTER TABLE new_outbox RENAME TO outbox;

    CREATE TABLE item_conflicts (
      item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id),
      op_id TEXT NOT NULL UNIQUE REFERENCES item_operations(op_id)
    );

    -- A v1 client may still create items until the first revision 2 write.
    CREATE TRIGGER remember_creation AFTER INSERT ON items BEGIN
      INSERT INTO item_operations(op_id, item_id, revision, payload)
        VALUES (NEW.op_id, NEW.id, 1, NEW.payload);
    END;
  ''');
}

// The visible value is always the latest local edit or accepted remote value.
// Competing updates can share a revision, so use their op_ids to tell them apart.
const _currentItems = '''
  SELECT i.payload, current_op.revision, remote.revision AS conflict_revision,
    (SELECT min(op.revision) FROM item_operations op
      JOIN outbox o ON o.op_id = op.op_id
      WHERE op.item_id = i.id) AS first_pending
  FROM items i
  JOIN item_operations current_op ON current_op.op_id = i.op_id
  LEFT JOIN item_conflicts c ON c.item_id = i.id
  LEFT JOIN item_operations remote ON remote.op_id = c.op_id
''';

const _remoteItems = '''
  SELECT op.op_id, op.item_id, op.revision, op.payload
  FROM item_conflicts c JOIN item_operations op ON op.op_id = c.op_id
''';
