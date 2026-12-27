import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

part 'item.dart';
part 'media.dart';
part 'outfit.dart';
part 'preferences.dart';
part 'revisions.dart';

/// One durable local inventory for one household. The visible item may change
/// while older immutable operation snapshots are still awaiting receipts.
class ItemStore {
  ItemStore._(this._db, this._media);

  final Database _db;
  final _Media _media;

  static Future<ItemStore> open(Directory root) async {
    final directory = root.absolute;
    final media = Directory(p.join(directory.path, 'media'));
    await media.create(recursive: true);
    final db = sqlite3.open(p.join(directory.path, 'inventory.sqlite'));
    try {
      final store = ItemStore._(db, _Media(media));
      db.execute('PRAGMA busy_timeout = 5000');
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = FULL');
      store._transaction(() {
        if (db.userVersion > 2) throw StateError('本地数据库版本较新，请升级应用');
        if (db.userVersion == 0) {
          db.execute('''
          CREATE TABLE items (
            id TEXT PRIMARY KEY NOT NULL,
            op_id TEXT NOT NULL UNIQUE,
            created_us INTEGER NOT NULL,
            payload TEXT NOT NULL
          );
          CREATE INDEX recent_items ON items(created_us);
          CREATE TABLE outbox (
            op_id TEXT PRIMARY KEY NOT NULL REFERENCES items(op_id)
          );
          CREATE TABLE sync_state (
            singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
            family_id TEXT NOT NULL,
            epoch TEXT NOT NULL,
            last_seq INTEGER NOT NULL DEFAULT 0 CHECK (last_seq >= 0)
          );
          ''');
          db.userVersion = 1;
        }
        // Additive, device-only tables. Older v1 clients ignore these tables.
        db.execute(_outfitSchema);
        db.execute(_preferencesSchema);
        _installRevisions(db);
      });
      return store;
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  Future<void> close() async => _db.dispose();

  Map<String, dynamic> get preferences => _readPreferences(_db);

  void savePreferences(Map<String, dynamic> values) =>
      _transaction(() => _writePreferences(_db, values));

  void _transaction(void Function() write) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      write();
      _db.execute('COMMIT');
    } catch (_) {
      if (!_db.autocommit) _db.execute('ROLLBACK');
      rethrow;
    }
  }

  String mediaPath(String hash) => _media.path(hash);

  Future<void> saveMedia(String hash, List<int> bytes) =>
      _media.save(hash, bytes);

  Row? get _state {
    final rows = _db.select('SELECT * FROM sync_state WHERE singleton = 1');
    return rows.isEmpty ? null : rows.single;
  }

  String? get familyId => _state?['family_id'] as String?;
  String? get epoch => _state?['epoch'] as String?;
  int get cursor => _state?['last_seq'] as int? ?? 0;

  /// Never mix an existing replica or its pending uploads with a different
  /// household or with a restored copy of the hub's database.
  void bind(String familyId, String epoch) {
    if (familyId.trim().isEmpty || epoch.trim().isEmpty) {
      throw const FormatException('家庭或主机代次信息为空');
    }
    _transaction(() {
      final state = _state;
      if (state == null) {
        _db.execute(
          'INSERT INTO sync_state(singleton, family_id, epoch) VALUES (1, ?, ?)',
          [familyId, epoch],
        );
      } else if (familyId != state['family_id']) {
        throw StateError('连接的家庭与本机记录不符，已暂停同步');
      } else if (epoch != state['epoch']) {
        throw StateError('家庭主机数据已恢复或重置，请核对后再同步');
      }
    });
  }

  Item _decode(Row row, {bool pending = false}) => Item._read(
    jsonDecode(row['payload'] as String) as Map<String, dynamic>,
    mediaPath,
    pending: pending,
    revision: row['revision'] as int,
  );

  List<Item> list() => _db
      .select('$_currentItems ORDER BY i.created_us DESC, i.rowid DESC')
      .map(
        (row) => _decode(
          row,
          pending:
              row['first_pending'] != null && row['conflict_revision'] == null,
        ),
      )
      .toList();

  bool get hasConflicts =>
      _db.select('SELECT 1 FROM item_conflicts LIMIT 1').isNotEmpty;

  Map<String, Item> conflicts() => {
    for (final row in _db.select(_remoteItems))
      row['item_id'] as String: _decode(row),
  };

  List<Outfit> listOutfits() => _readOutfits(_db);

  Outfit saveOutfit({
    String? id,
    required String name,
    required List<String> itemIds,
  }) {
    final outfit = Outfit(
      id: id ?? const Uuid().v4(),
      name: name.trim(),
      itemIds: List.unmodifiable(itemIds),
    );
    _transaction(() => _writeOutfit(_db, outfit, create: id == null));
    return outfit;
  }

  void deleteOutfit(String id) {
    // The single statement also removes its links via ON DELETE CASCADE.
    _db.execute('DELETE FROM local_outfits WHERE id = ?', [id]);
  }

