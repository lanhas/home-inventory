import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/updates/github.dart';
import 'package:home_inventory/updates/release.dart';

const _mac = 'jiayou-macos-arm64.zip';
const _windows = 'jiayou-windows-x64.zip';
const _testflight = 'https://testflight.apple.com/join/Abcd1234';
const _store = 'https://apps.apple.com/cn/app/jiayou/id1234567890';

class _Source implements ReleaseSource {
  String tag = 'v0.10.0';
  final assets = {
    'jiayou-update.json': 1,
    'jiayou-update.json.sig': 2,
    _mac: 3,
    _windows: 4,
  };
  final files = <int, List<int>>{
    3: utf8.encode('Mac'),
    4: utf8.encode('Windows'),
  };
  final downloads = <int>[];

  @override
  Future<ReleaseInfo> latest() async => ReleaseInfo(tag, assets);

  @override
  Future<List<int>> small(int assetId) async => files[assetId]!;

  @override
  Future<void> download(
    int assetId,
    File destination,
    int expectedBytes,
    void Function(int received) onProgress,
  ) async {
    downloads.add(assetId);
    final bytes = files[assetId]!;
    await destination.writeAsBytes(bytes, flush: true);
    onProgress(bytes.length);
  }

  @override
  void close() {}
}

Matcher _reject(String message) => throwsA(
  isA<UpdateError>().having((e) => e.message, '提示', contains(message)),
);

