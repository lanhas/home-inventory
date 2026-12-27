// Exercise the shipped updater against a directory of actual Release assets.
// --public uses the production unauthenticated GitHub source. No app launch,
// inventory, credential access or operating-system installation.
import 'dart:convert';
import 'dart:io';

import 'package:home_inventory/updates/config.dart';
import 'package:home_inventory/updates/github.dart';
import 'package:home_inventory/updates/release.dart';

class _Files implements ReleaseSource {
  _Files(this.root, this.tag);
  final Directory root;
  final String tag;
  static const names = [
    'jiayou-update.json',
    'jiayou-update.json.sig',
    'jiayou-macos-arm64.zip',
    'jiayou-windows-x64.zip',
  ];
  File file(int id) => File.fromUri(root.uri.resolve(names[id - 1]));
  @override
  Future<ReleaseInfo> latest() async => ReleaseInfo(tag, {
    for (final (index, name) in names.indexed) name: index + 1,
  });
  @override
  Future<List<int>> small(int assetId) => file(assetId).readAsBytes();
  @override
  Future<void> download(
    int assetId,
    File destination,
    int expectedBytes,
    void Function(int received) onProgress,
  ) async {
    await file(assetId).copy(destination.path);
    onProgress(await destination.length());
  }

  @override
  void close() {}
}

Future<void> main(List<String> args) async {
  final live = args.length == 1 && args.first == '--public';
  final ReleaseSource source = live
      ? GitHubReleases()
      : _Files(Directory(args.first).absolute, 'v$appVersion');
  try {
    await verify(source, live: live);
  } finally {
    source.close();
  }
}

Future<void> verify(ReleaseSource source, {required bool live}) async {
  final info = await source.latest();
  if (info.tag != 'v$appVersion') {
    throw StateError('Expected v$appVersion, received ${info.tag}');
  }
  if (live) {
    stdout.writeln(
      'PASS anonymous latest ${info.tag} (${info.assets.length} assets)',
    );
  }

  for (final target in [UpdateTarget.mac, UpdateTarget.windows]) {
    if (await ReleaseChecker(source, target).check() != null) {
      throw StateError('Reoffered the current version');
    }
    final checker = ReleaseChecker(
      source,
      target,
      currentVersion: '0.0.0',
      currentBuild: 0,
    );
    final package = await checker.check();
    if (package == null ||
        package.version != appVersion ||
        package.build != appBuild) {
      throw StateError('Expected $appVersion+$appBuild');
    }
    final temp = await Directory.systemTemp.createTemp('jiayou-check-');
    try {
      var count = 0;
      final zip = await checker.download(package, temp, (n) => count = n);
      if (count != package.size ||
          zip.uri.pathSegments.last != target.archive) {
        throw StateError('Incorrect asset');
      }
      stdout.writeln(
        'PASS ${target.name} authenticated ${package.version} ($count bytes), same version skipped',
      );
    } finally {
      await temp.delete(recursive: true);
    }
  }
  final body = jsonDecode(
    utf8.decode(await source.small(info.assets['jiayou-update.json']!)),
  );
  if (live) {
    final personal = await ReleaseChecker(
      source,
      UpdateTarget.iosPersonal,
      currentVersion: '0.0.0',
      currentBuild: 0,
    ).check();
    if (personal?.version != appVersion || personal?.build != appBuild) {
      throw StateError('Personal iPhone update check failed');
    }
    stdout.writeln('PASS iPhone personal channel checked the signed version');
  }
  if (body['ios_url'] != null) {
    final result = await ReleaseChecker(
      source,
      UpdateTarget.ios,
      currentVersion: '0.0.0',
      currentBuild: 0,
    ).check();
    if (result?.storeLink == null) {
      throw StateError('Missing iOS distribution link');
    }
    stdout.writeln('PASS iOS store handoff URL');
  }
}
