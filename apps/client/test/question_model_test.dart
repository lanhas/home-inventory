import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/question_model.dart';

const _storage = FlutterSecureStorage();
const _key = 'sk-dummy-private';
const _base = 'https://model.invalid/v1';
const _config = {'baseUrl': _base, 'model': 'local:8b', 'enabled': true};
const _otherSecrets = {
  'home_inventory_binding_v1': 'private-household',
  'jiayou_github_releases_v1': 'private-github',
};
const _empty = {'baseUrl': '', 'model': '', 'enabled': false, 'hasKey': false};

Matcher _error([String text = '']) => throwsA(
  isA<FormatException>().having(
    (e) => e.toString(),
    'safe message',
    allOf(contains(text), isNot(contains('private')), isNot(contains('://'))),
  ),
);

// Exercise the SDK HTTP parser, redirects and streamed bodies against loopback.
// No URL entered in a test is ever resolved or contacted.
class _LocalClient implements HttpClient {
  _LocalClient(this.port, this.requests);
  final int port;
  final List<Uri> requests;
  final _http = HttpClient()..findProxy = (_) => 'DIRECT';
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    requests.add(url);
    return _http.postUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  set userAgent(String? value) => _http.userAgent = value;

  @override
  void close({bool force = false}) => _http.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isSetter ? null : super.noSuchMethod(invocation);
}

class _SlowClient implements HttpClient {
  bool closed = false;
  @override
  Future<HttpClientRequest> postUrl(Uri url) =>
      Completer<HttpClientRequest>().future;
  @override
  void close({bool force = false}) => closed = force;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isSetter ? null : super.noSuchMethod(invocation);
}

String _reply(
  Object? content, {
  String finish = 'stop',
  Map<String, dynamic>? extra,
}) => jsonEncode({
  'choices': [
    {
      'finish_reason': finish,
      'message': {'role': 'assistant', 'content': content, ...?extra},
    },
  ],
});