void main() {
  // Generate a disposable signing identity in memory. Nothing in the test
  // needs access to the distribution key or the application data directory.
  final ed = Ed25519();
  late SimpleKeyPair key;
  late String testKey;
  late _Source source;
  late Directory session;

  Future<String> sign(List<int> bytes) async =>
      base64Encode((await ed.sign(bytes, keyPair: key)).bytes);

  Future<void> publish({
    String version = '0.10.0',
    int build = 11,
    String? ios = _testflight,
    Map<String, dynamic>? assets,
  }) async {
    source.tag = 'v$version';
    final manifest = utf8.encode(
      jsonEncode({
        'schema': 1,
        'app': 'app.jiayou.homeInventory',
        'version': version,
        'build': build,
        'notes': '新版支持保存搭配',
        'ios_url': ios,
        'assets':
            assets ??
            {
              for (final name in [_mac, _windows])
                name: {
                  'size': source.files[source.assets[name]]!.length,
                  'sha256': sha256
                      .convert(source.files[source.assets[name]]!)
                      .toString(),
                  'signature': await sign(source.files[source.assets[name]]!),
                },
            },
      }),
    );
    source.files[1] = manifest;
    source.files[2] = ascii.encode('${await sign(manifest)}\n');
  }

  ReleaseChecker checker(UpdateTarget target) => ReleaseChecker(
    source,
    target,
    publicKey: testKey,
    currentVersion: '0.9.9',
    currentBuild: 10,
  );

  setUpAll(() async {
    key = await ed.newKeyPair();
    testKey = base64Encode((await key.extractPublicKey()).bytes);
  });

  setUp(() async {
    source = _Source();
    session = await Directory.systemTemp.createTemp('jiayou-release-');
    addTearDown(() => session.delete(recursive: true));
  });

  test('按语义版本判断并下载本机对应的已签名资产', () async {
    await publish();
    for (final (platform, name, id) in [
      (UpdateTarget.mac, _mac, 3),
      (UpdateTarget.windows, _windows, 4),
    ]) {
      final client = checker(platform);
      final release = (await client.check())!;
      expect(release.version, '0.10.0');
      expect(release.build, 11);
      expect(release.notes, '新版支持保存搭配');
      expect(release.target, platform);
      expect(release.assetId, id);
      expect(release.storeLink, isNull);
      expect(release.size, source.files[id]!.length);
      expect(release.hash, sha256.convert(source.files[id]!).toString());
      expect(release.signature, await sign(source.files[id]!));
      final progress = <int>[];
      final file = await client.download(release, session, progress.add);
      expect(file.uri.pathSegments.last, name);
      expect(await file.readAsBytes(), source.files[id]);
      expect(progress.last, release.size);
    }
    expect(source.downloads, [3, 4]);
  });

  test('没有新版、版本降级、构建号未递增和预发布均不可安装', () async {
    final client = checker(UpdateTarget.mac);
    for (final version in ['0.9.9', '0.8.0']) {
      await publish(version: version, build: 99);
      expect(await client.check(), isNull);
    }
    for (final build in [9, 10]) {
      await publish(build: build);
      await expectLater(client.check(), _reject('构建号'));
    }
    await publish(version: '0.10.0-beta.1');
    await expectLater(client.check(), _reject('发布信息'));
    await publish();
    source.tag = 'v0.11.0';
    await expectLater(client.check(), _reject('发布信息'));
    expect(source.downloads, isEmpty);
  });

  test('清单字节被改动、签名缺失或损坏时拒绝更新', () async {
    final client = checker(UpdateTarget.windows);
    await publish();
    source.files[1] = [...source.files[1]!, 32];
    await expectLater(client.check(), _reject('签名验证失败'));
    await publish();
    source.files[2] = utf8.encode('not a signature!');
    await expectLater(client.check(), _reject('签名验证失败'));
    source.assets.remove('jiayou-update.json.sig');
    await expectLater(client.check(), _reject('发布信息'));
    expect(source.downloads, isEmpty);
  });

  test('平台缺包、错包或未上传不能退回到其他平台', () async {
    final mac = checker(UpdateTarget.mac);
    final windows = checker(UpdateTarget.windows);
    await publish(assets: {});
    await expectLater(windows.check(), _reject('安装包'));
    await publish();
    final wrong = (await mac.check())!;
    await expectLater(
      windows.download(wrong, session, (_) {}),
      _reject('发布信息'),
    );
    source.assets.remove(_windows);
    await expectLater(windows.check(), _reject('发布信息'));
    expect(source.downloads, isEmpty);
  });

  test('同尺寸损坏与短包均会被清理，重试后重新核验安装文件', () async {
    await publish();
    final client = checker(UpdateTarget.mac);
    final release = (await client.check())!;
    final original = source.files[3]!;
    for (final bad in [
      utf8.encode('Bad'),
      [1],
    ]) {
      source.files[3] = bad;
      await expectLater(
        client.download(release, session, (_) {}),
        _reject('不符'),
      );
      expect(await session.list().toList(), isEmpty);
    }
    source.files[3] = original;
    final file = await client.download(release, session, (_) {});
    await file.writeAsString('Bad');
    await expectLater(ReleaseChecker.verify(file, release), _reject('不符'));
    await expectLater(client.download(release, session, (_) {}), _reject('重名'));
    expect(await file.readAsString(), 'Bad');
    expect(source.downloads, [3, 3, 3]);
  });

  test('个人 iPhone 只检查签名版本，无需商店链接且不下载任何安装包', () async {
    final client = checker(UpdateTarget.iosPersonal);
    for (final link in [null, _testflight, _store]) {
      await publish(ios: link);
      final release = (await client.check())!;
      expect(release.version, '0.10.0');
      expect(release.build, 11);
      expect(release.notes, '新版支持保存搭配');
      expect(release.target, UpdateTarget.iosPersonal);
      expect(release.storeLink, isNull);
      expect(release.assetId, 0);
      expect(release.size, 0);
      await expectLater(
        client.download(release, session, (_) {}),
        _reject('发布信息'),
      );
    }
    await publish(ios: null, version: '0.9.9', build: 10);
    expect(await client.check(), isNull);
    await publish(ios: null, build: 10);
    await expectLater(client.check(), _reject('构建号'));
    await publish(ios: null, assets: {});
    source.files[1] = [...source.files[1]!, 32];
    await expectLater(client.check(), _reject('签名验证失败'));
    expect(source.downloads, isEmpty);
  });

  test('商店版 iOS 只走 Apple 的 TestFlight 或 App Store，不下载桌面包', () async {
    final client = checker(UpdateTarget.ios);
    for (final link in [_testflight, _store]) {
      await publish(ios: link, assets: {});
      final release = (await client.check())!;
      expect(release.storeLink, Uri.parse(link));
      await expectLater(
        client.download(release, session, (_) {}),
        _reject('发布信息'),
      );
    }
    await publish(ios: null, assets: {});
    await expectLater(client.check(), _reject('暂未'));
    for (final bad in [
      'http://testflight.apple.com/join/Abcd1234',
      'https://testflight.apple.com.invalid/join/Abcd1234',
      'https://testflight.apple.com/download/Abcd1234',
      'https://testflight.apple.com/join/',
      'https://testflight.apple.com/join/Abcd1234/extra',
      'https://apps.apple.com:9443/cn/app/jiayou/id12345',
      'https://someone@apps.apple.com/cn/app/jiayou/id12345',
      'https://apps.apple.com/cn/app/jiayou/not-an-id',
    ]) {
      await publish(ios: bad, assets: {});
      await expectLater(client.check(), _reject('发布信息'));
    }
    expect(source.downloads, isEmpty);
  });
}
