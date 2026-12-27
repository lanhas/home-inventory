import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/updates/github.dart';

// Only test requests are routed to a loopback server. This exercises the SDK
// HTTP parser, redirects and body streams without credentials or external I/O.
class _LocalClient implements HttpClient {
  _LocalClient(this.origin, this.port, this.requested);
  final HttpClient origin;
  final int port;
  final List<Uri> requested;
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requested.add(url);
    return origin.getUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  void close({bool force = false}) => origin.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isSetter ? null : super.noSuchMethod(invocation);
}

const _asset = '/repos/lanhas/home-inventory/releases/assets/42';
const _cdn =
    'https://release-assets.githubusercontent.com/pkg?signature=private';
const _token = 'dummy_test';

Future<void> _local(
  void Function(HttpRequest) handle,
  Future<void> Function(GitHubReleases, List<Uri>) run,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final requests = <Uri>[];
  final source = GitHubReleases();
  final clients = [HttpClient(), HttpClient(), HttpClient()];
  server.listen((request) async {
    handle(request);
    await request.response.close();
  });
  try {
    await HttpOverrides.runZoned(
      () => run(source, requests),
      createHttpClient: (_) =>
          _LocalClient(clients.removeLast(), server.port, requests),
    );
  } finally {
    source.close();
    for (final client in clients) {
      client.close(force: true);
    }
    await server.close(force: true);
  }
}

File _freshFile() {
  final dir = Directory.systemTemp.createTempSync('jiayou-update-');
  addTearDown(() => dir.delete(recursive: true));
  return File('${dir.path}/asset.zip');
}

Matcher _error(String text) => throwsA(
  isA<UpdateError>().having(
    (e) => e.message,
    'message',
    allOf(
      contains(text),
      isNot(contains(_token)),
      isNot(contains('private')),
      isNot(contains('https://')),
    ),
  ),
);