  List<({String opId, Item item, int baseRev})> pending() => _db
      .select('''
    SELECT o.op_id, op.payload, op.revision
    FROM outbox o JOIN item_operations op USING(op_id)
    LEFT JOIN item_conflicts c ON c.item_id = op.item_id
    WHERE c.item_id IS NULL
    ORDER BY o.rowid
  ''')
      .map(
        (row) => (
          opId: row['op_id'] as String,
          item: _decode(row, pending: true),
          baseRev: (row['revision'] as int) - 1,
        ),
      )
      .toList();

  Future<Item> add({
    required String name,
    required String category,
    required String subcategory,
    required String location,
    required List<String> tags,
    required String purchasedOn,
    String? photoPath,
  }) async {
    final item = await _draft(
      name: name,
      category: category,
      subcategory: subcategory,
      location: location,
      tags: tags,
      purchasedOn: purchasedOn,
      photoPath: photoPath,
    );
    _transaction(() => _enqueue(item));
    return item;
  }

  Future<Item> edit({
    required String id,
    required String expectedKey,
    required String name,
    required String category,
    required String subcategory,
    required String location,
    required List<String> tags,
    required String purchasedOn,
    String? photoPath,
    bool removePhoto = false,
  }) async {
    final item = await _draft(
      previous: _editable(id, expectedKey),
      name: name,
      category: category,
      subcategory: subcategory,
      location: location,
      tags: tags,
      purchasedOn: purchasedOn,
      photoPath: photoPath,
      removePhoto: removePhoto,
    );
    _transaction(() {
      // Importing a camera file may overlap a pull or another edit.
      final previous = _editable(id, expectedKey);
      if (previous.category == '衣橱' &&
          item.category != '衣橱' &&
          _db.select(
            'SELECT 1 FROM local_outfit_items WHERE item_id = ? LIMIT 1',
            [id],
          ).isNotEmpty) {
        throw const FormatException('这件衣物正在搭配中使用，请先从搭配中移除再更改分类。');
      }
      _enqueue(item);
    });
    return item;
  }

  Item _editable(String id, String expectedKey) {
    final rows = _db.select('$_currentItems WHERE i.id = ?', [id]);
    if (rows.isEmpty) throw const FormatException('找不到要修改的物品。');
    if (rows.single['conflict_revision'] != null) {
      throw const FormatException('这件物品有两份修改，请先核对并选择要保留的版本。');
    }
    final item = _decode(rows.single);
    if (item.editKey != expectedKey) {
      throw const FormatException('这件物品已有新修改，请重新打开后再编辑。');
    }
    return item;
  }

  Future<Item> _draft({
    Item? previous,
    required String name,
    required String category,
    required String subcategory,
    required String location,
    required List<String> tags,
    required String purchasedOn,
    String? photoPath,
    bool removePhoto = false,
  }) async {
    if (removePhoto && photoPath != null) {
      throw const FormatException('不能同时更换和移除照片。');
    }
    final draft = Item(
      id: previous?.id ?? const Uuid().v4(),
      name: name.trim(),
      category: category.trim(),
      subcategory: subcategory.trim(),
      location: location.trim(),
      tags: List.unmodifiable(tags.map((tag) => tag.trim())),
      purchasedOn: purchasedOn.trim(),
      createdAt:
          previous?.createdAt ?? DateTime.now().toUtc().toIso8601String(),
      revision: (previous?.revision ?? 0) + 1,
      photoHash: removePhoto ? '' : previous?.photoHash ?? '',
      photoPath: removePhoto ? null : previous?.photoPath,
      pending: true,
    ).._validate();
    if (photoPath == null) return draft;
    return Item._read(
      {...draft.toJson(), 'photo_hash': await _media.importFile(photoPath)},
      mediaPath,
      pending: true,
      revision: draft.revision,
    );
  }

  void _enqueue(Item item) {
    final opId = const Uuid().v4();
    if (item.revision == 1) {
      _insert(opId, item);
    } else {
      _recordRevision(opId, item, conflict: false);
    }
    _db.execute('INSERT INTO outbox(op_id) VALUES (?)', [opId]);
  }

  void _insert(String opId, Item item) {
    _db.execute(
      'INSERT INTO items(id, op_id, created_us, payload) VALUES (?, ?, ?, ?)',
      [
        item.id,
        opId,
        DateTime.parse(item.createdAt).microsecondsSinceEpoch,
        jsonEncode(item.toJson()),
      ],
    );
  }

  void _recordRevision(String opId, Item item, {required bool conflict}) {
    // Stop older, creation-only clients from interpreting edits as adds.
    if (_db.userVersion == 1) _db.userVersion = 2;
    _db.execute(
      '''
      INSERT INTO item_operations(op_id, item_id, revision, payload)
      VALUES (?, ?, ?, ?)
    ''',
      [opId, item.id, item.revision, jsonEncode(item)],
    );
    if (conflict) {
      _db.execute(
        '''
        INSERT INTO item_conflicts(item_id, op_id) VALUES (?, ?)
        ON CONFLICT(item_id) DO UPDATE SET op_id = excluded.op_id
      ''',
        [item.id, opId],
      );
    } else {
      _showOperation(item.id, opId);
    }
  }

