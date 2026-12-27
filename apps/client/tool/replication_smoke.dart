// Run from apps/client after flutter pub get and building the real Go hub.
// This uses real temporary SQLite files, Dart native sockets and a separate
// process for the offline write. No mock API, no exposed LAN listener.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/sync.dart';
import 'package:home_inventory/sync_loop.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const place = '主卧 / 衣柜 / 上层收纳盒';
const scarf = '砖红格纹围巾';
void check(bool condition, String what) {
  if (!condition) throw StateError(what);
}

Future<void> writeAndExit(String dir, String source) async {
  final store = await ItemStore.open(Directory(dir));
  final temp = await File(source).copy(p.join(dir, 'picker.png'));
  final item = await store.add(
    name: scarf,
    category: '衣橱',
    subcategory: '围巾',
    location: place,
    tags: ['通勤', '冬季'],
    purchasedOn: '2026-11-05',
    photoPath: temp.path,
  );
  await temp.delete();
  check(item.pending && store.pending().length == 1, 'missing outbox');
  // Deliberately skip close() so recovery also covers an open WAL.
  exit(0);
}

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && args.first == '--offline-child') {
    await writeAndExit(args[1], args[2]);
    return;
  }
  final hub = File(args.isEmpty ? '../../.build/homehub' : args.first).absolute;
  final picture = File('../../prototype/catalog.png').absolute;
  if (!hub.existsSync() || !picture.existsSync()) {
    throw StateError('先构建主机，然后在 apps/client 下运行本测试');
  }
  final expected = sha256.convert(await picture.readAsBytes()).toString();
  final root = await Directory.systemTemp.createTemp('home-inventory-e2e-');
  final data = p.join(root.path, 'hub');
  final a = Directory(p.join(root.path, 'phone'));
  final b = Directory(p.join(root.path, 'mac'));
  final c = Directory(p.join(root.path, 'windows'));
  final reserve = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final address = '127.0.0.1:${reserve.port}';
  await reserve.close();
  Process? server;
  final stores = <ItemStore>[];

  Future<ItemStore> open(Directory dir) async {
    final s = await ItemStore.open(dir);
    stores.add(s);
    return s;
  }

  Future<void> start() async {
    final proc = await Process.start(hub.path, [
      'serve',
      '-data',
      data,
      '-listen',
      address,
    ]);
    server = proc;
    final ready = Completer<void>();
    proc.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((
      s,
    ) {
      if (s.contains('HTTPS') && !ready.isCompleted) ready.complete();
    });
    proc.stdout.drain<void>();
    unawaited(
      proc.exitCode.then((n) {
        if (!ready.isCompleted) {
          ready.completeError(StateError('homehub exited: $n'));
        }
      }),
    );
    await ready.future.timeout(const Duration(seconds: 12));
  }

  Future<void> stop() async {
    final process = server;
    if (process != null) {
      process.kill(
        Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigint,
      );
      await process.exitCode.timeout(const Duration(seconds: 16));
      server = null;
    }
  }

  Future<String> invite() async {
    final result = await Process.run(hub.path, [
      'invite',
      '-data',
      data,
      '-address',
      'https://$address',
    ]);
    check(result.exitCode == 0, 'cannot create invite');
    return (result.stdout as String).trim();
  }

  Future<Binding> pair(ItemStore s, String name) async {
    final sync = HouseholdSync(s);
    final code = await invite();
    final binding = await sync.pair(code, name);
    try {
      await sync.pair(code, name);
      throw StateError('one-time invite reused');
    } on SyncFailure catch (e) {
      check(e.httpStatus == 401, 'wrong invite response');
    }
    await sync.run(binding);
    return Binding.decode(binding.encode());
  }

  Future<void> verify(ItemStore s) async {
    final item = s.list().single;
    check(
      item.name == scarf &&
          item.location == place &&
          item.tags.join('/') == '通勤/冬季',
      'fields changed',
    );
    check(
      item.purchasedOn == '2026-11-05' && item.subcategory == '围巾',
      'lost metadata',
    );
    check(
      item.photoHash == expected &&
          sha256
                  .convert(await File(item.photoPath!).readAsBytes())
                  .toString() ==
              expected,
      'changed photo',
    );
    check(
      !item.pending && s.pending().isEmpty && s.cursor == 1,
      'unexpected queue or cursor',
    );
  }

  try {
    await start();
    final phone = await open(a);
    final mac = await open(b);
    final win = await open(c);
    final one = await pair(phone, 'ios'),
        two = await pair(mac, 'macos'),
        three = await pair(win, 'windows');
    final macSync = HouseholdSync(mac);
    final winSync = HouseholdSync(win);
    final empty = await macSync.audit(two);
    check(
      empty.records == 0 && empty.photos == 0 && empty.seq == 0,
      'empty inventory did not verify correctly',
    );
    Future<void> expectMismatch(String state) async {
      try {
        await macSync.audit(two);
        throw StateError('audit accepted $state');
      } on SyncFailure catch (error) {
        check(
          error.httpStatus == null,
          'transport failure during $state check',
        );
      }
    }

    final invalid = jsonDecode(one.encode()) as Json;
    invalid['pin'] = '0' * 64;
    try {
      await HouseholdSync(phone).run(Binding.decode(jsonEncode(invalid)));
      throw StateError('accepted wrong certificate pin');
    } on HandshakeException {
      /* Pinned TLS rejected a different identity. */
    }
    await phone.close();
    stores.remove(phone);
    await stop();
    stdout.writeln(
      'PASS 3 distinct devices paired, single use and pin enforced',
    );
    final result = await Process.run(Platform.resolvedExecutable, [
      '--packages=.dart_tool/package_config.json',
      'tool/replication_smoke.dart',
      '--offline-child',
      a.path,
      picture.path,
    ]);
    if (result.exitCode != 0) {
      throw StateError('child failed: ${result.stderr}');
    }
    final reopened = await open(a);
    final pending = reopened.pending().single;
    check(
      pending.item.pending && pending.item.location == place,
      'did not survive process exit',
    );
    final uploader = HouseholdSync(reopened);
    final confirmed = Completer<void>();
    final loop = SyncLoop(() async {
      try {
        await uploader.run(one);
        if (!confirmed.isCompleted) confirmed.complete();
        return true;
      } on SocketException {
        return false;
      } catch (e, st) {
        if (!confirmed.isCompleted) confirmed.completeError(e, st);
        return false;
      }
    });
    await loop.request();
    check(
      reopened.pending().single.opId == pending.opId && reopened.cursor == 0,
      'lost unconfirmed write',
    );
    stdout.writeln(
      'PASS offline write, picker source removed, abrupt process exit, reopen and failed sync',
    );
    await start();
    // Restart the server only. The production scheduler must do the rest.
    try {
      await confirmed.future.timeout(const Duration(seconds: 20));
    } finally {
      loop.close();
    }
    stdout.writeln('PASS automatic upload after restart without a manual sync');
    await verify(reopened);
    await stop();
    // Restore the exact pre-ack queue row. This models losing the local
    // acknowledgement after a successful server transaction.
    final db = sqlite3.open(p.join(a.path, 'inventory.sqlite'));
    db.execute('INSERT INTO outbox(op_id) VALUES (?)', [pending.opId]);
    db.execute('UPDATE sync_state SET last_seq=0');
    db.dispose();
    await start();
    await uploader.run(one);
    await uploader.run(one);
    await expectMismatch('stale replica');
    check(
      mac.cursor == 0 && mac.list().isEmpty,
      'audit wrote to stale replica',
    );
    await Future.wait([
      HouseholdSync(mac).run(two),
      HouseholdSync(win).run(three),
    ]);
    await verify(reopened);
    await verify(mac);
    await verify(win);
    check(
      mac.list().single.id == pending.item.id &&
          win.list().single.id == pending.item.id,
      'replica IDs changed',
    );
    await stop();
    final primary = sqlite3.open(
      p.join(data, 'inventory.sqlite'),
      mode: OpenMode.readOnly,
    );
    for (final table in ['items', 'op_receipts', 'changelog', 'media']) {
      check(
        primary.select('SELECT count(*) AS n FROM $table').single['n'] == 1,
        'unexpected $table count',
      );
    }
    primary.dispose();
    stdout.writeln(
      'PASS real TLS, hub restart, duplicate retry, 3 SQLite replicas, 1 item, 1 receipt, 1 log, byte-identical photo',
    );
    // These databases, files and bindings are disposable test fixtures only.
    await start();
    final first = await macSync.audit(two);
    check(
      first.records == 1 && first.photos == 1 && first.seq == 1,
      'initial audit',
    );
    final localPhoto = File(mac.list().single.photoPath!);
    await localPhoto.writeAsBytes([1, 2, 3], flush: true);
    await expectMismatch('damaged local cover');
    check(await localPhoto.length() == 3, 'audit silently overwrote a cover');
    await localPhoto.writeAsBytes(await picture.readAsBytes(), flush: true);
    final fixture = sqlite3.open(p.join(b.path, 'inventory.sqlite'));
    final original =
        fixture.select('SELECT payload FROM items').single['payload'] as String;
    fixture.execute('UPDATE items SET payload=?', [
      jsonEncode({...jsonDecode(original) as Map, 'location': '错误位置'}),
    ]);
    await expectMismatch('modified location');
    fixture.execute('UPDATE items SET payload=?', [original]);
    fixture.dispose();
    // Use a different PNG in each direction. A shared fixture already cached
    // on every device would hide a missing upload or download.
    final fromMac = File('../../docs/phase-1/first-launch.png');
    final fromWindows = File('../../docs/phase-1/offline-query.png');
    final jacket = await mac.add(
      name: '羊绒外套',
      category: '衣橱',
      subcategory: '外套',
      location: '主卧 / 衣柜 / 挂衣区',
      tags: ['通勤'],
      purchasedOn: '2026-10-01',
      photoPath: fromMac.path,
    );
    await expectMismatch('pending addition');
    check(mac.pending().single.item.id == jacket.id, 'audit altered outbox');
    await macSync.run(two);
    await winSync.run(three);
    check(
      win.list().any(
        (i) =>
            i.id == jacket.id &&
            i.location == jacket.location &&
            i.photoHash == jacket.photoHash,
      ),
      'Mac to Windows replica',
    );
    final hat = await win.add(
      name: '棒球帽',
      category: '衣橱',
      subcategory: '帽子',
      location: '玄关 / 置物架',
      tags: ['出门'],
      purchasedOn: '',
      photoPath: fromWindows.path,
    );
    await winSync.run(three);
    await macSync.run(two);
    check(
      mac.list().any(
        (i) =>
            i.id == hat.id &&
            i.location == hat.location &&
            i.photoHash == hat.photoHash,
      ),
      'Windows to Mac replica',
    );
    mac.saveOutfit(name: '周末', itemIds: [jacket.id, hat.id]);
    await macSync.run(two);
    await winSync.run(three);
    for (final audit in [
      await macSync.audit(two),
      await winSync.audit(three),
    ]) {
      check(
        audit.records == 3 && audit.photos == 3 && audit.seq == 3,
        'final snapshot mismatch',
      );
    }
    check(
      mac.listOutfits().single.name == '周末' && win.listOutfits().isEmpty,
      'local outfit scope',
    );
    stdout.writeln(
      'PASS isolated Mac/Windows replicas in both directions, read-only audit, image/metadata mismatch detection, local outfits',
    );
    // Cross the 100-change page boundary. Reuse a single photo once to
    // distinguish number of items from number of distinct media blobs.
    for (var i = 0; i < 98; i++) {
      await win.add(
        name: '分页样本 $i',
        category: '其他物品',
        subcategory: '待整理',
        location: '储藏间',
        tags: const [],
        purchasedOn: '',
        photoPath: i == 97 ? fromWindows.path : null,
      );
    }
    await winSync.run(three);
    await uploader.run(one);
    final paged = await uploader.audit(one);
    check(
      paged.records == 101 && paged.photos == 3 && paged.seq == 101,
      'incomplete multi-page audit or duplicate image count',
    );
    stdout.writeln('PASS read-only audit across 101 items and 3 unique images');
  } finally {
    await stop();
    for (final s in stores) {
      await s.close();
    }
    await root.delete(recursive: true);
  }
}
