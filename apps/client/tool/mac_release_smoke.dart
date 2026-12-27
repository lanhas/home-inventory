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

const _bindingKey = 'home_inventory_binding_v1';
const _location = '主卧 / 衣柜 / 上层';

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

Future<void> main() async {
  if (!Platform.isMacOS || !kReleaseMode) exit(2);
  final env = Platform.environment;
  final dir = env['HOME_SMOKE_DIR'] ?? '';
  final mode = env['HOME_SMOKE_MODE'] ?? '';
  final runId = env['HOME_SMOKE_ID'] ?? '';
  final port = int.tryParse(env['HOME_SMOKE_PORT'] ?? '');
  if (!const {
        'pair',
        'offline',
        'retry',
        'replay',
        'clean',
        'health',
      }.contains(mode) ||
      !p.isAbsolute(dir) ||
      !RegExp(r'^[0-9a-f]{32}$').hasMatch(runId) ||
      !p.basename(dir).startsWith('home-mac-$runId-') ||
      port == null ||
      port < 1 ||
      port > 65535) {
    exit(2);
  }

  WidgetsFlutterBinding.ensureInitialized();
  final report = File(p.join(dir, '$mode.result'));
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
      await vault.delete(key: _bindingKey);
      _check(await vault.read(key: _bindingKey) == null, 'keychain cleanup');
    } else {
      final prior = await vault.read(key: _bindingKey);
      if (mode == 'pair') {
        _check(prior == null, 'new service already in use');
      } else {
        _check(
          prior != null &&
              api.Binding.decode(prior).target.url.toString() == url,
          'missing or unexpected binding',
        );
      }
      step = 'open-store';
      final store = await ItemStore.open(Directory(p.join(dir, 'client')));
      final client = LocalHome(store, vault);
      home = client;
      await client.start();
      step = mode;
      if (mode == 'pair') {
        _check(!client.paired && client.items.isEmpty, 'not empty');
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
        step = 'keychain-readback';
        _check(await vault.read(key: _bindingKey) != null, 'missing binding');
      } else {
        _check(client.paired && client.address == url, 'restore');
        await _waitFor(() => !client.busy);
        if (mode != 'replay') _check(!client.online, 'expected offline');
        if (mode == 'offline') {
          await client.add(
            name: '格纹围巾',
            category: '衣橱',
            subcategory: '围巾',
            location: _location,
            tags: ['冬季'],
            purchasedOn: '2026-11-05',
            photoPath: p.join(dir, 'picker.png'),
          );
          await _waitFor(() => !client.busy);
        }
        final item = client.items.single;
        _check(
          item.location == _location && item.photoPath != null,
          'metadata',
        );
        _check(
          sha256
                  .convert(await File(item.photoPath!).readAsBytes())
                  .toString() ==
              item.photoHash,
          'photo',
        );
        if (mode != 'replay') {
          _check(item.pending && store.pending().length == 1, 'offline queue');
        }
        if (mode == 'retry') {
          step = 'automatic-retry';
          await File(p.join(dir, 'ready')).create();
          // Python starts the hub. Do not trigger a manual client sync.
          await _waitFor(() => client.online && !client.busy);
        }
        if (mode == 'retry' || mode == 'replay') {
          _check(
            client.online &&
                !client.items.single.pending &&
                store.pending().isEmpty &&
                store.cursor == 1,
            'acknowledgement',
          );
        }
      }
    }
    await report.writeAsString('PASS', flush: true);
    result = 0;
  } catch (error) {
    // Keep all exception text, stack traces and credentials out of reports.
    await report.writeAsString('FAIL $step ${error.runtimeType}', flush: true);
  } finally {
    // Cover an abrupt application exit with the SQLite WAL still open.
    if (mode != 'offline' || result != 0) home?.dispose();
  }
  exit(result);
}
