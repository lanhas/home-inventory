// Alternate macOS AOT entry point for scripts/verify_mac_release.py only.
// Never call LocalHome.open() here. The application directory and Keychain
// service must be different from those used by the normal desktop app.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/sync.dart' as api;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

const _bindingKey = 'home_inventory_binding_v1';
const _location = '主卧 / 衣柜 / 上层';
const _moved = '玄关 / 挂架';

void _check(bool ok, String name) {
  if (!ok) throw StateError(name);
}

Future<void> _waitFor(bool Function() condition) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    _check(clock.elapsed.inSeconds < 30, 'timeout');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

// All files stay inside this test bundle's Application Support directory.
// Only the original input bytes and fixed status lines cross the sandbox.
Future<Directory> _testRoot(String runId) async {
  final support = await getApplicationSupportDirectory();
  _check(p.basename(support.path).endsWith('.smoke'), 'wrong application');
  return Directory(p.join(support.path, 'smoke-$runId'));
}

void _loseAcknowledgement(Directory root) {
  final db = sqlite3.open(
    p.join(root.path, 'inventory.sqlite'),
    mode: OpenMode.readWrite,
  );
  try {
    _check(db.select('SELECT op_id FROM outbox').isEmpty, 'unconfirmed upload');
    final op = db.select('SELECT op_id FROM items').single['op_id'];
    db.execute('BEGIN IMMEDIATE');
    db.execute('INSERT INTO outbox(op_id) VALUES (?)', [op]);
    db.execute('UPDATE sync_state SET last_seq=0');
    db.execute('COMMIT');
  } finally {
    db.dispose();
  }
}

Future<void> _report(String status) async {
  stdout.writeln('HOME_SMOKE $status');
  await stdout.flush();
}

