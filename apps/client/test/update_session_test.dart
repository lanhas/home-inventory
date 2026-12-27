import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/updates/github.dart';
import 'package:home_inventory/updates/platform.dart';
import 'package:home_inventory/updates/release.dart';
import 'package:home_inventory/updates/session.dart';

const _desktop = Release(
  version: '3.2.1',
  build: 100,
  notes: '新增衣物搭配和照片核对。',
  target: UpdateTarget.windows,
  size: 4 * 1024 * 1024,
);

// The UI is only allowed to pass the verified archive to the installer. Any
// attempt to open a file or use a real directory fails this test.
class _Archive extends Fake implements File {}

class _Folder extends Fake implements Directory {
  bool discarded = false;

  @override
  Future<Directory> delete({bool recursive = false}) async {
    expect(recursive, isTrue);
    discarded = true;
    return this;
  }
}

class _Feed extends Fake implements ReleaseChecker {
  Release? offered = _desktop;
  int checks = 0;
  bool failCheck = false;
  bool leakError = false;
  final archive = _Archive();
  Completer<File>? pending;

  @override
  Future<Release?> check() async {
    checks++;
    if (leakError) throw StateError('secret-url');
    if (failCheck) throw const UpdateError('暂时无法连接');
    return offered;
  }

  @override
  Future<File> download(
    Release release,
    Directory session,
    void Function(int) onProgress,
  ) {
    expect(release, same(offered));
    expect(session, isA<_Folder>());
    onProgress(release.size ~/ 4);
    pending = Completer<File>();
    return pending!.future;
  }
}

class _Source extends Fake implements ReleaseSource {
  _Source(this.feed);
  final _Feed feed;

  @override
  void close() {
    final pending = feed.pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(const UpdateError('更新已取消'));
    }
  }
}

class _Platform extends Fake implements UpdatePlatform {
  bool busy = false;
  final feed = _Feed();
  String? access = 'test-only';
  _Folder? folder;
  bool failInstall = false;
  Completer<Directory>? creating;
  final installs = <(Release, File?)>[];

  int legacyChecks = 0;
  int removals = 0;

  @override
  Future<bool> hasLegacyAccess() async {
    legacyChecks++;
    return access != null;
  }

  @override
  Future<void> removeLegacyAccess() async {
    removals++;
    access = null;
  }

  @override
  ReleaseSource source() => _Source(feed);

  @override
  ReleaseChecker checker(ReleaseSource source) {
    expect((source as _Source).feed, same(feed));
    return feed;
  }

  @override
  Future<Directory> createSession() async =>
      creating?.future ?? Future.value(folder = _Folder());

  @override
  Future<void> install(Release release, File? file) async {
    installs.add((release, file));
    if (failInstall) throw const UpdateError('安装未完成');
  }
}

Matcher rejected(String message) => throwsA(
  isA<UpdateError>().having((e) => e.message, '用户提示', contains(message)),
);

