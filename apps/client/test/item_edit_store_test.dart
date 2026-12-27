import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/data/store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

typedef _Op = ({String opId, Item item, int baseRev});
typedef _Json = Map<String, dynamic>;

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
final _other = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

_Json _change(
  int seq,
  Item item,
  int revision, {
  _Json fields = const {},
  String? opId,
}) => {
  'seq': seq,
  'op_id': opId ?? const Uuid().v4(),
  'revision': revision,
  'item': {...item.toJson(), ...fields},
};

_Json _echo(int seq, _Op op) =>
    _change(seq, op.item, op.baseRev + 1, opId: op.opId);

Item _remote() => Item(
  id: const Uuid().v4(),
  name: '米白围巾',
  category: '衣橱',
  subcategory: '围巾',
  location: '衣柜',
  createdAt: '2026-01-01T10:00:00.000Z',
);

void main() {
  late Directory root;
  late ItemStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('inventory-edit-');
    store = await ItemStore.open(root);
  });

  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  Future<void> restart() async {
    await store.close();
    store = await ItemStore.open(root);
  }

  void inspect(void Function(Database db) check) {
    final db = sqlite3.open(p.join(root.path, 'inventory.sqlite'));
    try {
      db.execute('PRAGMA foreign_keys = ON');
      check(db);
    } finally {
      db.dispose();
    }
  }

  Item find(String id) => store.list().singleWhere((item) => item.id == id);

  Future<Item> add({String? photo}) => store.add(
    name: '米白围巾',
    category: '衣橱',
    subcategory: '围巾',
    location: '衣柜',
    tags: const ['冬季'],
    purchasedOn: '',
    photoPath: photo,
  );

  Future<Item> edit(
    Item old, {
    String? name,
    String? location,
    String? category,
    String? photo,
    bool removePhoto = false,
  }) => store.edit(
    id: old.id,
    expectedKey: old.editKey,
    name: name ?? old.name,
    category: category ?? old.category,
    subcategory: old.subcategory,
    location: location ?? old.location,
    tags: old.tags,
    purchasedOn: old.purchasedOn,
    photoPath: photo,
    removePhoto: removePhoto,
  );

  void resolve(Item remote, {bool keepLocal = false}) => store.resolveConflict(
    id: remote.id,
    remoteKey: remote.editKey,
    keepLocal: keepLocal,
  );

  test('离线连改保留每笔请求和旧照片，重启只展示最终版，同名物品分别保留', () async {
    final source = await File(p.join(root.path, '相机')).writeAsBytes(_png);
    final one = await add(photo: source.path);
    final queued = store.pending().single;
    final another = await add();
    final two = await store.edit(
      id: one.id,
      expectedKey: one.editKey,
      name: ' 羊绒围巾 ',
      category: ' 衣橱 ',
      subcategory: ' 配饰 ',
      location: ' 行李箱 ',
      tags: const [' 羊绒 ', '米白'],
      purchasedOn: ' 2024-02-29 ',
    );
    expect(two.toJson(), {
      ...one.toJson(),
      'name': '羊绒围巾',
      'subcategory': '配饰',
      'location': '行李箱',
      'tags': ['羊绒', '米白'],
      'purchased_on': '2024-02-29',
    });
    expect(two.photoPath, one.photoPath);
    await source.writeAsBytes(_other);
    final three = await edit(two, photo: source.path);
    await source.delete();
    final four = await edit(three, removePhoto: true);
    expect(four.photoHash, isEmpty);
    expect(four.photoPath, isNull);
    expect(four.createdAt, one.createdAt);
    expect(four.id, one.id);
    expect(four.revision, 4);
    final ids = store.pending().map((op) => op.opId).toList();
    expect(ids.first, queued.opId);
    expect(ids.toSet(), hasLength(5));
    await restart();

    final ops = store.pending();
    expect(ops.map((op) => op.opId), ids);
    expect(ops.map((op) => op.baseRev), [0, 0, 1, 2, 3]);
    expect(ops.map((op) => op.item.revision), [1, 1, 2, 3, 4]);
    expect(
      ops.map((op) => jsonEncode(op.item)),
      [one, another, two, three, four].map(jsonEncode),
    );
    expect(ops.first.item.toJson(), queued.item.toJson());
    expect(await File(ops.first.item.photoPath!).readAsBytes(), _png);
    expect(await File(ops[3].item.photoPath!).readAsBytes(), _other);
    expect(store.list().map((i) => i.editKey), [another.editKey, four.editKey]);
    expect(find(four.id).pending, isTrue);
    expect(store.familyId, isNull);
  });

  test('回执先到，拉取历史跨页时不回退，丢失的编辑回执可从日志恢复', () async {
    store.bind('home', 'epoch');
    final one = await add();
    final two = await edit(one, location: '箱子');
    final three = await edit(two, location: '上层');
    final ops = store.pending();
    for (final op in ops.take(2)) {
      store.acknowledge(op.opId);
      store.acknowledge(op.opId);
    }
    expect(store.cursor, 0);
    await restart();
    final four = await edit(three, location: '底层');
    final last = store.pending().last;
    store.applyPage([_echo(1, ops.first)], 1);
    expect(store.list().single.editKey, four.editKey);
    expect(store.pending().map((op) => op.baseRev), [2, 3]);
    store.applyPage([_echo(2, ops[1]), _echo(3, ops[2])], 3);
    expect(store.pending().single.opId, last.opId);
    expect(store.hasConflicts, isFalse);
    expect(store.list().single.editKey, four.editKey);
    store.applyPage([_echo(4, last)], 4);
    expect(store.pending(), isEmpty);
    expect(store.list().single.pending, isFalse);
    expect(store.cursor, 4);
    expect((await edit(four, location: '玄关')).revision, 5);
  });

  test('主机多次修订只更新原行，拉取整页历史再重放不复制、回退或改变同名物品', () async {
    store.bind('home', 'epoch');
    final a = _remote();
    final b = _remote();
    final history = [
      _change(1, a, 1),
      _change(2, b, 1),
      _change(3, a, 2, fields: {'location': '上层'}),
      _change(4, a, 3, fields: {'location': '下层'}),
    ];
    store.applyPage(history, 4);
    inspect((db) {
      expect(db.userVersion, 2);
      db.execute('UPDATE sync_state SET last_seq = 0');
    });
    await restart();
    store.applyPage(history.take(3).toList(), 3);
    expect(find(a.id).revision, 3);
    expect(find(a.id).location, '下层');
    store.applyPage([history.last], 4);
    expect(store.list(), hasLength(2));
    expect(find(b.id).editKey, b.editKey);
    expect(store.pending(), isEmpty);
    final next = await edit(find(a.id), location: '抽屉');
    expect(next.revision, 4);
    expect(store.pending().single.baseRev, 3);
  });

  test('竞争编辑保留双方最新值，重启暂停该物品，核对后仅提交一笔新的本机版本', () async {
    store.bind('home', 'epoch');
    final source = await File(p.join(root.path, '相机')).writeAsBytes(_png);
    final one = await add();
    final two = await edit(one, location: '衣架');
    final three = await edit(two, location: '床头柜', photo: source.path);
    final mine = store.pending();
    final independent = await add();
    final otherOp = store.pending().last;
    final remoteTwo = _change(2, one, 2, fields: {'location': '书房'});
    store.applyPage([_echo(1, mine.first), remoteTwo], 2);
    final firstChoice = store.conflicts()[one.id]!;
    expect(firstChoice.location, '书房');
    expect(firstChoice.revision, 2);
    expect(store.pending().single.opId, otherOp.opId);
    expect(store.hasConflicts, isTrue);
    await restart();
    expect(store.conflicts()[one.id]!.editKey, firstChoice.editKey);
    expect(find(one.id).editKey, three.editKey);
    expect(find(one.id).pending, isFalse);
    expect(find(independent.id).pending, isTrue);
    expect(store.pending().single.opId, otherOp.opId);
    await expectLater(edit(three), throwsFormatException);

    final thirdItem = _remote();
    store.applyPage([
      _change(3, one, 3, fields: {'location': '箱子'}),
      _change(4, thirdItem, 1),
      _change(5, one, 4, fields: {'location': '抽屉'}),
    ], 5);
    expect(store.cursor, 5);
    expect(find(thirdItem.id).editKey, thirdItem.editKey);
    expect(find(one.id).editKey, three.editKey);
    expect(() => resolve(firstChoice), throwsFormatException);
    final latest = store.conflicts()[one.id]!;
    expect(latest.revision, 4);
    expect(latest.location, '抽屉');
    resolve(latest, keepLocal: true);
    expect(() => resolve(latest), throwsFormatException);
    await restart();

    expect(store.conflicts(), isEmpty);
    expect(store.hasConflicts, isFalse);
    expect(store.pending(), hasLength(2));
    expect(store.pending().first.opId, otherOp.opId);
    final retry = store.pending().last;
    expect(retry.baseRev, 4);
    expect(retry.item.revision, 5);
    expect(retry.item.toJson(), three.toJson());
    expect(retry.item.photoPath, three.photoPath);
    expect(mine.map((op) => op.opId), isNot(contains(retry.opId)));
    expect(find(one.id).pending, isTrue);
    expect(find(one.id).editKey, retry.item.editKey);
    store.acknowledge(mine.last.opId);
    expect(store.pending().last.opId, retry.opId);
    store.applyPage([_echo(6, otherOp), _echo(7, retry)], 7);
    expect(store.pending(), isEmpty);
    expect(store.list(), hasLength(3));
    expect(find(one.id).location, '床头柜');
    expect(find(one.id).revision, 5);
  });

  test('选择主机版本时采用对应照片，拒绝同版本号但不同内容的旧编辑', () async {
    store.bind('home', 'epoch');
    final a = _remote();
    store.applyPage([_change(1, a, 1)], 1);
    final local = await edit(a, location: '卧室');
    final hash = sha256.convert(_other).toString();
    await store.saveMedia(hash, _other);
    final competing = _change(
      2,
      a,
      2,
      fields: {'location': '客厅', 'photo_hash': hash},
    );
    store.applyPage([competing], 2);
    final remote = store.conflicts()[a.id]!;
    expect(remote.revision, local.revision);
    expect(remote.editKey, isNot(local.editKey));
    expect(() => resolve(local), throwsFormatException);
    resolve(remote);
    await restart();
    final selected = store.list().single;
    expect(selected.editKey, remote.editKey);
    expect(selected.location, '客厅');
    expect(selected.pending, isFalse);
    expect(await File(selected.photoPath!).readAsBytes(), _other);
    expect(store.pending(), isEmpty);
    expect(store.hasConflicts, isFalse);
    await expectLater(edit(local), throwsFormatException);
    await edit(selected, name: '围巾');
    expect(store.pending().single.baseRev, 2);
  });

  test('照片导入期间拉到新版本，保存前重新验证编辑凭据并拒绝覆盖', () async {
    store.bind('home', 'epoch');
    final one = _remote();
    store.applyPage([_change(1, one, 1)], 1);
    final source = await File(p.join(root.path, '相机')).writeAsBytes(_png);
    final saving = edit(one, photo: source.path);
    // Even unchanged contents must invalidate the editor on a new revision.
    store.applyPage([_change(2, one, 2)], 2);
    await expectLater(saving, throwsFormatException);
    expect(store.list().single.toJson(), one.toJson());
    expect(store.list().single.editKey, isNot(one.editKey));
    expect(store.pending(), isEmpty);
    expect(store.hasConflicts, isFalse);
  });

  test('本机搭配限制改类，主机改类时保留引用，改回衣橱后仍能使用', () async {
    store.bind('home', 'epoch');
    final a = _remote();
    final b = _remote();
    store.applyPage([_change(1, a, 1), _change(2, b, 1)], 2);
    final saved = store.saveOutfit(name: '日常', itemIds: [a.id, b.id]);
    await expectLater(edit(a, category: '其他'), throwsFormatException);
    expect(store.pending(), isEmpty);
    store.applyPage([
      _change(3, a, 2, fields: {'category': '其他'}),
    ], 3);
    await restart();
    expect(find(a.id).category, '其他');
    expect(store.listOutfits().single.itemIds, saved.itemIds);
    final restored = await edit(find(a.id), category: '衣橱');
    store.saveOutfit(id: saved.id, name: '新搭配', itemIds: [b.id, a.id]);
    expect(store.listOutfits().single.itemIds, [b.id, a.id]);
    store.deleteOutfit(saved.id);
    final changed = await edit(restored, category: '其他');
    expect(changed.category, '其他');
    inspect((db) => expect(db.select('PRAGMA foreign_key_check'), isEmpty));
  });

  test('编辑和冲突解决入队失败要回滚物品、版本、冲突与原队列', () async {
    store.bind('home', 'epoch');
    final a = _remote();
    store.applyPage([_change(1, a, 1)], 1);
    void failInserts() => inspect(
      (db) => db.execute('''
      CREATE TRIGGER fail_insert BEFORE INSERT ON outbox BEGIN
        SELECT RAISE(ABORT, 'simulated queue failure');
      END;
    '''),
    );
    failInserts();
    await expectLater(edit(a, name: '围巾'), throwsA(isA<SqliteException>()));
    expect(store.list().single.editKey, a.editKey);
    expect(store.pending(), isEmpty);
    inspect((db) {
      expect(db.userVersion, 1);
      expect(db.select('SELECT * FROM item_operations'), hasLength(1));
      db.execute('DROP TRIGGER fail_insert');
    });
    final local = await edit(a, name: '本机');
    final localOp = store.pending().single;
    store.applyPage([
      _change(2, a, 2, fields: {'name': '主机'}),
    ], 2);
    final remote = store.conflicts()[a.id]!;
    failInserts();
    expect(
      () => resolve(remote, keepLocal: true),
      throwsA(isA<SqliteException>()),
    );
    await restart();
    expect(store.conflicts()[a.id]!.editKey, remote.editKey);
    expect(store.list().single.editKey, local.editKey);
    expect(store.pending(), isEmpty);
    inspect((db) {
      expect(
        db.select('SELECT op_id FROM outbox').single['op_id'],
        localOp.opId,
      );
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    });
    resolve(remote);
    expect(store.list().single.editKey, remote.editKey);
  });

  test('v1 未发和丢回执队列逐笔迁移，旧客户端仍能新增，首个修改才升级库版本', () async {
    final original = _remote();
    final another = _remote();
    final oldWrite = _remote();
    final createOp = const Uuid().v4();
    final anotherOp = const Uuid().v4();
    final oldOp = const Uuid().v4();
    await store.close();
    void oldAdd(Database db, String op, Item item) {
      db.execute('INSERT INTO items VALUES (?, ?, ?, ?)', [
        item.id,
        op,
        DateTime.parse(item.createdAt).microsecondsSinceEpoch,
        jsonEncode(item),
      ]);
      db.execute('INSERT INTO outbox(op_id) VALUES (?)', [op]);
    }

    inspect((db) {
      // Reproduce the v1 tables, lacking operation snapshots.
      db.execute('''
        DROP TRIGGER remember_creation;
        DROP TABLE item_conflicts;
        DROP TABLE outbox;
        DROP TABLE item_operations;
        CREATE TABLE outbox (
          op_id TEXT PRIMARY KEY NOT NULL REFERENCES items(op_id)
        );
        INSERT INTO sync_state VALUES (1, 'home', 'epoch', 7);
      ''');
      oldAdd(db, createOp, original);
      oldAdd(db, anotherOp, another);
      // A legacy JSON representation may have different key ordering. The
      // operation sent by that client still uses the wire field order.
      db.execute('UPDATE items SET payload = ? WHERE id = ?', [
        jsonEncode(
          Map.fromEntries(original.toJson().entries.toList().reversed),
        ),
        original.id,
      ]);
      // Deliberately make queue order differ from item order.
      db.execute('DELETE FROM outbox WHERE op_id = ?', [createOp]);
      db.execute('INSERT INTO outbox(op_id) VALUES (?)', [createOp]);
    });
    store = await ItemStore.open(root);
    expect(store.pending().map((op) => op.opId), [anotherOp, createOp]);
    await store.close();
    inspect((db) {
      expect(db.userVersion, 1);
      oldAdd(db, oldOp, oldWrite);
    });
    store = await ItemStore.open(root);
    final next = await edit(original, location: '架子');
    final editedOp = store.pending().last;
    await restart();
    expect(store.cursor, 7);
    expect(store.pending().map((op) => op.opId), [
      anotherOp,
      createOp,
      oldOp,
      editedOp.opId,
    ]);
    expect(store.pending().map((op) => op.baseRev), [0, 0, 0, 1]);
    expect(store.pending()[1].item.toJson(), original.toJson());
    store.applyPage([_change(8, original, 1, opId: createOp)], 8);
    expect(find(original.id).editKey, next.editKey);
    expect(store.pending().map((op) => op.opId), [
      anotherOp,
      oldOp,
      editedOp.opId,
    ]);
    // Existing smoke tools model a lost receipt by restoring just op_id.
    store.acknowledge(editedOp.opId);
    inspect((db) {
      expect(db.userVersion, 2);
      db.execute('INSERT INTO outbox(op_id) VALUES (?)', [editedOp.opId]);
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    });
    expect(store.pending().last.item.toJson(), next.toJson());
    expect(store.pending().last.baseRev, 1);
  });

  test('拒绝跳版本、复用操作标识、修改初始时间、缺失照片，整页冲突和游标回滚', () async {
    store.bind('home', 'epoch');
    final one = await add();
    final two = await edit(one, location: '抽屉');
    final ops = store.pending();
    final echo = _echo(1, ops.first);
    final remote = _change(2, one, 2, fields: {'location': '阁楼'});
    for (final invalid in [
      _change(3, one, 4),
      _change(3, _remote(), 2),
      {..._change(3, one, 3), 'revision': 3.0},
      _change(3, one, 0),
    ]) {
      expect(
        () => store.applyPage([echo, remote, invalid], 3),
        throwsFormatException,
      );
    }
    for (final invalid in [
      _change(3, one, 1, opId: ops.first.opId, fields: {'name': '伪造'}),
      _change(3, two, 3, opId: ops.last.opId),
      _change(3, _remote(), 2, opId: ops.last.opId),
      _change(3, one, 3, fields: {'created_at': '2025-01-02T03:00:00Z'}),
      _change(3, one, 3, fields: {'photo_hash': '0' * 64}),
    ]) {
      expect(
        () => store.applyPage([echo, remote, invalid], 3),
        throwsStateError,
      );
    }
    await restart();
    expect(store.cursor, 0);
    expect(store.pending().map((op) => op.opId), ops.map((op) => op.opId));
    expect(store.list().single.editKey, two.editKey);
    expect(store.hasConflicts, isFalse);
    store.applyPage([echo, remote], 2);
    expect(store.cursor, 2);
    expect(store.conflicts()[one.id]!.location, '阁楼');
  });

  test('拒绝无效编辑和互斥照片选项，不改变物品和队列', () async {
    final one = await add();
    final source = await File(p.join(root.path, '损坏的照片')).writeAsBytes([1]);
    await expectLater(edit(one, name: '  '), throwsFormatException);
    await expectLater(edit(one, photo: source.path), throwsFormatException);
    await expectLater(
      edit(one, photo: source.path, removePhoto: true),
      throwsFormatException,
    );
    await expectLater(edit(_remote()), throwsFormatException);
    expect(store.pending().single.item.editKey, one.editKey);
    expect(store.list().single.editKey, one.editKey);
  });
}
