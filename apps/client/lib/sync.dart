import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'data/store.dart';

typedef Json = Map<String, dynamic>;

/// v1 has an append-only change feed. An audit re-reads the feed and the
/// distinct media files without updating either replica or its cursor.
class InventoryAudit {
  const InventoryAudit(this.records, this.photos, this.seq);
  final int records;
  final int photos;
  final int seq;
}

class SyncFailure implements Exception {
  final String message;
  final int? httpStatus;
  const SyncFailure(this.message, [this.httpStatus]);
  @override
  String toString() => message;
}

/// Apple can reject the first LAN connection before the user has answered
/// the privacy alert. Retry only the credential-free GET, never POST /v1/pair.
/// A slow failure (e.g. the host really is asleep) should not multiply the
/// normal connection timeout by the number of attempts.
Future<void> waitForLocalNetwork(Future<void> Function() checkHealth) async {
  const delays = [500, 1000, 2000, 4000];
  final elapsed = Stopwatch()..start();
  for (var attempt = 0; ; attempt++) {
    try {
      await checkHealth();
      return;
    } on SocketException catch (error) {
      // Darwin EPERM, EACCES, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH.
      // None alone proves permission was denied. Don't retry connection
      // refusals, TLS or application errors while waiting for the privacy UI.
      final code = error.osError?.errorCode;
      if (code != null && !const {1, 13, 50, 51, 64, 65}.contains(code)) {
        rethrow;
      }
      if (attempt >= delays.length ||
          elapsed.elapsedMilliseconds + delays[attempt] > 8500) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: delays[attempt]));
    }
  }
}

/// A successful connection with local changes that need user attention.
class SyncNotice extends SyncFailure {
  const SyncNotice(super.message);
}

class _MissingMedia extends SyncFailure {
  const _MissingMedia() : super('主机尚未收到物品照片', 409);
}

String _requiredText(Json obj, String field) {
  final v = obj[field];
  if (v is! String || v.isEmpty) throw const SyncFailure('主机信息不完整');
  return v;
}

class Target {
  final Uri url;
  final String pin;
  final String family;
  Target._(this.url, this.pin, this.family);
  factory Target.parse(Json data) {
    final url = Uri.parse(_requiredText(data, 'url'));
    final pin = _requiredText(data, 'pin');
    if (url.scheme != 'https' ||
        !url.hasAuthority ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        url.hasQuery ||
        (url.path.isNotEmpty && url.path != '/') ||
        url.port <= 0 ||
        url.port > 65535 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(pin)) {
      throw const SyncFailure('家庭主机地址或指纹格式错误');
    }
    return Target._(url, pin, _requiredText(data, 'family_id'));
  }
}

class Binding {
  final Target target;
  final String device;
  final String token;
  const Binding(this.target, this.device, this.token);
  factory Binding.decode(String json) {
    final data = jsonDecode(json) as Json;
    return Binding(
      Target.parse(data),
      _requiredText(data, 'device_id'),
      _requiredText(data, 'token'),
    );
  }
  String encode() => jsonEncode({
    'url': target.url.toString(),
    'pin': target.pin,
    'family_id': target.family,
    'device_id': device,
    'token': token,
  });
}

// All credentials go only to the endpoint whose exact certificate was supplied
// out-of-band. Do not inherit proxy settings, public roots or HTTP redirects.
class _Channel {
  final Target target;
  final String? token;
  final HttpClient client =
      HttpClient(context: SecurityContext(withTrustedRoots: false))
        ..connectionTimeout = const Duration(seconds: 5)
        ..idleTimeout = const Duration(seconds: 12)
        ..findProxy = (_) => 'DIRECT';
  _Channel(this.target, [this.token]) {
    client.badCertificateCallback = (cert, host, port) {
      final now = DateTime.now();
      return host == target.url.host &&
          port == target.url.port &&
          now.isAfter(cert.startValidity) &&
          now.isBefore(cert.endValidity) &&
          sha256.convert(cert.der).toString() == target.pin;
    };
  }
  void close() => client.close(force: true);

