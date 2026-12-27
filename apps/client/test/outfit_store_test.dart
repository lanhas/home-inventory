import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/data/store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

Future<Item> _add(ItemStore store, String name, {String category = '衣橱'}) =>
    store.add(
      name: name,
      category: category,
      subcategory: category == '衣橱' ? '上衣' : '乳品',
      location: '',
      tags: const [],
      purchasedOn: '',
    );

void main() {
  late Directory root;
  ItemStore? active;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('outfit-store-');
  });

  Future<void> close() async {
    await active?.close();
    active = null;
  }

  Future<ItemStore> open() async {
    await close();
    return active = await ItemStore.open(root);
  }

  void inspect(void Function(Database db) action) {
    final db = sqlite3.open(p.join(root.path, 'inventory.sqlite'));
    try {
      action(db);
    } finally {
      db.dispose();
    }
  }

  tearDown(() async {
    await close();
    await root.delete(recursive: true);
  });

  test('离线新建、编辑和重开保留单品顺序，最近修改的搭配排在前面', () async {
    final store = await open();
    final a = await _add(store, '衬衫');
    final b = await _add(store, '衬衫');
    final c = await _add(store, '针织衫');
    final selection = [b.id, a.id];
    final first = store.saveOutfit(name: '  通勤  ', itemIds: selection);
    selection.clear();
    expect(first.name, '通勤');
    expect(first.itemIds, [b.id, a.id]);
    expect(() => first.itemIds.clear(), throwsUnsupportedError);
    final second = store.saveOutfit(name: '周末', itemIds: [a.id, c.id]);
    expect(store.listOutfits().map((o) => o.id), [second.id, first.id]);

    final edited = store.saveOutfit(
      id: first.id,
      name: '冬季通勤',
      itemIds: [c.id, a.id, b.id],
    );
    expect(edited.id, first.id);
    final reopened = await open();
    final outfits = reopened.listOutfits();
    expect(outfits.map((o) => o.id), [first.id, second.id]);
    expect(outfits.first.name, '冬季通勤');
    expect(outfits.first.itemIds, [c.id, a.id, b.id]);
    expect(outfits.last.itemIds, [a.id, c.id]);
    expect(reopened.familyId, isNull);
    expect(reopened.pending().map((op) => op.item.id), [a.id, b.id, c.id]);
  });

  test('相同物品同步到两台设备，仅创建搭配的设备能看到这套搭配', () async {
    final first = await open();
    first.bind('home', 'v1');
    final a = await _add(first, '毛衣');
    final b = await _add(first, '开衫');
    final changes = [
      for (final (index, op) in first.pending().indexed)
        {
          'seq': index + 1,
          'op_id': op.opId,
          'revision': 1,
          'item': op.item.toJson(),
        },
    ];
    final saved = first.saveOutfit(name: '出游', itemIds: [b.id, a.id]);
    first.applyPage(changes, 2);
    expect(first.pending(), isEmpty);
    expect(first.listOutfits().single.id, saved.id);
    final other = await ItemStore.open(Directory(p.join(root.path, 'other')));
    try {
      other.bind('home', 'v1');
      other.applyPage(changes, 2);
      expect(
        other.list().map((item) => item.id),
        unorderedEquals([a.id, b.id]),
      );
      expect(other.listOutfits(), isEmpty);
      other.saveOutfit(name: '另一台设备的搭配', itemIds: [a.id, b.id]);
      expect(other.pending(), isEmpty);
      expect(other.cursor, 2);
      expect(first.listOutfits().single.name, '出游');
    } finally {
      await other.close();
    }
  });

  test('拒绝空名、重复单品、数量不足、非衣橱和不存在的物品', () async {
    final store = await open();
    final a = await _add(store, '格子衬衫');
    final b = await _add(store, '白衬衫');
    final milk = await _add(store, '牛奶', category: '食品饮料');
    for (final name in [' ', '周\u0000末', '长' * 121]) {
      expect(
        () => store.saveOutfit(name: name, itemIds: [a.id, b.id]),
        throwsFormatException,
      );
    }
    for (final ids in <List<String>>[
      [],
      [a.id],
      [a.id, b.id, a.id],
      [a.id, milk.id],
      [a.id, const Uuid().v4()],
    ]) {
      expect(
        () => store.saveOutfit(name: '周末', itemIds: ids),
        throwsFormatException,
      );
    }
    expect(store.listOutfits(), isEmpty);
    expect(store.pending(), hasLength(3));
  });

  test('删除一套只清掉该套引用，保留衣物、其他搭配与待传操作', () async {
    final store = await open();
    final a = await _add(store, '条纹衫');
    final b = await _add(store, '开衫');
    final queued = store.pending().map((op) => op.opId).toList();
    final first = store.saveOutfit(name: '周末', itemIds: [a.id, b.id]);
    final second = store.saveOutfit(name: '通勤', itemIds: [b.id, a.id]);
    store.deleteOutfit(first.id);
    expect(
      () => store.saveOutfit(id: first.id, name: '已删除', itemIds: [a.id, b.id]),
      throwsFormatException,
    );
    final reopened = await open();
    expect(reopened.listOutfits().single.id, second.id);
    expect(
      reopened.list().map((item) => item.id),
      unorderedEquals([a.id, b.id]),
    );
    expect(reopened.pending().map((op) => op.opId), queued);
    inspect((db) {
      expect(db.select('SELECT * FROM local_outfit_items'), hasLength(2));
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    });
  });

  test('写到第二件时失败，整套新增或编辑以及最近顺序一起回滚', () async {
    final store = await open();
    final a = await _add(store, '毛衣');
    final b = await _add(store, '衬衫');
    final c = await _add(store, '背心');
    final first = store.saveOutfit(name: '原搭配', itemIds: [a.id, b.id]);
    final second = store.saveOutfit(name: '另一套', itemIds: [b.id, c.id]);
    inspect((db) {
      db.execute('''
        CREATE TRIGGER fail_link BEFORE INSERT ON local_outfit_items
        WHEN NEW.position = 1 BEGIN
          SELECT RAISE(ABORT, 'simulated link failure');
        END;
      ''');
    });
    for (final id in [null, first.id]) {
      expect(
        () => store.saveOutfit(id: id, name: '改名', itemIds: [c.id, a.id]),
        throwsA(isA<SqliteException>()),
      );
    }
    final reopened = await open();
    final outfits = reopened.listOutfits();
    expect(outfits.map((o) => o.id), [second.id, first.id]);
    expect(outfits.last.name, '原搭配');
    expect(outfits.last.itemIds, [a.id, b.id]);
    inspect((db) {
      expect(db.select('SELECT * FROM local_outfits'), hasLength(2));
      expect(db.select('SELECT * FROM local_outfit_items'), hasLength(4));
    });
  });

  test('原版 v1 库增补本地搭配表，旧版仍可操作队列，重新升级后搭配仍在', () async {
    // Reproduce the original on-disk schema without opening any real profile.
    final pendingOp = const Uuid().v4();
    final ids = [const Uuid().v4(), const Uuid().v4()];
    inspect((db) {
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
        INSERT INTO sync_state VALUES (1, 'home', 'v1', 7);
        PRAGMA user_version = 1;
      ''');
      for (final (index, id) in ids.indexed) {
        final item = Item(
          id: id,
          name: '原有衣物 $index',
          category: '衣橱',
          subcategory: '上衣',
          createdAt: '2026-01-01T00:00:00.000Z',
        );
        db.execute('INSERT INTO items VALUES (?, ?, ?, ?)', [
          id,
          index == 0 ? pendingOp : const Uuid().v4(),
          DateTime.parse(item.createdAt).microsecondsSinceEpoch,
          jsonEncode(item),
        ]);
      }
      db.execute('INSERT INTO outbox VALUES (?)', [pendingOp]);
    });
    final store = await open();
    expect(store.listOutfits(), isEmpty);
    expect(store.pending().single.opId, pendingOp);
    final outfit = store.saveOutfit(name: '春游', itemIds: ids);
    expect(store.pending().single.opId, pendingOp);
    expect(store.cursor, 7);
    await close();
    inspect((db) {
      expect(db.userVersion, 1);
      db.execute('DELETE FROM outbox WHERE op_id = ?', [pendingOp]);
      db.execute('UPDATE sync_state SET last_seq = 8');
    });
    final reopened = await open();
    expect(reopened.familyId, 'home');
    expect(reopened.epoch, 'v1');
    expect(reopened.cursor, 8);
    expect(reopened.pending(), isEmpty);
    expect(reopened.list(), hasLength(2));
    expect(reopened.listOutfits().single.id, outfit.id);
    expect(reopened.listOutfits().single.itemIds, ids);
  });
}
