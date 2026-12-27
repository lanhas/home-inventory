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

/// One durable local inventory for one household. The v1 protocol is
/// append-only, so the immutable item payload also serves as the retry body.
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
        if (db.userVersion > 1) throw StateError('本地数据库版本较新，请升级应用');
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
      });
      return store;
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  Future<void> close() async => _db.dispose();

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

  Item _decode(Row row, {required bool pending}) => Item._read(
    jsonDecode(row['payload'] as String) as Map<String, dynamic>,
    mediaPath,
    pending: pending,
  );

  List<Item> list() => _db
      .select('''
    SELECT i.payload, o.op_id IS NOT NULL AS pending
    FROM items i LEFT JOIN outbox o USING(op_id)
    ORDER BY i.created_us DESC, i.rowid DESC
  ''')
      .map((row) => _decode(row, pending: row['pending'] == 1))
      .toList();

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

  List<({String opId, Item item})> pending() => _db
      .select('''
    SELECT o.op_id, i.payload
    FROM outbox o JOIN items i USING(op_id)
    ORDER BY o.rowid
  ''')
      .map(
        (row) =>
            (opId: row['op_id'] as String, item: _decode(row, pending: true)),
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
    final draft = Item(
      id: const Uuid().v4(),
      name: name.trim(),
      category: category.trim(),
      subcategory: subcategory.trim(),
      location: location.trim(),
      tags: List.unmodifiable(tags.map((tag) => tag.trim())),
      purchasedOn: purchasedOn.trim(),
      createdAt: DateTime.now().toUtc().toIso8601String(),
      pending: true,
    ).._validate();
    final item = photoPath == null
        ? draft
        : Item._read(
            {
              ...draft.toJson(),
              'photo_hash': await _media.importFile(photoPath),
            },
            mediaPath,
            pending: true,
          );
    final opId = const Uuid().v4();
    _transaction(() {
      _insert(opId, item);
      _db.execute('INSERT INTO outbox(op_id) VALUES (?)', [opId]);
    });
    return item;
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
        final data = change['item'];
        if (seq is! int ||
            seq <= last ||
            opId is! String ||
            change['revision'] != 1 ||
            data is! Map<String, dynamic>) {
          throw const FormatException('主机变更顺序、版本或格式不正确');
        }
        _checkUuid(opId);
        final item = Item._read(data, mediaPath, pending: false).._validate();
        if (item.photoPath != null && !File(item.photoPath!).existsSync()) {
          throw StateError('物品照片尚未下载完整，请重新同步');
        }
        final existing = _db.select(
          'SELECT op_id, payload FROM items WHERE id = ? OR op_id = ?',
          [item.id, opId],
        );
        if (existing.isEmpty) {
          _insert(opId, item);
        } else if (existing.length == 1 &&
            existing.single['op_id'] == opId &&
            existing.single['payload'] == jsonEncode(item.toJson())) {
          // A matching log entry also confirms a push whose reply was lost.
          acknowledge(opId);
        } else {
          throw StateError('同一标识对应不同物品，已保留本机记录，请核对');
        }
        last = seq;
      }
      if (last != nextSeq) throw const FormatException('主机返回的同步位置不正确');
      if (changes.isNotEmpty) {
        _db.execute('UPDATE sync_state SET last_seq = ?', [last]);
      }
    });
  }
}
