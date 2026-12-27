import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'github.dart';
import 'platform.dart';
import 'release.dart';

/// Only the summary and download count cross into the TypeScript UI. The
/// verified release, package path, Apple URL and stored credentials stay here.
class UpdateSession {
  UpdateSession({
    required this.busy,
    required this.progress,
    UpdatePlatform? platform,
  }) : _platform = platform ?? UpdatePlatform();

  final bool Function() busy;
  final void Function(int received) progress;
  final UpdatePlatform _platform;
  ReleaseSource? _source;
  ReleaseChecker? _checker;
  Release? _release;
  Directory? _folder;
  File? _archive;

  bool _disposed = false;
  bool _cancelled = false;
  String? _operation;
  Completer<void>? _finished;
  static const _cancel = UpdateError('更新已取消');
  static const _invalid = UpdateError('更新请求格式错误');
  static const _occupied = UpdateError('正在处理更新，请稍后重试。');

  void _ensureActive() {
    if (_cancelled || _disposed) throw _cancel;
  }

  void _closeSource() {
    _source?.close();
    _source = null;
    _checker = null;
  }

  Future<void> _clear() async {
    _closeSource();
    _release = null;
    _archive = null;
    final folder = _folder;
    _folder = null;
    if (folder == null) return;
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Locked files will be retried by the platform cache's expiry policy.
    }
  }

  void dispose() {
    _disposed = true;
    if (_operation == null) {
      unawaited(_clear());
    } else {
      // Let any owner finish with its files before cleaning the directory.
      _closeSource();
    }
  }

  Future<Object?> invoke(String method, Map<String, dynamic> args) async {
    if (_disposed) throw _cancel;
    if (method != 'saveAccess' && args.isNotEmpty) throw _invalid;
    if (_operation != null) {
      if (method != 'cancelUpdate' || _operation == 'install') throw _occupied;
      _cancelled = true;
      _closeSource();
      await _finished!.future;
      return null;
    }

    _operation = method;
    _finished = Completer<void>();
    _cancelled = false;
    try {
      switch (method) {
        case 'updateAccess':
          final token = await _platform.readAccess();
          _ensureActive();
          return token != null && token.isNotEmpty;
        case 'saveAccess':
          final raw = args['token'];
          if (args.length != 1 || raw is! String) throw _invalid;
          final token = raw.trim();
          if (raw.isNotEmpty && !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(token)) {
            throw const UpdateError('GitHub 访问令牌格式不正确，请检查后重试');
          }
          await _clear();
          _ensureActive();
          await _platform.saveAccess(token);
          return null;
        case 'checkUpdate':
          return await _check();
        case 'download':
          await _download();
          return null;
        case 'cancelUpdate':
          await _clear();
          return null;
        case 'install':
          await _install();
          return null;
        default:
          throw _invalid;
      }
    } catch (error) {
      if (_cancelled || _disposed) throw _cancel;
      if (error is UpdateError) rethrow;
      if (error is MissingPluginException) {
        throw const UpdateError('当前构建不含更新程序，请使用正式发行包。');
      }
      // Platform and network exceptions may expose paths or signed URLs.
      throw UpdateError(switch (method) {
        'updateAccess' || 'saveAccess' => '无法访问更新授权，请检查系统凭据权限。',
        'install' => '安装未完成，请确认应用目录可写，或稍后重试。',
        'download' => '下载失败，请检查网络和可用空间。',
        _ => '检查更新失败，请稍后重试。',
      });
    } finally {
      if (_cancelled || _disposed) await _clear();
      _operation = null;
      _finished!.complete();
      _finished = null;
    }
  }

  Future<Object?> _check() async {
    await _clear();
    _ensureActive();
    final token = await _platform.readAccess();
    _ensureActive();
    if (token == null || token.isEmpty) {
      throw const UpdateError('请先配置 GitHub 只读授权。');
    }
    final source = _source = _platform.source(token);
    try {
      final checker = _checker = _platform.checker(source);
      final offer = await checker.check();
      _ensureActive();
      if (offer == null) return null;
      // The personal iPhone channel only reports versions. Never retain an
      // installable offer or download session after a version-only check.
      if (offer.target != UpdateTarget.iosPersonal) _release = offer;
      return {
        'version': offer.version,
        'build': offer.build,
        'notes': offer.notes,
        'size': offer.size,
        'store': switch (offer.storeLink?.host) {
          'testflight.apple.com' => 'TestFlight',
          'apps.apple.com' => 'App Store',
          _ => null,
        },
      };
    } finally {
      if (_release == null || _release?.target == UpdateTarget.ios) {
        _closeSource();
      }
    }
  }

  Future<void> _download() async {
    final release = _release;
    final checker = _checker;
    if (release == null || checker == null || _archive != null) {
      throw const UpdateError('请先检查可下载的更新。');
    }
    try {
      final dir = _folder = await _platform.createSession();
      _ensureActive();
      _archive = await checker.download(release, dir, (received) {
        if (!_cancelled && !_disposed) progress(received);
      });
      _ensureActive();
      _closeSource();
    } catch (_) {
      await _clear();
      rethrow;
    }
  }

  Future<void> _install() async {
    final release = _release;
    if (release == null ||
        (release.target != UpdateTarget.ios && _archive == null)) {
      throw const UpdateError('请先完成更新检查和下载。');
    }
    if (busy()) throw const UpdateError('正在同步，请稍后再安装。');
    await _platform.install(release, _archive);
    // A successful handoff transfers ownership to the native installer.
    // On failure, keep the verified file for an explicit retry.
    _folder = null;
    _archive = null;
    _release = null;
  }
}
