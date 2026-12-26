import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/data/store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
final digest = sha256.convert(png).toString();

Map<String, dynamic> change(int seq, {String? opId, Item? item}) => {
  'seq': seq,
  'op_id': opId ?? const Uuid().v4(),
  'revision': 1,
  'item': (item ?? remoteItem()).toJson(),
};

Item remoteItem({String hash = ''}) => Item(
  id: const Uuid().v4(),
  name: '牛奶',
  category: '食品饮料',
  subcategory: '乳品',
  photoHash: hash,
  createdAt: '2024-02-29T03:00:00.000Z',
);

void main() {
  late Directory root;
  late ItemStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('inventory-store-');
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

  Future<Item> add({
    String? photo,
    String name = '格纹羊毛围巾',
    String date = '2024-02-29',
    List<String> tags = const ['羊毛', '冬季'],
  }) => store.add(
    name: name,
    category: '衣橱',
    subcategory: '围巾',
    location: '主卧 / 衣柜 / 上层',
    tags: tags,
    purchasedOn: date,
    photoPath: photo,
  );

  test('未配对时保存图文，删除相机临时文件并重启后仍可原样补传', () async {
    final source = File(p.join(root.path, '临时相机文件.jpg'));
    await source.writeAsBytes(png);
    final item = await add(photo: source.path);
    final op = store.pending().single;
    expect(item.pending, isTrue);
    expect(item.photoHash, digest);
    expect(item.photoPath, store.mediaPath(digest));
    expect(item.photoPath, isNot(source.path));
    expect(
      item.toJson().keys,
      unorderedEquals([
        'id',
        'name',
        'category',
        'subcategory',
        'location',
        'tags',
        'purchased_on',
        'photo_hash',
        'created_at',
      ]),
    );
    expect(DateTime.parse(item.createdAt).isUtc, isTrue);
    await source.delete();
    await restart();

    expect(store.familyId, isNull);
    expect(store.epoch, isNull);
    expect(store.cursor, 0);
    expect(store.list().single.pending, isTrue);
    expect(store.pending().single.opId, op.opId);
    expect(jsonEncode(store.pending().single.item), jsonEncode(item));
    expect(await File(store.list().single.photoPath!).readAsBytes(), png);
  });

  test('同名物品分别入库，相同照片共用文件，待传按录入顺序排列', () async {
    final source = await File(p.join(root.path, '照片')).writeAsBytes(png);
    final first = await add(photo: source.path);
    final second = await add(photo: source.path);
    expect(first.id, isNot(second.id));
    expect(first.photoPath, second.photoPath);
    expect(File(first.photoPath!).parent.listSync(), hasLength(1));
    expect(store.list().map((it) => it.id), [second.id, first.id]);
    expect(store.pending().map((op) => op.item.id), [first.id, second.id]);
  });

  test('入队写入失败时物品行也回滚', () async {
    final db = sqlite3.open(p.join(root.path, 'inventory.sqlite'));
    try {
      db.execute('''
        CREATE TRIGGER fail_queue BEFORE INSERT ON outbox BEGIN
          SELECT RAISE(ABORT, 'failed to append');
        END;
      ''');
    } finally {
      db.dispose();
    }
    await expectLater(add(), throwsA(isA<SqliteException>()));
    await restart();
    expect(store.list(), isEmpty);
    expect(store.pending(), isEmpty);
  });

  test('回执只清理对应队列，拉取仍包含其他设备的较早变更', () async {
    store.bind('home', 'v1');
    final mine = await add(date: '');
    final op = store.pending().single.opId;
    final pending = await add(name: '浅灰围巾');
    store.acknowledge(op);
    store.acknowledge(op);
    await restart();
    expect(store.cursor, 0);
    expect(store.pending().single.item.id, pending.id);
    expect(
      store.list().singleWhere((item) => item.id == mine.id).pending,
      isFalse,
    );
    store.applyPage([change(1), change(2, opId: op, item: mine)], 2);
    store.applyPage([], 2);
    await restart();
    expect(store.cursor, 2);
    expect(store.familyId, 'home');
    expect(store.epoch, 'v1');
    expect(store.list(), hasLength(3));
    expect(store.list().where((item) => item.name == '牛奶'), hasLength(1));
    expect(store.pending().single.item.id, pending.id);
  });

  test('换家庭或主机代次时拒绝混用本机副本，保留游标与队列', () async {
    store.bind('home', 'v1');
    store.applyPage([change(1)], 1);
    final item = await add();
    await restart();
    store.bind('home', 'v1');
    expect(() => store.bind('another', 'v1'), throwsStateError);
    expect(() => store.bind('home', 'v2'), throwsStateError);
    expect(store.familyId, 'home');
    expect(store.epoch, 'v1');
    expect(store.cursor, 1);
    expect(store.pending().single.item.id, item.id);
    expect(store.list(), hasLength(2));
  });

  test('坏页回滚所有变更，重拉后可由匹配的主机记录补确认', () async {
    store.bind('home', 'v1');
    final mine = await add();
    final op = store.pending().single.opId;
    final page = [change(1), change(2, opId: op, item: mine)];
    expect(() => store.applyPage(page, 9), throwsFormatException);
    expect(
      () => store.applyPage([...page, change(2)], 2),
      throwsFormatException,
    );
    expect(() => store.applyPage([change(1, opId: op)], 1), throwsStateError);
    await restart();
    expect(store.list().single.id, mine.id);
    expect(store.pending().single.opId, op);
    expect(store.cursor, 0);
    store.applyPage(page, 2);
    expect(store.list(), hasLength(2));
    expect(store.pending(), isEmpty);
    expect(store.cursor, 2);
  });

  test('媒体校验通过才能引用，失败重试不推进游标', () async {
    store.bind('home', 'v1');
    final page = [change(1, item: remoteItem(hash: digest))];
    expect(() => store.applyPage(page, 1), throwsStateError);
    expect(store.cursor, 0);
    expect(() => store.mediaPath('../image.png'), throwsFormatException);
    await expectLater(store.saveMedia('0' * 64, png), throwsFormatException);
    expect(File(store.mediaPath('0' * 64)).existsSync(), isFalse);
    await store.saveMedia(digest, png);
    store.applyPage(page, 1);
    await restart();
    expect(store.list().single.pending, isFalse);
    expect(await File(store.list().single.photoPath!).readAsBytes(), png);
    expect(store.cursor, 1);
    expect(store.pending(), isEmpty);
  });

  test('空名称、无效日历日期、非法标签和损坏照片不入队', () async {
    await expectLater(add(name: '   '), throwsFormatException);
    await expectLater(add(name: '🍓' * 121), throwsFormatException);
    await expectLater(add(date: '2025-02-29'), throwsFormatException);
    await expectLater(add(tags: ['冬天', '']), throwsFormatException);
    await expectLater(add(tags: List.filled(33, '冬天')), throwsFormatException);
    final file = File(p.join(root.path, '坏照片.png'));
    await file.writeAsBytes(png.sublist(0, png.length - 1));
    await expectLater(add(photo: file.path), throwsFormatException);
    expect(store.pending(), isEmpty);
    expect(store.list(), isEmpty);
  });

  test('按文件内容识别封面，拒绝截断文件或超过 20 MiB 的照片', () async {
    // Container header fixtures, including the hub's WebP and HEIC samples.
    final heic = latin1.encode(
      '\x00\x00\x00\x14ftypmif1\x00\x00\x00\x00heic'
      '\x00\x00\x00\x10meta12345678\x00\x00\x00\x0cmdatdata',
    );
    final samples = {
      'image/heic': heic,
      'image/webp': latin1.encode(
        'RIFF\x12\x00\x00\x00WEBPVP8L\x05\x00\x00\x00\x2f\x00\x00\x00\x00\x00',
      ),
      'image/jpeg': latin1.encode(
        '\xff\xd8\xff\xe1\x00\x04AB\xff\xc2\x00\x0b\x08\x00\x01\x00\x01'
        '\x01\x01\x11\x00\xff\xd9',
      ),
      'image/png': png,
    };
    for (final entry in samples.entries) {
      final bytes = entry.value;
      expect(imageContentType(bytes), entry.key);
      expect(
        () => imageContentType(bytes.sublist(0, bytes.length - 1)),
        throwsFormatException,
      );
    }
    final source = await File(p.join(root.path, '相机.heic')).writeAsBytes(heic);
    await expectLater(add(photo: source.path), throwsFormatException);
    final handle = await source.open(mode: FileMode.write);
    try {
      await handle.truncate(20 * 1024 * 1024 + 1);
    } finally {
      await handle.close();
    }
    await expectLater(add(photo: source.path), throwsFormatException);
    expect(store.pending(), isEmpty);
  });
}