void main() {
  late _Platform platform;
  late UpdateSession session;
  late List<int> progress;
  Future<Object?> invoke(
    String method, [
    Map<String, dynamic> args = const {},
  ]) => session.invoke(method, args);

  setUp(() {
    platform = _Platform();
    progress = [];
    session = UpdateSession(
      busy: () => platform.busy,
      progress: progress.add,
      platform: platform,
    );
  });
  tearDown(() => session.dispose());

  Future<void> download() async {
    final call = invoke('download');
    await Future<void>.delayed(Duration.zero);
    platform.feed.pending!.complete(platform.feed.archive);
    expect(await call, isNull);
  }

  test('首装无授权也可检查并下载，公开更新不访问凭据库', () async {
    platform.access = null;
    expect(await invoke('checkUpdate'), {
      'version': _desktop.version,
      'build': _desktop.build,
      'notes': _desktop.notes,
      'size': _desktop.size,
      'store': null,
    });
    await download();
    expect(platform.legacyChecks, 0);
    expect(platform.removals, 0);
  });

  test('旧版授权不会用于更新，只有显式清理才移除且不影响已校验的包', () async {
    await invoke('checkUpdate');
    await download();
    expect(platform.legacyChecks, 0);
    expect(platform.removals, 0);
    expect(platform.access, 'test-only');
    expect(await invoke('updateAccess'), true);
    await invoke('saveAccess', {'token': ''});
    expect(platform.removals, 1);
    expect(await invoke('updateAccess'), false);
    expect(platform.folder!.discarded, false);
    await invoke('install');
    expect(platform.installs.single, (_desktop, platform.feed.archive));
  });

  test('更新只接受固定请求，拒绝界面传入文件、网址和任何非空令牌', () async {
    for (final method in [
      'install',
      'checkUpdate',
      'download',
      'cancelUpdate',
      'updateAccess',
    ]) {
      await expectLater(
        invoke(method, {'archive': 'outside.zip'}),
        rejected('格式'),
      );
    }
    await expectLater(invoke('other'), rejected('格式'));
    await expectLater(
      invoke('saveAccess', {'token': 'valid-format'}),
      rejected('格式'),
    );
    await expectLater(invoke('saveAccess', {'token': 42}), rejected('格式'));
    await expectLater(
      invoke('saveAccess', {'token': 'a', 'url': 'another'}),
      rejected('格式'),
    );
    await expectLater(invoke('saveAccess', {'token': 'a b'}), rejected('格式'));
    await expectLater(invoke('saveAccess', {'token': '  '}), rejected('格式'));
    expect(platform.access, 'test-only');
    expect(platform.feed.checks, 0);
    expect(platform.installs, isEmpty);
  });

  test('拒绝重复下载和未完成的安装，校验后需确认且不能在同步时安装', () async {
    await expectLater(invoke('download'), rejected('检查'));
    await invoke('checkUpdate');
    await expectLater(invoke('install'), rejected('下载'));
    final call = invoke('download');
    await Future<void>.delayed(Duration.zero);
    expect(progress, [_desktop.size ~/ 4]);
    await expectLater(invoke('download'), rejected('正在处理'));
    await expectLater(invoke('install'), rejected('正在处理'));
    platform.feed.pending!.complete(platform.feed.archive);
    await call;
    await expectLater(invoke('download'), rejected('检查'));
    platform.busy = true;
    await expectLater(invoke('install'), rejected('正在同步'));
    platform.busy = false;
    expect(platform.installs, isEmpty);
    await invoke('install');
    expect(platform.installs.single, (_desktop, platform.feed.archive));
    await expectLater(invoke('install'), rejected('下载'));
    session.dispose();
    expect(platform.folder!.discarded, false);
  });

  test('检查异常可重试，未发现新版会清除旧包，异常详情不会外传', () async {
    platform.feed.failCheck = true;
    await expectLater(invoke('checkUpdate'), rejected('暂时无法连接'));
    platform.feed.failCheck = false;
    platform.feed.leakError = true;
    await expectLater(invoke('checkUpdate'), rejected('检查更新失败'));
    platform.feed.leakError = false;
    await invoke('checkUpdate');
    await download();
    platform.feed.offered = null;
    expect(await invoke('checkUpdate'), isNull);
    expect(platform.folder!.discarded, true);
    await expectLater(invoke('install'), rejected('下载'));
    expect(platform.feed.checks, 4);
  });

  test('取消下载与选择稍后都清理临时目录，重试使用新会话', () async {
    await invoke('checkUpdate');
    final pending = expectLater(invoke('download'), rejected('已取消'));
    await Future<void>.delayed(Duration.zero);
    final first = platform.folder!;
    expect(await invoke('cancelUpdate'), isNull);
    await pending;
    expect(first.discarded, true);
    await invoke('checkUpdate');
    await download();
    expect(platform.folder, isNot(same(first)));
    await invoke('cancelUpdate');
    expect(platform.folder!.discarded, true);
    expect(platform.installs, isEmpty);
  });

  test('等待分配缓存时取消，不会继续写入或留下目录', () async {
    await invoke('checkUpdate');
    final folder = _Folder();
    final creating = platform.creating = Completer<Directory>();
    final result = expectLater(invoke('download'), rejected('已取消'));
    final cancel = invoke('cancelUpdate');
    creating.complete(folder);
    await cancel;
    await result;
    expect(folder.discarded, true);
    expect(progress, isEmpty);
    expect(platform.feed.pending, isNull);
  });

  test('退出应用中止正在进行的下载，已释放会话无法重用', () async {
    await invoke('checkUpdate');
    final pending = expectLater(invoke('download'), rejected('已取消'));
    await Future<void>.delayed(Duration.zero);
    session.dispose();
    await pending;
    expect(platform.folder!.discarded, true);
    await expectLater(invoke('install'), rejected('已取消'));
  });

  test('安装失败允许再次确认，使用同一已校验的包', () async {
    await invoke('checkUpdate');
    await download();
    platform.failInstall = true;
    await expectLater(invoke('install'), rejected('安装未完成'));
    expect(platform.folder!.discarded, false);
    platform.failInstall = false;
    await invoke('install');
    expect(platform.installs, [
      (_desktop, platform.feed.archive),
      (_desktop, platform.feed.archive),
    ]);
  });

  test('个人 iPhone 查询后不保留安装能力，直接请求也不会跳商店或创建下载', () async {
    platform.feed.offered = const Release(
      version: '3.2.1',
      build: 100,
      notes: '改进拍照流程',
      target: UpdateTarget.iosPersonal,
    );
    expect(await invoke('checkUpdate'), {
      'version': '3.2.1',
      'build': 100,
      'notes': '改进拍照流程',
      'size': 0,
      'store': null,
    });
    await expectLater(invoke('download'), rejected('检查'));
    await expectLater(invoke('install'), rejected('下载'));
    expect(platform.folder, isNull);
    expect(platform.installs, isEmpty);
  });

  for (final (store, link) in [
    ('TestFlight', 'https://testflight.apple.com/join/Abcd1234'),
    ('App Store', 'https://apps.apple.com/cn/app/jiayou/id1234567890'),
  ]) {
    test('iPhone 前往 $store，界面只收到渠道名，不创建下载', () async {
      final release = Release(
        version: '3.2.1',
        build: 100,
        notes: '改进拍照流程',
        target: UpdateTarget.ios,
        storeLink: Uri.parse(link),
      );
      platform.feed.offered = release;
      final offer = await invoke('checkUpdate') as Map;
      expect(offer['store'], store);
      expect(offer.toString(), isNot(contains(link)));
      await expectLater(invoke('download'), rejected('检查'));
      expect(platform.installs, isEmpty);
      await invoke('install');
      expect(platform.installs.single, (release, null));
      expect(platform.folder, isNull);
    });
  }
}