Future<void> main() async {
  if (!Platform.isMacOS || !kReleaseMode) exit(2);
  final env = Platform.environment;
  final mode = env['HOME_SMOKE_MODE'] ?? '';
  final runId = env['HOME_SMOKE_ID'] ?? '';
  final port = int.tryParse(env['HOME_SMOKE_PORT'] ?? '');
  if (!const {
        'pair',
        'offline',
        'retry',
        'replay',
        'offline-edit',
        'retry-edit',
        'replay-edit',
        'clean',
        'health',
      }.contains(mode) ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(runId) ||
      port == null ||
      port < 1 ||
      port > 65535) {
    exit(2);
  }

  WidgetsFlutterBinding.ensureInitialized();
  final vault = FlutterSecureStorage(
    mOptions: MacOsOptions(
      accountName: 'app.jiayou.homeInventory.smoke.$runId',
      usesDataProtectionKeychain: false,
    ),
  );
  final url = 'https://127.0.0.1:$port';
  LocalHome? home;
  var step = 'keychain';
  var result = 1;
  try {
    if (mode == 'health') {
      // Run the production pinned transport. Never open a client database,
      // consume an invitation or read a stored credential for the live hub.
      step = 'health';
      final endpoint = Uri(
        scheme: 'https',
        host: env['HOME_SMOKE_LAN_IP']!,
        port: port,
      );
      await api.HouseholdSync.checkHealth(endpoint, env['HOME_SMOKE_PIN']!);
    } else if (mode == 'clean') {
      // One key in this run's test service. Never clear the whole keychain.
      try {
        await vault.delete(key: _bindingKey);
        _check(await vault.read(key: _bindingKey) == null, 'keychain cleanup');
      } finally {
        step = 'sandbox-cleanup';
        final root = await _testRoot(runId);
        if (await root.exists()) await root.delete(recursive: true);
        _check(!await root.exists(), 'test files left behind');
      }
    } else {
      step = 'sandbox-directory';
      final root = await _testRoot(runId);
      step = 'keychain';
      final prior = await vault.read(key: _bindingKey);
      if (mode == 'pair') {
        _check(
          prior == null && !await root.exists(),
          'new service already in use',
        );
      } else {
        _check(
          prior != null &&
              api.Binding.decode(prior).target.url.toString() == url,
          'missing or unexpected binding',
        );
      }
      step = 'open-store';
      final edited = mode.endsWith('-edit');
      final phase = edited ? mode.substring(0, mode.length - 5) : mode;
      final revision = edited ? 2 : 1;
      if (phase == 'replay') _loseAcknowledgement(root);
      final store = await ItemStore.open(root);
      final client = LocalHome(store, vault);
      home = client;
      await client.start();
      step = mode;
      if (mode == 'pair') {
        _check(!client.paired && client.items.isEmpty, 'not empty');
        client.savePreferences({
          'view': 'list',
          'showRecent': false,
          'defaultLocation': _location,
        });
        // The single-use invitation comes over a pipe, never argv or logs.
        final code = stdin.readLineSync(encoding: utf8) ?? '';
        _check(code.startsWith('jia1.'), 'bad invitation');
        final fields = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(code.substring(5)))),
        );
        _check(fields['url'] == url, 'expected the temporary loopback hub');
        step = 'pin-check';
        try {
          await api.HouseholdSync.checkHealth(Uri.parse(url), '0' * 64);
          throw StateError('untrusted pin accepted');
        } on HandshakeException {
          // An incorrect pin must be rejected before sending a request.
        }
        await api.HouseholdSync.checkHealth(Uri.parse(url), fields['pin']);
        step = 'pair';
        await client.pair(code);
        _check(client.online && client.paired && client.address == url, 'pair');
        _check(
          store.familyId == fields['family_id'] &&
              store.epoch != null &&
              store.cursor == 0,
          'first sync did not bind empty household',
        );
        step = 'keychain-readback';
        _check(await vault.read(key: _bindingKey) != null, 'missing binding');
      } else {
        _check(client.paired && client.address == url, 'restore');
        _check(
          client.preferences['view'] == 'list' &&
              client.preferences['showRecent'] == false &&
              client.preferences['defaultLocation'] == _location,
          'device preferences did not survive relaunch',
        );
        await _waitFor(() => !client.busy);
        if (phase != 'replay') _check(!client.online, 'expected offline');
        if (mode == 'offline-edit') {
          final original = client.items.single;
          final updated = await client.edit(
            id: original.id,
            expectedKey: original.editKey,
            name: '格纹羊毛围巾',
            category: original.category,
            subcategory: original.subcategory,
            location: _moved,
            tags: ['冬季', '通勤'],
            purchasedOn: original.purchasedOn,
            removePhoto: false,
          );
          _check(
            updated.id == original.id &&
                updated.createdAt == original.createdAt &&
                updated.photoHash == original.photoHash,
            'edited identity',
          );
          await _waitFor(() => !client.busy);
        }
        if (mode == 'offline') {
          final picker = File(p.join(root.path, 'picker.png'));
          await stdin.pipe(picker.openWrite());
          await client.add(
            name: '格纹围巾',
            category: '衣橱',
            subcategory: '围巾',
            location: _location,
            tags: ['冬季'],
            purchasedOn: '2026-11-05',
            photoPath: picker.path,
          );
          await picker.delete();
          await _waitFor(() => !client.busy);
        }
        final item = client.items.single;
        _check(
          item.revision == revision &&
              item.location == (edited ? _moved : _location) &&
              item.photoPath != null,
          'metadata',
        );
        _check(
          sha256
                  .convert(await File(item.photoPath!).readAsBytes())
                  .toString() ==
              item.photoHash,
          'photo',
        );
        if (phase != 'replay') {
          _check(item.pending && store.pending().length == 1, 'offline queue');
        }
        if (phase == 'retry') {
          step = 'automatic-retry';
          await _report('READY');
          // Python starts the hub. Do not trigger a manual client sync.
          await _waitFor(() => client.online && !client.busy);
        }
        if (phase == 'retry' || phase == 'replay') {
          _check(
            client.online &&
                !client.items.single.pending &&
                store.pending().isEmpty &&
                store.cursor == revision,
            'acknowledgement',
          );
        }
        if (phase == 'replay') {
          step = 'inventory-audit';
          final audit = await client.audit();
          _check(
            audit.records == 1 && audit.photos == 1 && audit.seq == revision,
            'audit totals',
          );
        }
      }
    }
    await _report('PASS');
    result = 0;
  } catch (error) {
    // Keep all exception text, stack traces and credentials out of reports.
    await _report('FAIL $step ${error.runtimeType}');
  } finally {
    // Cover an abrupt application exit with the SQLite WAL still open.
    if (!mode.startsWith('offline') || result != 0) home?.dispose();
  }
  exit(result);
}