  void _showOperation(String id, String opId) {
    // Preserve row order, created_us and local outfit links, even if a
    // different device moved the item out of the wardrobe.
    _db.execute(
      '''
      UPDATE items SET (op_id, payload) = (
        SELECT op_id, payload FROM item_operations
        WHERE op_id = ? AND item_id = items.id
      ) WHERE id = ?
    ''',
      [opId, id],
    );
  }

  void resolveConflict({
    required String id,
    required String remoteKey,
    required bool keepLocal,
  }) {
    _transaction(() {
      final rows = _db.select('$_remoteItems WHERE c.item_id = ?', [id]);
      if (rows.isEmpty) throw const FormatException('这件物品已核对，请刷新后查看。');
      final remote = _decode(rows.single);
      if (remote.editKey != remoteKey) {
        throw const FormatException('主机上的物品已有新修改，请重新核对。');
      }
      _db.execute(
        '''
        DELETE FROM outbox WHERE op_id IN (
          SELECT op_id FROM item_operations WHERE item_id = ?
        )
      ''',
        [id],
      );
      _db.execute('DELETE FROM item_conflicts WHERE item_id = ?', [id]);
      if (keepLocal) {
        final local = _db.select('SELECT payload FROM items WHERE id = ?', [
          id,
        ]).single;
        _enqueue(
          Item._read(
            jsonDecode(local['payload'] as String) as Map<String, dynamic>,
            mediaPath,
            pending: true,
            revision: remote.revision + 1,
          ),
        );
      } else {
        _showOperation(id, rows.single['op_id'] as String);
      }
    });
  }

  /// A push receipt only confirms one operation. It says nothing about
  /// earlier operations from other devices, so this never moves the cursor.
  void acknowledge(String opId) {
    _db.execute('DELETE FROM outbox WHERE op_id = ?', [opId]);
  }

  /// Called after the sync layer verifies household/epoch and downloads all
  /// required media. Any error rolls back the entire page and its cursor.
  void applyPage(List<Map<String, dynamic>> changes, int nextSeq) {
    _transaction(() {
      if (_state == null) throw StateError('请先连接家庭主机');
      var last = cursor;
      for (final change in changes) {
        final seq = change['seq'];
        final opId = change['op_id'];
        final revision = change['revision'];
        final data = change['item'];
        if (seq is! int ||
            seq <= last ||
            opId is! String ||
            revision is! int ||
            revision < 1 ||
            data is! Map<String, dynamic>) {
          throw const FormatException('主机变更顺序、版本或格式不正确');
        }
        _checkUuid(opId);
        final item = Item._read(
          data,
          mediaPath,
          pending: false,
          revision: revision,
        ).._validate();
        if (item.photoPath != null && !File(item.photoPath!).existsSync()) {
          throw StateError('物品照片尚未下载完整，请重新同步');
        }
        _applyOperation(opId, item);
        last = seq;
      }
      if (last != nextSeq) throw const FormatException('主机返回的同步位置不正确');
      if (changes.isNotEmpty) {
        _db.execute('UPDATE sync_state SET last_seq = ?', [last]);
      }
    });
  }

  void _applyOperation(String opId, Item item) {
    final known = _db.select(
      'SELECT item_id, revision, payload FROM item_operations WHERE op_id = ?',
      [opId],
    );
    if (known.isNotEmpty) {
      final op = known.single;
      // Compare the canonical request body even for migrated v1 rows with
      // different JSON spacing or key order.
      if (op['item_id'] != item.id ||
          op['revision'] != item.revision ||
          jsonEncode(_decode(op)) != jsonEncode(item)) {
        throw StateError('同一操作对应不同物品或版本，已保留本机记录，请核对');
      }
      // Also recovers a lost receipt. Never overwrite a more recent local
      // value with an earlier snapshot in the feed.
      acknowledge(opId);
      return;
    }
    final rows = _db.select('$_currentItems WHERE i.id = ?', [item.id]);
    if (rows.isEmpty) {
      if (item.revision != 1) throw const FormatException('缺少物品的初始版本');
      _insert(opId, item);
      return;
    }

    final row = rows.single;
    final current = _decode(row);
    if (item.createdAt != current.createdAt || item.revision == 1) {
      throw StateError('同一标识对应不同物品，已保留本机记录，请核对');
    }
    final remote = row['conflict_revision'] as int?;
    final firstPending = row['first_pending'] as int?;
    // The first unconfirmed edit was based on the preceding hub version.
    // During a conflict only the remote branch continues to advance.
    final base =
        remote ?? (firstPending == null ? current.revision : firstPending - 1);
    if (item.revision != base + 1) throw const FormatException('主机物品版本不连续');
    _recordRevision(
      opId,
      item,
      conflict: remote != null || firstPending != null,
    );
  }
}