  Future<Uint8List> call(
    String method,
    String path, {
    List<int>? body,
    String? mime,
  }) async {
    final request = await client
        .openUrl(method, target.url.resolve(path))
        .timeout(const Duration(seconds: 8));
    request.followRedirects = false;
    request.headers.set('X-Jiayou-Sync', '2');
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (body != null) {
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        mime ?? 'application/json',
      );
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close().timeout(
      Duration(seconds: mime == null ? 15 : 90),
    );
    final ok = response.statusCode >= 200 && response.statusCode < 300;
    final max = ok && path.startsWith('/v1/media/')
        ? 20 * 1024 * 1024
        : 8 * 1024 * 1024;
    final value = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 25))) {
      if (value.length + chunk.length > max) {
        throw const SyncFailure('主机返回的数据过大');
      }
      value.add(chunk);
    }
    if (!ok) {
      if (response.statusCode == 409) {
        try {
          final error = jsonDecode(utf8.decode(value.takeBytes()));
          if (error is Json && error['error'] == 'media_missing') {
            throw const _MissingMedia();
          }
        } on FormatException {
          // Unknown conflicts are never an instruction to send a photo.
        }
      }
      final message = switch (response.statusCode) {
        401 =>
          token == null
              ? '已连到主机，但配对码已失效或已使用。请在主机为本设备生成新码，10 分钟内使用。'
              : '设备授权失效，请在主机核对授权',
        409 => '主机记录存在冲突，本机内容已保留',
        426 => '请更新「家有」客户端后再同步',
        413 => '图片过大，请选择 20 MB 以内的照片',
        400 || 415 => '主机不支持此记录或图片格式',
        404 => '家庭主机缺少所需资源',
        _ => '主机请求失败（HTTP ${response.statusCode}）',
      };
      throw SyncFailure(message, response.statusCode);
    }
    return value.takeBytes();
  }

  Future<Json> json(String path, [Json? data]) async {
    final bytes = await call(
      data == null ? 'GET' : 'POST',
      path,
      body: data == null ? null : utf8.encode(jsonEncode(data)),
    );
    return jsonDecode(utf8.decode(bytes)) as Json;
  }
}

class HouseholdSync {
  final ItemStore store;
  HouseholdSync(this.store);

  Future<InventoryAudit> audit(Binding binding) async {
    final channel = _Channel(binding.target, binding.token);
    try {
      final family = binding.target.family;
      final epoch = store.epoch;
      bool sameHome(Json data) =>
          epoch != null &&
          family == store.familyId &&
          data['family_id'] == family &&
          data['epoch'] == epoch;
      final status = await channel.json('/v1/sync/status');
      if (!sameHome(status)) {
        throw const SyncFailure('尚未完成同一家庭的同步，请先核对主机并同步');
      }
      if (store.hasConflicts) throw const SyncFailure('请先在物品详情中核对两个版本');
      final head = status['latest_seq'];
      if (head is! int ||
          head < 0 ||
          head != store.cursor ||
          store.pending().isNotEmpty) {
        throw const SyncFailure('本机与主机的同步进度不同，请先点「立即同步」再核对');
      }
      final local = {for (final item in store.list()) item.id: item};
      final latest = <String, ({int revision, Json item})>{};
      final media = <String>{};
      final count = local.length;
      var after = 0;
      // Even an empty replica needs an authenticated read of the change feed.
      while (true) {
        final page = await channel.json(
          '/v1/sync/changes?after=$after&limit=100',
        );
        if (!sameHome(page)) throw const SyncFailure('核对时主机身份发生变化');
        final changes = (page['changes'] as List).cast<Json>();
        for (final change in changes) {
          final seq = change['seq'];
          if (seq is! int || seq <= after || seq > head) {
            throw const SyncFailure('核对时主机记录有变化，请同步后重试');
          }
          final remote = change['item'] as Json;
          final id = _requiredText(remote, 'id');
          final revision = change['revision'];
          final previous = latest[id];
          if (revision is! int ||
              revision != (previous?.revision ?? 0) + 1 ||
              (previous != null &&
                  previous.item['created_at'] != remote['created_at'])) {
            throw const SyncFailure('物品的变更记录不连续，请检查家庭主机');
          }
          latest[id] = (revision: revision, item: remote);
          after = seq;
        }
        if (page['next_seq'] != after ||
            (page['has_more'] == true && changes.isEmpty)) {
          throw const SyncFailure('主机返回的核对进度异常');
        }
        if (page['has_more'] != true) break;
      }
      // Compare only the current snapshot. Historical versions and removed
      // photos are not extra household items or current covers.
      for (final entry in latest.entries) {
        final item = local.remove(entry.key);
        final remote = entry.value.item;
        if (item == null ||
            item.revision != entry.value.revision ||
            item.toJson().entries.any(
              (e) =>
                  !remote.containsKey(e.key) ||
                  jsonEncode(remote[e.key]) != jsonEncode(e.value),
            )) {
          throw const SyncFailure('本机和主机物品明细不一致，请保留本机数据并检查');
        }
        final hash = item.photoHash;
        if (hash.isEmpty || !media.add(hash)) continue;
        final file = File(store.mediaPath(hash));
        if (!await file.exists() ||
            (await sha256.bind(file.openRead()).first).toString() != hash) {
          throw const SyncFailure('本机图片缺失或损坏，请保留主机原图');
        }
        final bytes = await channel.call('GET', '/v1/media/$hash');
        if (sha256.convert(bytes).toString() != hash) {
          throw const SyncFailure('家庭主机的图片与记录不一致，请检查主机备份');
        }
      }
      final end = await channel.json('/v1/sync/status');
      if (!sameHome(end) ||
          end['latest_seq'] != head ||
          store.cursor != head ||
          store.hasConflicts ||
          store.pending().isNotEmpty) {
        throw const SyncFailure('核对期间有新改动，请同步后重新核对');
      }
      if (after != head || local.isNotEmpty) {
        throw const SyncFailure('两端的记录数量或同步位置不同，请保留数据并检查');
      }
      return InventoryAudit(count, media.length, after);
    } finally {
      channel.close();
    }
  }