Future<QueryModel> _local(
  void Function(HttpRequest request, Map<String, dynamic> body) respond, {
  List<Uri>? requests,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final body = await utf8.decoder.bind(request).join();
    respond(
      request,
      body.isEmpty ? {} : jsonDecode(body) as Map<String, dynamic>,
    );
    await request.response.close();
  });
  return QueryModel(
    _storage,
    createClient: () => _LocalClient(server.port, requests ?? []),
  );
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({..._otherSecrets}));

  test('默认关闭，重新打开只读取公开设置，明确清空密钥与删除配置相互独立', () async {
    final model = QueryModel(_storage);
    expect(await model.settings(), _empty);
    expect(await model.save({..._config, 'key': _key}), {
      ..._config,
      'hasKey': true,
    });
    final reopened = QueryModel(_storage);
    expect(await reopened.settings(), {..._config, 'hasKey': true});
    expect(
      await reopened.save({
        ..._config,
        'baseUrl': 'https://MODEL.invalid:443/v1/chat/completions/',
        'model': 'other',
        'key': null,
        'enabled': false,
      }),
      {..._config, 'model': 'other', 'hasKey': true, 'enabled': false},
    );
    expect(await model.save(_config), {..._config, 'hasKey': true});
    expect(await model.save({..._config, 'key': ''}), {
      ..._config,
      'hasKey': false,
    });
    expect((await _storage.readAll()).values.join(), isNot(contains(_key)));
    await model.clear();
    expect(await reopened.settings(), _empty);
    expect(await _storage.readAll(), _otherSecrets);
  });

  test('更换路径、主机或端口均不复用旧密钥，切回时也不会恢复已移除的密钥', () async {
    final model = QueryModel(_storage);
    for (final url in [
      'https://model.invalid/v2',
      'https://other.invalid/v1',
      'https://model.invalid:8443/v1',
      'http://127.0.0.1:1234/v1',
    ]) {
      await model.save({..._config, 'key': _key});
      final changed = await model.save({..._config, 'baseUrl': url});
      expect(changed['hasKey'], false);
      expect((await model.save(_config))['hasKey'], false);
    }
  });

  test('仅允许 HTTPS 或无密钥的回环和私有 IPv4 地址，拒绝含凭证或参数的地址', () async {
    final model = QueryModel(_storage);
    for (final host in [
      'localhost',
      '127.1.2.3',
      '[::1]',
      '10.1.2.3',
      '172.16.1.1',
      '172.31.1.1',
      '192.168.1.1',
    ]) {
      final config = {..._config, 'baseUrl': 'http://$host:11434/v1/'};
      expect((await model.save(config))['baseUrl'], 'http://$host:11434/v1');
      await expectLater(model.save({...config, 'key': _key}), _error('HTTPS'));
    }
    for (final bad in [
      'http://example.invalid',
      'http://localhost.invalid',
      'http://172.15.1.1',
      'http://172.32.0.0',
      'http://192.169.1.2',
      'http://[fd00::1]',
      'http://169.254.1.1',
      'http://127.0.0.1.example.invalid',
      'http://0.0.0.0',
      'ftp://localhost',
      'https://',
      'https://host:65536',
      'https://host:0',
      'https://a b.invalid',
      'https://@example.invalid',
      'https://user:private@example.invalid',
      'https://host?v=private',
      'https://host#private',
      'https://host?',
      'https://host#',
      'https://host/${'a' * 1025}',
      'https://host/${'中' * 400}',
      'https://host/chat/completions/chat/completions',
    ]) {
      await expectLater(
        model.save({..._config, 'baseUrl': bad}),
        _error(),
        reason: bad,
      );
    }
    for (final invalid in [
      {'model': ''},
      {'model': 'a' * 161},
      {'enabled': 1},
      {'key': 123},
      {'key': 'sk private'},
      {'key': 'a' * 1025},
      {'key': 'private\r\nX: test'},
    ]) {
      await expectLater(model.save({..._config, ...invalid}), _error());
    }
  });

  test('测试只发送固定提示，未启用时也能验证草稿，不修改原设置或泄露凭据到新地址', () async {
    final requests = <Uri>[];
    final headers = <String?>[];
    final messages = <Object?>[];
    final model = await _local((r, body) {
      headers.add(r.headers.value('authorization'));
      messages.add(body['messages']);
      r.response.write(_reply('OK'));
    }, requests: requests);
    final saved = await model.save({..._config, 'key': _key, 'enabled': false});
    await model.test({..._config, 'enabled': false});
    await model.test({
      ..._config,
      'baseUrl': 'https://other.invalid/v2/chat/completions',
      'key': null,
    });
    await model.test({..._config, 'key': 'trial-key'});
    expect(headers, ['Bearer $_key', null, 'Bearer trial-key']);
    expect(requests.map((uri) => uri.toString()), [
      '$_base/chat/completions',
      'https://other.invalid/v2/chat/completions',
      '$_base/chat/completions',
    ]);
    expect(messages[0], messages[1]);
    expect(messages[0], messages[2]);
    expect(jsonEncode(messages), isNot(contains('private')));
    expect(await model.settings(), saved);
  });

  test('一次请求只有固定指令和当前问题，无历史、家庭信息或工具', () async {
    final bodies = <Map<String, dynamic>>[];
    final model = await _local((r, body) {
      expect(r.method, 'POST');
      expect(r.uri.path, '/v1/chat/completions');
      expect(r.headers.contentType?.mimeType, 'application/json');
      expect(r.headers.value('authorization'), 'Bearer $_key');
      expect(r.headers.value('user-agent'), isNull);
      bodies.add(body);
      r.response.add(utf8.encode(_reply(' 围巾 位置 ')));
    });
    await model.save({..._config, 'key': _key});
    for (final question in ['上次的鞋子呢？', '格纹围巾放哪儿了？']) {
      expect(await model.interpret(question), '围巾 位置');
      final body = bodies.last;
      expect(
        body.keys,
        unorderedEquals(['model', 'stream', 'max_tokens', 'messages']),
      );
      expect(body['model'], _config['model']);
      expect(body['stream'], false);
      expect(body['max_tokens'], lessThanOrEqualTo(256));
      expect(jsonEncode(body), isNot(contains('private')));
      final messages = body['messages'] as List;
      expect(messages, hasLength(2));
      expect(messages.first['role'], 'system');
      expect(messages.last, {'role': 'user', 'content': question});
    }
    expect(bodies.first['messages'][0], bodies.last['messages'][0]);
    expect(jsonEncode(bodies.last), isNot(contains('鞋子')));
  });

  test('未配置、关闭、问题为空或过长均不创建连接，损坏配置不暴露内容', () async {
    var attempts = 0;
    final model = QueryModel(
      _storage,
      createClient: () {
        attempts++;
        throw StateError('private');
      },
    );
    await expectLater(model.interpret('围巾'), _error('启用'));
    await model.save({..._config, 'enabled': false});
    await expectLater(model.interpret('围巾'), _error('启用'));
    await model.save(_config);
    for (final invalid in ['', ' \t', 'a' * 513, 'a\nb']) {
      await expectLater(model.interpret(invalid), _error());
    }
    final values = await _storage.readAll();
    final record = values.keys.singleWhere(
      (k) => !_otherSecrets.containsKey(k),
    );
    await _storage.write(key: record, value: 'private $_key');
    await expectLater(model.settings(), _error('读取'));
    await expectLater(model.interpret('围巾'), _error('读取'));
    expect(attempts, 0);
    await model.clear();
    expect(await model.settings(), _empty);
  });

  test('拒绝跳转、非成功状态、无效测试回复，错误不包含响应或服务地址', () async {
    var code = 303;
    var count = 0;
    final model = await _local((r, body) {
      count++;
      r.response.statusCode = code;
      if (code == 303) r.response.headers.set('location', '/private');
      r.response.write(_reply('private $_key'));
    });
    await expectLater(model.test(_config), _error('跳转'));
    expect(count, 1);
    code = 401;
    await expectLater(model.test(_config), _error('拒绝'));
    code = 200;
    await expectLater(model.test(_config), _error('回复'));
    expect(await model.settings(), _empty);
  });

  test('不接受损坏、截断、超长、工具调用或夹带密钥的回复', () async {
    var reply = 'private';
    final model = await _local((r, body) {
      r.response.add(utf8.encode(reply));
    });
    await model.save({..._config, 'key': _key});
    for (final bad in [
      'private',
      '{}',
      '{"choices":[]}',
      _reply(null),
      _reply(' '),
      _reply('a' * 121),
      _reply('a\nb'),
      _reply(_key),
      _reply('private', finish: 'length'),
      _reply(
        'private',
        extra: {
          'tool_calls': [
            {'name': 'delete'},
          ],
        },
      ),
      _reply(
        'private',
        extra: {
          'function_call': {'name': 'find'},
        },
      ),
      _reply('private', extra: {'role': 'system'}),
      _reply('https://private.invalid'),
      _reply('<script>private</script>'),
    ]) {
      reply = bad;
      await expectLater(model.interpret('围巾'), _error('有效'));
    }
    reply = 'a' * 65537;
    await expectLater(model.interpret('围巾'), _error('过大'));
  });

  test('超时强制关闭客户端，底层异常统一转换为可显示提示', () async {
    final slow = _SlowClient();
    final model = QueryModel(
      _storage,
      createClient: () => slow,
      timeout: const Duration(milliseconds: 25),
    );
    await expectLater(model.test(_config), _error('超时'));
    expect(slow.closed, true);
    final failed = QueryModel(
      _storage,
      createClient: () => throw StateError('$_base?private=$_key'),
    );
    await expectLater(failed.test(_config), _error('连接'));
  });
}
