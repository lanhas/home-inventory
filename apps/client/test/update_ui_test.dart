import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/ui/design.dart';
import 'package:home_inventory/ui/updates.dart';
import 'package:home_inventory/updates/github.dart';
import 'package:home_inventory/updates/platform.dart';
import 'package:home_inventory/updates/release.dart';
import 'package:material_ui/material_ui.dart';

const _desktop = Release(
  version: '3.2.1',
  build: 100,
  notes: '新增衣物搭配和照片核对。',
  target: UpdateTarget.windows,
  size: 4 * 1024 * 1024,
);

class _Home extends Fake implements HomeController {
  @override
  bool busy = false;
}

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
  final archive = _Archive();
  Completer<File>? pending;

  @override
  Future<Release?> check() async {
    checks++;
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
  final home = _Home();
  final feed = _Feed();
  String? access = 'test-only';
  _Folder? folder;
  bool failInstall = false;
  final installs = <(Release, File?)>[];

  @override
  Future<String?> readAccess() async => access;

  @override
  Future<void> saveAccess(String token) async {
    access = token.isEmpty ? null : token;
  }

  @override
  ReleaseSource source(String token) {
    expect(token, access);
    return _Source(feed);
  }

  @override
  ReleaseChecker checker(ReleaseSource source) {
    expect((source as _Source).feed, same(feed));
    return feed;
  }

  @override
  Future<Directory> createSession() async => folder = _Folder();

  @override
  Future<void> install(Release release, File? file) async {
    installs.add((release, file));
    if (failInstall) throw const UpdateError('安装未完成');
  }
}

Future<void> _tap(WidgetTester t, String text) async {
  final button = find.text(text);
  await t.ensureVisible(button);
  await t.pump();
  await t.tap(button);
  await t.pumpAndSettle();
}

Future<void> _open(
  WidgetTester t,
  _Platform platform, {
  bool small = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = small ? const Size(320, 568) : const Size(1024, 720);
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  await t.pumpWidget(
    MaterialApp(
      theme: homeTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) =>
                  UpdatePanel(home: platform.home, platform: platform),
            ),
            child: const Text('打开面板'),
          ),
        ),
      ),
    ),
  );
  await _tap(t, '打开面板');
}

void main() {
  testWidgets('320 宽首次保存授权后检查版本，下载结束仍需手动确认', (t) async {
    final p = _Platform()..access = null;
    await _open(t, p, small: true);
    expect(find.text('连接私有发布库'), findsOneWidget);
    expect(p.feed.checks, 0);
    final field = find.byKey(const ValueKey('update-token'));
    expect(t.widget<TextField>(field).obscureText, isTrue);
    await t.enterText(field, '  mock-value  ');
    await _tap(t, '保存并检查更新');
    expect(p.access, 'mock-value');
    expect(p.feed.checks, 1);
    expect(find.text('发现新版本 3.2.1'), findsOneWidget);
    expect(find.text(_desktop.notes), findsOneWidget);
    expect(find.text('新版本 3.2.1 · 4.0 MB'), findsOneWidget);
    expect(p.folder, isNull);
    await _tap(t, '下载更新');
    expect(find.text('1.0 / 4.0 MB'), findsOneWidget);
    expect(
      t
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      .25,
    );
    expect(find.text('安装并重启'), findsNothing);
    p.feed.pending!.complete(p.feed.archive);
    await t.pumpAndSettle();
    expect(find.text('更新已就绪'), findsOneWidget);
    expect(p.installs, isEmpty);
    p.home.busy = true;
    await _tap(t, '安装并重启');
    expect(find.textContaining('正在同步'), findsOneWidget);
    expect(p.installs, isEmpty);
    p.home.busy = false;
    await _tap(t, '安装并重启');
    expect(p.installs.single, (_desktop, p.feed.archive));
    expect(find.byType(UpdatePanel), findsNothing);
    expect(p.folder!.discarded, isFalse);
  });

  testWidgets('检查失败可以重试，最新版本不显示下载，允许移除授权', (t) async {
    final p = _Platform();
    p.feed.failCheck = true;
    await _open(t, p);
    expect(find.text('暂时无法连接'), findsOneWidget);
    p.feed
      ..failCheck = false
      ..offered = null;
    await _tap(t, '重新检查');
    expect(p.feed.checks, 2);
    expect(find.text('已是最新版本'), findsOneWidget);
    expect(find.text('下载更新'), findsNothing);
    await _tap(t, '管理更新授权');
    await _tap(t, '移除本机更新授权');
    expect(p.access, isNull);
    expect(p.feed.checks, 2);
    expect(find.text('连接私有发布库'), findsOneWidget);
  });

  testWidgets('取消正在下载的包以及下载后选择稍后均清理临时目录', (t) async {
    final p = _Platform();
    await _open(t, p);
    await _tap(t, '下载更新');
    await _tap(t, '取消下载');
    expect(find.text('更新已取消'), findsOneWidget);
    expect(p.folder!.discarded, isTrue);
    await _tap(t, '重新检查');
    await _tap(t, '下载更新');
    p.feed.pending!.complete(p.feed.archive);
    await t.pumpAndSettle();
    await _tap(t, '稍后再说');
    expect(p.folder!.discarded, isTrue);
    expect(p.installs, isEmpty);
  });

  testWidgets('安装失败保留已校验文件，可再次确认安装', (t) async {
    final p = _Platform()..failInstall = true;
    await _open(t, p);
    await _tap(t, '下载更新');
    p.feed.pending!.complete(p.feed.archive);
    await t.pumpAndSettle();
    await _tap(t, '安装并重启');
    expect(find.text('安装未完成'), findsOneWidget);
    expect(p.folder!.discarded, isFalse);
    p.failInstall = false;
    await _tap(t, '安装并重启');
    expect(p.installs, [
      (_desktop, p.feed.archive),
      (_desktop, p.feed.archive),
    ]);
  });

  for (final (store, link) in [
    ('TestFlight', 'https://testflight.apple.com/join/Abcd1234'),
    ('App Store', 'https://apps.apple.com/cn/app/jiayou/id1234567890'),
  ]) {
    testWidgets('iPhone 点击后前往 $store，不创建桌面下载任务', (t) async {
      final p = _Platform();
      final release = Release(
        version: '3.2.1',
        build: 100,
        notes: '改进拍照流程',
        target: UpdateTarget.ios,
        storeLink: Uri.parse(link),
      );
      p.feed.offered = release;
      await _open(t, p, small: true);
      expect(find.text('下载更新'), findsNothing);
      expect(p.installs, isEmpty);
      await _tap(t, '前往 $store 更新');
      expect(p.installs.single, (release, null));
      expect(p.folder, isNull);
      expect(p.feed.pending, isNull);
    });
  }
}
