// Windows AOT test entry point, invoked only by scripts/verify_windows_release.py.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:home_inventory/controller.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
// Use the interface bundled with the locked path_provider for test isolation.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TemporaryPaths extends PathProviderPlatform {
  _TemporaryPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

void require(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> waitFor(bool Function() done) async {
  final clock = Stopwatch()..start();
  while (!done()) {
    require(clock.elapsed.inSeconds < 30, 'sync timeout');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

// The optional live probe uses a public certificate only. It never opens
// a client database or sends credentials or item data to the live hub.
Future<void> probe(String dir, String address, int port) async {
  final pem = await File(p.join(dir, 'public.crt')).readAsBytes();
  final trust = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificatesBytes(pem);
  final socket = await Socket.connect(
    InternetAddress(address),
    port,
    timeout: const Duration(seconds: 5),
  );
  try {
    final tls = await SecureSocket.secure(
      socket,
      host: 'homehub.local',
      context: trust,
    ).timeout(const Duration(seconds: 5));
    try {
      tls.write(
        'GET /v1/health HTTP/1.1\r\nHost: homehub.local\r\nConnection: close\r\n\r\n',
      );
      await tls.flush();
      final response = await utf8.decoder
          .bind(tls)
          .join()
          .timeout(const Duration(seconds: 5));
      final parts = response.split('\r\n\r\n');
      require(parts.first.startsWith('HTTP/1.1 200 '), 'health status');
      require(jsonDecode(parts.last)['ok'] == true, 'health response');
    } finally {
      tls.destroy();
    }
  } finally {
    socket.destroy();
  }
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isWindows || !kReleaseMode || args.length < 2) exit(2);
  final mode = args.first;
  if (!const ['pair', 'offline', 'retry', 'health'].contains(mode)) exit(2);
  final port = int.parse(args[1]);
  final url = 'https://127.0.0.1:$port';
  final dir = p.dirname(Platform.resolvedExecutable);
  if (!p.basename(dir).startsWith('home-release-')) exit(2);
  final support = p.join(dir, 'client');
  final report = File(p.join(dir, '$mode.result'));
  LocalHome? home;
  var result = 1;
  try {
    if (mode == 'health') {
      await probe(dir, args[2], port);
      await report.writeAsString('PASS', flush: true);
      exit(0);
    }
    PathProviderPlatform.instance = _TemporaryPaths(support);
    require((await getApplicationSupportDirectory()).path == support, 'path');
    final client = await LocalHome.open();
    home = client;
    if (mode == 'pair') {
      require(!client.paired && client.items.isEmpty, 'not empty');
      final invite = await Process.run(p.join(dir, 'homehub.exe'), [
        'invite',
        '-data',
        p.join(dir, 'host'),
        '-address',
        url,
      ]);
      require(invite.exitCode == 0, 'invite');
      await client.pair((invite.stdout as String).trim());
      require(client.online && client.paired, 'pair');
    } else {
      require(client.paired && client.address == url, 'credential restore');
      await waitFor(() => !client.busy);
      require(!client.online, 'hub should be offline');
      if (mode == 'offline') {
        await client.add(
          name: '格纹围巾',
          category: '衣橱',
          subcategory: '围巾',
          location: '主卧 / 衣柜 / 上层',
          tags: ['冬季'],
          purchasedOn: '2026-11-05',
          photoPath: p.join(dir, 'picker.png'),
        );
        await waitFor(() => !client.busy);
      }
      require(
        client.items.single.pending && client.store.pending().length == 1,
        'unconfirmed item lost',
      );
      if (mode == 'retry') {
        // Let the harness restart only the hub. Never trigger sync here.
        await File(p.join(dir, 'ready')).create();
        await waitFor(() => !client.busy && client.online);
        final item = client.items.single;
        require(
          !item.pending &&
              item.location == '主卧 / 衣柜 / 上层' &&
              client.store.pending().isEmpty &&
              client.store.cursor == 1,
          'retry',
        );
      }
    }
    await report.writeAsString('PASS', flush: true);
    result = 0;
  } catch (error) {
    // No exception payloads, invitations or access tokens in test reports.
    await report.writeAsString('FAIL ${error.runtimeType}', flush: true);
  } finally {
    home?.dispose();
  }
  exit(result);
}