void main() {
  test('匿名读取正式发布的资产编号，忽略服务器给出的 URL', () async {
    await _local(
      (request) {
        expect(
          request.uri.path,
          '/repos/lanhas/home-inventory/releases/latest',
        );
        expect(request.headers.value('authorization'), isNull);
        expect(request.headers.value('accept'), 'application/vnd.github+json');
        request.response.write(
          jsonEncode({
            'tag_name': 'v0.3.1',
            'draft': false,
            'prerelease': false,
            'assets': [
              {
                'id': 42,
                'name': 'update.json',
                'state': 'uploaded',
                'url': 'https://ignored.invalid',
              },
              {'id': 43, 'name': 'pending', 'state': 'starter'},
            ],
          }),
        );
      },
      (source, urls) async {
        final release = await source.latest();
        expect(release.tag, 'v0.3.1');
        expect(release.assets, {'update.json': 42});
        expect(urls.single.origin, 'https://api.github.com');
      },
    );
  });

  test('拒绝草稿、预发布、重名资产和非 JSON 响应，不显示原始响应', () async {
    const release = {
      'tag_name': 'v0.3.0',
      'draft': false,
      'prerelease': false,
      'assets': [],
    };
    const asset = {'id': 2, 'name': 'update.json', 'state': 'uploaded'};
    for (final data in [
      '$_token private',
      jsonEncode({...release, 'draft': true}),
      jsonEncode({...release, 'prerelease': true}),
      jsonEncode({
        ...release,
        'assets': [asset, asset],
      }),
    ]) {
      await _local(
        (request) {
          request.response.write(data);
        },
        (source, urls) async {
          await expectLater(source.latest(), _error('版本信息不完整'));
          expect(urls, hasLength(1));
        },
      );
    }
    await _local(
      (request) {
        request.response.statusCode = 404;
      },
      (source, urls) async {
        await expectLater(source.latest(), _error('未找到公开的正式版本'));
        expect(urls, hasLength(1));
      },
    );
  });

  test('资产与 302 后的 CDN 都不发送凭据，报告字节进度并保留完整文件', () async {
    final file = _freshFile();
    await _local(
      (request) {
        if (request.uri.path == _asset) {
          expect(request.headers.value('authorization'), isNull);
          expect(request.headers.value('accept'), 'application/octet-stream');
          request.response.statusCode = 302;
          request.response.headers.set('location', _cdn);
        } else {
          expect(request.uri.path, '/pkg');
          expect(request.headers.value('authorization'), isNull);
          request.response.add([1, 2, 3]);
        }
      },
      (source, urls) async {
        final progress = <int>[];
        await source.download(42, file, 3, progress.add);
        expect(await file.readAsBytes(), [1, 2, 3]);
        expect(progress.first, 0);
        expect(progress.last, 3);
        expect(urls.map((u) => u.toString()), [
          'https://api.github.com$_asset',
          _cdn,
        ]);
      },
    );
  });

  test('只允许 GitHub 指定 HTTPS 地址的一次重定向，错误不含临时链接', () async {
    for (final location in [
      'http://release-assets.githubusercontent.com/pkg',
      'https://release-assets.githubusercontent.com.invalid/pkg',
      'https://u@objects.githubusercontent.com/pkg',
      'https://objects.githubusercontent.com:8443/pkg',
      'https://api.github.com/other',
    ]) {
      await _local(
        (request) {
          request.response.statusCode = 302;
          request.response.headers.set('location', '$location?private');
        },
        (source, urls) async {
          await expectLater(source.small(42), _error('地址无效'));
          expect(urls, hasLength(1));
        },
      );
    }
    await _local(
      (request) {
        request.response.statusCode = 302;
        request.response.headers.set('location', _cdn);
      },
      (source, urls) async {
        await expectLater(source.small(42), _error('302'));
        expect(urls, hasLength(2));
      },
    );
  });

  test('临时错误仅重试一次，支持 200 直传和无令牌请求', () async {
    var count = 0;
    await _local(
      (request) {
        expect(request.headers.value('authorization'), isNull);
        if (++count == 1) {
          request.response.statusCode = 503;
        } else {
          request.response.add([7, 8]);
        }
      },
      (source, urls) async {
        expect(await source.small(42), [7, 8]);
        expect(urls, hasLength(2));
      },
    );
  });

  test('拒绝超长、截断和未授权响应，清理临时包', () async {
    final file = _freshFile();
    await _local(
      (request) {
        request.response.add([1, 2, 3]);
      },
      (source, urls) async {
        await expectLater(source.download(42, file, 2, (_) {}), _error('大小限制'));
        expect(file.existsSync(), isFalse);
        await expectLater(
          source.download(42, file, 4, (_) {}),
          _error('下载未完成'),
        );
        expect(file.existsSync(), isFalse);
        expect(urls, hasLength(3));
      },
    );
    await _local(
      (request) {
        request.response.statusCode = 401;
        request.response.write('private $_token');
      },
      (source, urls) async {
        await expectLater(source.latest(), _error('公开版本'));
        expect(urls, hasLength(1));
      },
    );
  });

  test('公开接口限流时提示稍后重试，不请求授权或自动重试', () async {
    for (final code in [403, 429]) {
      await _local(
        (request) {
          expect(request.headers.value('authorization'), isNull);
          request.response.statusCode = code;
        },
        (source, urls) async {
          await expectLater(source.latest(), _error('稍后重试'));
          expect(urls, hasLength(1));
        },
      );
    }
  });

  test('取消清理半成品，目标冲突不覆盖原有文件', () async {
    final file = _freshFile()..writeAsStringSync('existing');
    await _local(
      (request) {
        request.response.add([9]);
      },
      (source, urls) async {
        await expectLater(source.download(42, file, 1, (_) {}), _error('无法写入'));
        expect(file.readAsStringSync(), 'existing');
        file.deleteSync();
        await expectLater(
          source.download(42, file, 1, (n) {
            if (n > 0) source.close();
          }),
          _error('已取消'),
        );
        expect(file.existsSync(), isFalse);
        await expectLater(source.latest(), _error('已取消'));
        expect(urls, hasLength(1));
      },
    );
  });
}
