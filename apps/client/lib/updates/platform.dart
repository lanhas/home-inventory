import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'github.dart';
import 'release.dart';

const updateChannel = MethodChannel('app.jiayou/updates');

// TestFlight and App Store builds opt out with --dart-define=JIAYOU_IOS_PERSONAL=false.
bool get personalIOSInstall =>
    Platform.isIOS &&
    const bool.fromEnvironment('JIAYOU_IOS_PERSONAL', defaultValue: true);

/// Keep release credentials separate from the household pairing. No update
/// method needs access to LocalHome, its database or its media directory.
class UpdatePlatform {
  static const _key = 'jiayou_github_releases_v1';
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  UpdateTarget get target {
    if (Platform.isMacOS) return UpdateTarget.mac;
    if (Platform.isWindows) return UpdateTarget.windows;
    if (personalIOSInstall) return UpdateTarget.iosPersonal;
    if (Platform.isIOS) return UpdateTarget.ios;
    throw const UpdateError('暂不支持本机平台。');
  }

  Future<String?> readAccess() => _storage.read(key: _key);
  Future<void> saveAccess(String token) async {
    if (token.isEmpty) {
      await _storage.delete(key: _key);
    } else {
      await _storage.write(key: _key, value: token);
    }
    if ((await readAccess() ?? '') != token) {
      throw const UpdateError('无法保存更新授权，请检查系统凭据权限。');
    }
  }

  ReleaseSource source(String token) => GitHubReleases(token);
  ReleaseChecker checker(ReleaseSource source) =>
      ReleaseChecker(source, target);

  Future<Directory> createSession() async {
    final root = Directory(
      p.join((await getApplicationCacheDirectory()).path, 'jiayou-updates'),
    );
    await root.create(recursive: true);
    // Windows keeps the installer alive after the app exits. Only remove old
    // download sessions from this dedicated cache, never general user files.
    final threshold = DateTime.now().subtract(const Duration(days: 1));
    await for (final entry in root.list(followLinks: false)) {
      if (entry is Directory &&
          p.basename(entry.path).startsWith('download-')) {
        try {
          if ((await entry.stat()).modified.isBefore(threshold)) {
            await entry.delete(recursive: true);
          }
        } on FileSystemException {
          /* May still be in use. */
        }
      }
    }
    return root.createTemp('download-');
  }

  Future<void> install(Release release, File? file) async {
    if (target != release.target) throw const UpdateError('更新包与设备平台不匹配。');
    if (target == UpdateTarget.iosPersonal) {
      throw const UpdateError('个人安装请在 Mac 上更新或续签。');
    }
    if (target == UpdateTarget.ios) {
      await updateChannel.invokeMethod<void>(
        'openStore',
        release.storeLink!.toString(),
      );
      return;
    }
    if (file == null) throw const UpdateError('请先完成下载。');
    await ReleaseChecker.verify(file, release);
    if (target == UpdateTarget.mac) {
      await updateChannel.invokeMethod<void>('install', {
        'archive': file.absolute.path,
        'version': release.version,
        'build': release.build,
        'signature': release.signature,
      });
      return;
    }
    final app = File(Platform.resolvedExecutable).parent;
    final helper = File(p.join(app.path, 'jiayou-update.exe'));
    if (!await helper.exists() ||
        !await File(p.join(app.path, 'jiayou-install.json')).exists()) {
      throw const UpdateError('这个版本缺少更新程序，请先使用 Windows 完整发行包启动一次。');
    }
    final session = file.parent;
    final copy = await helper.copy(p.join(session.path, 'jiayou-update.exe'));
    await Process.start(
      copy.path,
      [
        '--pid',
        '$pid',
        '--target',
        app.path,
        '--archive',
        file.absolute.path,
        '--sha256',
        release.hash,
        '--signature',
        release.signature,
      ],
      workingDirectory: session.path,
      mode: ProcessStartMode.detached,
    );
    // The helper waits for this process before replacing any files.
    exit(0);
  }
}
