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
    final one = await pair(phone, 'iPhone'),
        two = await pair(mac, 'Mac'),
        three = await pair(win, 'Windows');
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
  } finally {
    await stop();
    for (final s in stores) {
      await s.close();
    }
    await root.delete(recursive: true);
  }
}