  /// Test the same transport as pairing without reading a device credential,
  /// sending an invitation or opening the local inventory.
  static Future<void> checkHealth(Uri endpoint, String pin) async {
    final target = Target.parse({
      'url': endpoint.toString(),
      'pin': pin,
      'family_id': 'unpaired',
    });
    final channel = _Channel(target);
    try {
      final result = await channel.json('/v1/health');
      if (result['ok'] != true) throw const SyncFailure('主机健康检查未通过');
    } finally {
      channel.close();
    }
  }

  Future<Binding> pair(String code, String name, {Binding? existing}) async {
    const bad = SyncFailure('请输入主机生成的完整配对码');
    final cleaned = code.replaceAll(RegExp(r'\s+'), '');
    if (!cleaned.startsWith('jia1.') || cleaned.length > 8192) throw bad;
    final Json info;
    final Target target;
    try {
      info =
          jsonDecode(
                utf8.decode(
                  base64Url.decode(base64Url.normalize(cleaned.substring(5))),
                ),
              )
              as Json;
      target = Target.parse(info);
    } catch (_) {
      throw bad;
    }
    if (store.familyId != null && target.family != store.familyId) {
      throw const SyncFailure('本机已绑定其他家庭，未发送数据');
    }
    if (existing != null) {
      if (existing.target.family != target.family ||
          existing.target.pin != target.pin) {
        throw const SyncFailure('主机身份已改变，不能混入其他家庭的数据');
      }
      // Changing an address must preserve ownership of unacknowledged writes.
      final probe = _Channel(target, existing.token);
      try {
        final status = await probe.json('/v1/sync/status');
        if (status['family_id'] != target.family) {
          throw const SyncFailure('家庭身份不符');
        }
        return Binding(target, existing.device, existing.token);
      } finally {
        probe.close();
      }
    }
    final invite = _requiredText(info, 'invite');
    if (Platform.isMacOS || Platform.isIOS) {
      await waitForLocalNetwork(() => checkHealth(target.url, target.pin));
    }
    final channel = _Channel(target);
    try {
      final credentials = await channel.json('/v1/pair', {
        'invite': invite,
        'device_name': name,
      });
      if (credentials['family_id'] != target.family) {
        throw const SyncFailure('家庭身份不匹配');
      }
      return Binding(
        target,
        _requiredText(credentials, 'device_id'),
        _requiredText(credentials, 'token'),
      );
    } finally {
      channel.close();
    }
  }

