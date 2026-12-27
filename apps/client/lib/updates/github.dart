import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

abstract interface class ReleaseSource {
  Future<ReleaseInfo> latest();
  Future<List<int>> small(int assetId);
  Future<void> download(
    int assetId,
    File destination,
    int expectedBytes,
    void Function(int received) onProgress,
  );
  void close();
}

class ReleaseInfo {
  const ReleaseInfo(this.tag, this.assets);
  final String tag;
  final Map<String, int> assets;
}

class UpdateError implements Exception {
  const UpdateError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Release metadata supplies integer asset IDs only. Requests containing a
/// credential are constructed locally and never follow HTTP redirects.
class GitHubReleases implements ReleaseSource {
  GitHubReleases(String token) : _token = token.trim();

  static const _repo = '/repos/lanhas/home-inventory/releases';
  static const _cdn = {
    'release-assets.githubusercontent.com',
    'objects.githubusercontent.com',
  };
  static const _timeout = Duration(seconds: 25);
  static const _cancelled = UpdateError('更新已取消');
  static const _badRelease = UpdateError('版本信息不完整，请稍后重试');
  final String _token;
  final _clients = <HttpClient>{};
  bool _closed = false;

  @override
  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
  }

  void _checkOpen() {
    if (_closed) throw _cancelled;
  }

  @override
  Future<ReleaseInfo> latest() async {
    final bytes = await _bytes(null, 2 * 1024 * 1024);
    try {
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is! Map || raw['draft'] != false || raw['prerelease'] != false) {
        throw _badRelease;
      }
      final tag = raw['tag_name'];
      final assets = raw['assets'];
      if (tag is! String ||
          tag.isEmpty ||
          tag.length > 100 ||
          assets is! List) {
        throw _badRelease;
      }
      final ids = <String, int>{};
      for (final item in assets) {
        if (item is! Map || item['state'] != 'uploaded') continue;
        final name = item['name'];
        final id = item['id'];
        if (name is! String ||
            name.isEmpty ||
            id is! int ||
            id <= 0 ||
            ids.containsKey(name)) {
          throw _badRelease;
        }
        ids[name] = id;
      }
      return ReleaseInfo(tag, Map.unmodifiable(ids));
    } on FormatException {
      throw _badRelease;
    }
  }

  @override
  Future<List<int>> small(int assetId) => _bytes(assetId, 512 * 1024);

  Future<List<int>> _bytes(int? assetId, int limit) =>
      _get(assetId, limit, (body) async {
        final buffer = BytesBuilder(copy: false);
        await for (final bytes in body) {
          buffer.add(bytes);
        }
        return buffer.takeBytes();
      });

  @override
  Future<void> download(
    int assetId,
    File destination,
    int expectedBytes,
    void Function(int received) onProgress,
  ) async {
    if (expectedBytes < 1 || expectedBytes > 512 * 1024 * 1024) {
      throw const UpdateError('更新包大小异常');
    }
    var created = false;
    var complete = false;
    try {
      _checkOpen();
      await destination.create(exclusive: true);
      created = true;
      await _get(assetId, expectedBytes, (body) async {
        final output = await destination.open(mode: FileMode.write);
        try {
          var received = 0;
          onProgress(0);
          await for (final bytes in body) {
            await output.writeFrom(bytes);
            received += bytes.length;
            onProgress(received);
          }
          if (received != expectedBytes) {
            throw const HttpException('Incomplete download');
          }
          await output.flush();
        } finally {
          await output.close();
        }
      });
      complete = true;
    } on FileSystemException {
      throw const UpdateError('无法写入更新包，请检查本机存储空间或权限');
    } finally {
      if (created && !complete) {
        try {
          await destination.delete();
        } on FileSystemException {
          // This caller owns the temporary directory and can retry cleanup.
        }
      }
    }
  }

  Future<T> _get<T>(
    int? assetId,
    int limit,
    Future<T> Function(Stream<List<int>>) consume,
  ) async {
    if (assetId != null && assetId <= 0) throw _badRelease;
    if (_token.isNotEmpty && !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(_token)) {
      throw const UpdateError('GitHub 访问令牌格式不正确，请检查后重试');
    }
    for (var attempt = 0; ; attempt++) {
      _checkOpen();
      final client = HttpClient()
        ..userAgent = 'Jiayou-Update'
        ..connectionTimeout = const Duration(seconds: 12)
        ..autoUncompress = false;
      _clients.add(client);
      try {
        final response = await _request(client, assetId);
        _checkOpen();
        final result = await consume(_bounded(response, limit));
        _checkOpen();
        return result;
      } on Exception catch (error) {
        _checkOpen();
        if (error is UpdateError || error is FileSystemException) rethrow;
        if (error is TlsException) {
          throw const UpdateError('无法验证更新服务器的安全连接，请检查网络和系统时间');
        }
        final retry =
            error is TimeoutException ||
            error is HttpException ||
            error is SocketException;
        if (!retry || attempt != 0) {
          // HttpException and FormatException can contain private CDN links.
          throw const UpdateError('下载未完成，请检查网络后重试');
        }
      } finally {
        _clients.remove(client);
        client.close(force: true);
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }

  Future<HttpClientResponse> _request(HttpClient client, int? assetId) async {
    final route = assetId == null ? 'latest' : 'assets/$assetId';
    final api = Uri.https('api.github.com', '$_repo/$route');
    final request = await client.getUrl(api).timeout(_timeout);
    _checkOpen();
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    request.headers.set(
      HttpHeaders.acceptHeader,
      assetId == null
          ? 'application/vnd.github+json'
          : 'application/octet-stream',
    );
    if (_token.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    }
    var response = await request.close().timeout(_timeout);
    if (response.statusCode == 302 && assetId != null) {
      final location = Uri.tryParse(
        response.headers.value(HttpHeaders.locationHeader) ?? '',
      );
      if (location == null ||
          !location.isScheme('https') ||
          location.port != 443 ||
          location.userInfo.isNotEmpty ||
          !_cdn.contains(location.host) ||
          location.hasFragment) {
        throw const UpdateError('更新文件的下载地址无效');
      }
      await response.listen(null).cancel().timeout(_timeout);
      _checkOpen();
      final cdn = await client.getUrl(location).timeout(_timeout);
      cdn.followRedirects = false;
      cdn.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      _checkOpen();
      response = await cdn.close().timeout(_timeout);
    }
    final code = response.statusCode;
    if (code == 200) return response;
    if (code == 408 || code >= 500) throw const HttpException('Try again');
    throw UpdateError(switch (code) {
      401 => 'GitHub 授权已失效，请更新访问令牌',
      403 || 429 => 'GitHub 暂时限制访问，请检查仓库读取权限或稍后重试',
      404 when assetId == null => '未找到正式发布版本，或尚未获得私有仓库的读取权限',
      404 => '更新文件不存在，请重新检查更新',
      _ => '无法获取更新（HTTP $code）',
    });
  }

  Stream<List<int>> _bounded(HttpClientResponse response, int limit) async* {
    const tooLarge = UpdateError('更新数据超过大小限制');
    if (response.contentLength > limit) throw tooLarge;
    var total = 0;
    final clock = Stopwatch()..start();
    await for (final bytes in response.timeout(_timeout)) {
      _checkOpen();
      if (clock.elapsed > const Duration(minutes: 15)) {
        throw const UpdateError('下载超时，请稍后重试');
      }
      total += bytes.length;
      if (total > limit) throw tooLarge;
      yield bytes;
    }
    if (response.contentLength >= 0 && total != response.contentLength) {
      throw const HttpException('Incomplete response');
    }
  }
}
