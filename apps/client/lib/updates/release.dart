import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:pub_semver/pub_semver.dart';

import 'config.dart';
import 'github.dart';

enum UpdateTarget {
  mac('jiayou-macos-arm64.zip'),
  windows('jiayou-windows-x64.zip'),
  ios(''),
  iosPersonal('');

  const UpdateTarget(this.archive);
  final String archive;
}

class Release {
  const Release({
    required this.version,
    required this.build,
    required this.notes,
    required this.target,
    this.assetId = 0,
    this.size = 0,
    this.hash = '',
    this.signature = '',
    this.storeLink,
  });
  final String version;
  final int build;
  final String notes;
  final UpdateTarget target;
  final int assetId;
  final int size;
  final String hash;
  final String signature;
  final Uri? storeLink;
}

/// Only the GitHub asset IDs come from the transport. Version, build, display
/// text, Apple links and every package digest must come from a signed manifest.
class ReleaseChecker {
  ReleaseChecker(
    this.source,
    this.target, {
    this.publicKey = updatePublicKey,
    this.currentVersion = appVersion,
    this.currentBuild = appBuild,
  });
  final ReleaseSource source;
  final UpdateTarget target;
  final String publicKey;
  final String currentVersion;
  final int currentBuild;

  static const _broken = UpdateError('发布信息不完整，请联系发布者检查签名清单。');
  static const _untrusted = UpdateError('更新签名验证失败，已停止更新。');

  Future<Release?> check() async {
    final info = await source.latest();
    int asset(String name) => info.assets[name] ?? (throw _broken);
    final manifest = await source.small(asset('jiayou-update.json'));
    final sig = await source.small(asset('jiayou-update.json.sig'));
    try {
      final bytes = base64Decode(ascii.decode(sig).trim());
      if (bytes.length != 64 ||
          !await Ed25519().verify(
            manifest,
            signature: Signature(
              bytes,
              publicKey: SimplePublicKey(
                base64Decode(publicKey),
                type: KeyPairType.ed25519,
              ),
            ),
          )) {
        throw _untrusted;
      }
    } catch (_) {
      throw _untrusted;
    }

    try {
      final data = jsonDecode(utf8.decode(manifest)) as Map<String, dynamic>;
      final v = data['version'] as String;
      final build = data['build'] as int;
      final notes = data['notes'] as String;
      if (data['schema'] != 1 ||
          data['app'] != 'app.jiayou.homeInventory' ||
          !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(v) ||
          'v$v' != info.tag ||
          build < 1 ||
          build > 2147483647 ||
          notes.length > 4000) {
        throw _broken;
      }
      final compare = Version.parse(v).compareTo(Version.parse(currentVersion));
      if (compare <= 0) return null;
      if (build <= currentBuild) {
        throw const UpdateError('发布版本的构建号过旧，已停止安装。');
      }
      // Personal installs use a Mac to rebuild and sign. Only the verified
      // version and notes are relevant, even if an Apple link also exists.
      if (target == UpdateTarget.iosPersonal) {
        return Release(version: v, build: build, notes: notes, target: target);
      }
      if (target == UpdateTarget.ios) {
        final link = data['ios_url'];
        if (link is! String || link.isEmpty) {
          throw const UpdateError('新版暂未在 iPhone 上发布，请稍后再试。');
        }
        final uri = Uri.parse(link);
        if (uri.scheme != 'https' ||
            uri.userInfo.isNotEmpty ||
            uri.hasPort ||
            !((uri.host == 'testflight.apple.com' &&
                    RegExp(r'^/join/[A-Za-z0-9]+/?$').hasMatch(uri.path)) ||
                (uri.host == 'apps.apple.com' &&
                    RegExp(r'/id\d+$').hasMatch(uri.path)))) {
          throw _broken;
        }
        return Release(
          version: v,
          build: build,
          notes: notes,
          target: target,
          storeLink: uri,
        );
      }
      final name = target.archive;
      final row = (data['assets'] as Map)[name];
      if (row == null) throw const UpdateError('新版暂未提供适用于本机的安装包。');
      final size = row['size'] as int;
      final hash = row['sha256'] as String;
      final signature = row['signature'] as String;
      if (size <= 0 ||
          size > 512 * 1024 * 1024 ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
          base64Decode(signature).length != 64) {
        throw _broken;
      }
      return Release(
        version: v,
        build: build,
        notes: notes,
        target: target,
        assetId: asset(name),
        size: size,
        hash: hash,
        signature: signature,
      );
    } on UpdateError {
      rethrow;
    } catch (_) {
      throw _broken;
    }
  }

  static Future<void> verify(File file, Release release) async {
    if (await file.length() != release.size ||
        (await sha256.bind(file.openRead()).first).toString() != release.hash) {
      throw const UpdateError('下载的安装包与发布签名不符，已停止安装。');
    }
  }

  Future<File> download(
    Release release,
    Directory session,
    void Function(int) onProgress,
  ) async {
    if (target != release.target || target.archive.isEmpty) throw _broken;
    final file = File.fromUri(session.uri.resolve(target.archive));
    if (await file.exists()) throw const UpdateError('下载目录有重名文件，请重试。');
    await source.download(release.assetId, file, release.size, onProgress);
    try {
      await verify(file, release);
      return file;
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }
}