  Future<void> run(Binding binding) async {
    final channel = _Channel(binding.target, binding.token);
    try {
      final status = await channel.json('/v1/sync/status');
      final epoch = _requiredText(status, 'epoch');
      final family = binding.target.family;
      if (status['family_id'] != family ||
          store.familyId != null && store.familyId != family ||
          store.epoch != null && store.epoch != epoch ||
          (status['latest_seq'] as int) < store.cursor) {
        throw const SyncFailure('家庭或主机数据版本改变，请核对备份。本机数据已保留');
      }
      store.bind(family, epoch);
      Object? blocked;
      final skip = <String>{};
      // Never send a later edit from a rejected chain. Its base_rev could
      // match the winning device by coincidence, overwriting its changes.
      for (final entry in store.pending()) {
        final item = entry.item;
        if (skip.contains(item.id)) continue;
        if (entry.baseRev > 0 && status['supports_edits'] != true) {
          skip.add(item.id);
          blocked ??= const SyncNotice('修改已存在本机，请升级家庭主机');
          continue;
        }
        try {
          Future<Json> post() => channel.json('/v1/sync/operations', {
            'family_id': family,
            'epoch': epoch,
            'op_id': entry.opId,
            'base_rev': entry.baseRev,
            'item': item.toJson(),
          });
          Future<void> putPhoto() async {
            final bytes = await File(
              store.mediaPath(item.photoHash),
            ).readAsBytes();
            if (sha256.convert(bytes).toString() != item.photoHash) {
              throw const SyncFailure('本机照片校验失败，记录仍在本机');
            }
            await channel.call(
              'PUT',
              '/v1/media/${item.photoHash}',
              body: bytes,
              mime: imageContentType(bytes),
            );
          }

          // New items use the v1 photo-first protocol. A move or rename
          // normally reuses a photo the hub already has.
          late final Json receipt;
          if (entry.baseRev == 0 || item.photoHash.isEmpty) {
            if (item.photoHash.isNotEmpty) await putPhoto();
            receipt = await post();
          } else {
            try {
              receipt = await post();
            } on _MissingMedia {
              await putPhoto();
              receipt = await post();
            }
          }
          if (receipt['op_id'] != entry.opId ||
              receipt['revision'] != entry.baseRev + 1 ||
              receipt['seq'] is! int) {
            throw const SyncFailure('主机没有确认此记录，稍后重试');
          }
          store.acknowledge(entry.opId);
        } on SyncFailure catch (e) {
          if (e.httpStatus == 401) rethrow;
          skip.add(item.id);
          blocked ??= e;
        } on FileSystemException {
          skip.add(item.id);
          blocked ??= const SyncFailure('本机照片读取失败，记录仍在本机');
        }
      }
      while (true) {
        final previous = store.cursor;
        final page = await channel.json(
          '/v1/sync/changes?after=$previous&limit=100',
        );
        if (page['family_id'] != family || page['epoch'] != epoch) {
          throw const SyncFailure('同步时主机数据版本改变');
        }
        final changes = (page['changes'] as List).cast<Json>();
        final next = page['next_seq'] as int;
        if (page['has_more'] == true && next <= previous) {
          throw const SyncFailure('主机游标异常');
        }
        for (final change in changes) {
          final hash = (change['item'] as Json)['photo_hash'] as String;
          if (hash.isEmpty) continue;
          if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
            throw const SyncFailure('照片标识不正确');
          }
          final local = File(store.mediaPath(hash));
          if (await local.exists() &&
              (await sha256.bind(local.openRead()).first).toString() == hash) {
            continue;
          }
          await store.saveMedia(
            hash,
            await channel.call('GET', '/v1/media/$hash'),
          );
        }
        store.applyPage(changes, next);
        if (page['has_more'] != true) break;
      }
      if (store.hasConflicts) throw const SyncNotice('有物品需核对，请打开详情');
      if (blocked != null) throw blocked;
    } finally {
      channel.close();
    }
  }
}
