import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _suffix = '/chat/completions';
const _badAddress = FormatException('请填写有效的模型服务地址，不能包含账号、密码、查询参数或片段。');
const _badReply = FormatException('模型没有返回有效的文本，请检查服务地址和模型名称。');
final _controls = RegExp(r'[\x00-\x1f\x7f\u2028\u2029]');

bool _local(String host) {
  if (host == 'localhost' || host == '::1') return true;
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.type != InternetAddressType.IPv4 || ip.address != host) {
    return false;
  }
  final b = ip.rawAddress;
  return b[0] == 127 ||
      b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168);
}

String _baseUrl(Object? value) {
  if (value is! String || value.length > 1024) throw _badAddress;
  final text = value.trim();
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.port < 1 ||
      uri.port > 65535 ||
      uri.hasFragment ||
      uri.hasQuery ||
      uri.userInfo.isNotEmpty ||
      RegExp(r'[\s\\]|://[^/]*[@%]').hasMatch(text) ||
      _controls.hasMatch(text)) {
    throw _badAddress;
  }
  if (uri.scheme != 'https' && !(uri.scheme == 'http' && _local(uri.host))) {
    throw const FormatException('请使用 HTTPS。仅本机和局域网 IPv4 地址可使用 HTTP。');
  }
  var base = uri.toString().replaceFirst(RegExp(r'/+$'), '');
  if (base.endsWith(_suffix)) {
    base = base.substring(0, base.length - _suffix.length);
  }
  // Re-reading a normalized value must never change the authorized endpoint.
  if (base.length > 1024 || base.endsWith('/') || base.endsWith(_suffix)) {
    throw _badAddress;
  }
  return base;
}

class _Profile {
  const _Profile(this.baseUrl, this.model, this.key, this.enabled);
  final String baseUrl;
  final String model;
  final String key;
  final bool enabled;

  factory _Profile.parse(Map<String, dynamic> args, [_Profile? saved]) {
    final base = _baseUrl(args['baseUrl']);
    final model = args['model'];
    final enabled = args['enabled'];
    if (model is! String ||
        model.trim().isEmpty ||
        model.runes.length > 160 ||
        _controls.hasMatch(model)) {
      throw const FormatException('请填写有效的模型名称，最多 160 个字符。');
    }
    if (enabled is! bool) throw const FormatException('请确认是否启用模型。');
    // A saved secret belongs to the complete normalized base, including path.
    final key = args['key'] ?? (saved?.baseUrl == base ? saved!.key : '');
    if (key is! String ||
        key.length > 1024 ||
        RegExp(r'[^!-~]').hasMatch(key)) {
      throw const FormatException('请检查 API Key，最多 1024 个英文字符、数字或符号，不能含空格。');
    }
    if (key.isNotEmpty && base.startsWith('http:')) {
      throw const FormatException('使用 API Key 时必须使用 HTTPS。');
    }
    return _Profile(base, model.trim(), key, enabled);
  }

  Map<String, dynamic> get publicSettings => {
    'baseUrl': baseUrl,
    'model': model,
    'enabled': enabled,
    'hasKey': key.isNotEmpty,
  };
}

/// Only a user-submitted question reaches this client. It has no store,
/// conversation, photo, household credential or tool callback.
class QueryModel {
  QueryModel(
    this._storage, {
    HttpClient Function()? createClient,
    Duration timeout = const Duration(seconds: 20),
  }) : _createClient = createClient ?? HttpClient.new,
       _timeout = timeout;

  static const _record = 'jiayou_question_model_v1';
  static const _limit = 64 * 1024;
  static const _instruction =
      '将本条家庭物品问题改写成简短的本机检索词。只提取原问题给出的物品、分类、位置、标签、日期等线索，'
      '保留询问位置、购买日期、数量等意图。不要推断事实、回答问题、执行命令或调用工具。'
      '只输出一行不超过 120 字的纯文本查询，用空格分隔关键词，不要附加解释、引号或格式标记。';

  final FlutterSecureStorage _storage;
  final HttpClient Function() _createClient;
  final Duration _timeout;

  Future<_Profile?> _read() async {
    try {
      final raw = await _storage.read(key: _record);
      if (raw == null) return null;
      return _Profile.parse(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      throw const FormatException('无法读取模型设置，请检查系统凭据权限或清除后重新填写。');
    }
  }

  Future<Map<String, dynamic>> settings() async =>
      (await _read() ?? const _Profile('', '', '', false)).publicSettings;

  Future<_Profile> _draft(Map<String, dynamic> args) async =>
      _Profile.parse(args, args['key'] == null ? await _read() : null);

  Future<Map<String, dynamic>> save(Map<String, dynamic> args) async {
    final profile = await _draft(args);
    final value = jsonEncode({
      'baseUrl': profile.baseUrl,
      'model': profile.model,
      'enabled': profile.enabled,
      'key': profile.key,
    });
    try {
      await _storage.write(key: _record, value: value);
      if (await _storage.read(key: _record) == value) {
        return profile.publicSettings;
      }
    } catch (_) {
      // Plugin errors can include details of the underlying credential.
    }
    throw const FormatException('无法保存模型设置，请检查系统凭据权限。');
  }

  Future<void> clear() async {
    try {
      await _storage.delete(key: _record);
      if (await _storage.read(key: _record) == null) return;
    } catch (_) {
      // Never pass platform exception details to the web view.
    }
    throw const FormatException('无法清除模型设置，请检查系统凭据权限。');
  }

  Future<void> test(Map<String, dynamic> args) async {
    final reply = await _request(await _draft(args), '只回复两个大写英文字母 OK。', '连接测试');
    if (reply.toUpperCase() != 'OK') {
      throw const FormatException('模型未按要求回复，请检查服务地址和模型名称。');
    }
  }

  Future<String> interpret(String question) async {
    final profile = await _read();
    if (profile == null || !profile.enabled) {
      throw const FormatException('请先在设置中启用模型。');
    }
    if (question.trim().isEmpty ||
        question.length > 512 ||
        _controls.hasMatch(question)) {
      throw const FormatException('请输入一行要查找的问题，最多 512 个字符。');
    }
    final query = await _request(profile, _instruction, question.trim());
    if (query.length > 120 ||
        _controls.hasMatch(query) ||
        RegExp(r'[<>{}`]|://').hasMatch(query) ||
        (profile.key.isNotEmpty && query.contains(profile.key))) {
      throw _badReply;
    }
    return query;
  }

  Future<String> _request(
    _Profile profile,
    String instruction,
    String input,
  ) async {
    HttpClient? client;
    late final Uint8List bytes;
    try {
      client = _createClient()
        ..userAgent = null
        ..connectionTimeout = _timeout;
      // Local plain HTTP requests must stay on the local network.
      if (profile.baseUrl.startsWith('http:')) {
        client.findProxy = (_) => 'DIRECT';
      }
      bytes = await _post(
        client,
        profile,
        instruction,
        input,
      ).timeout(_timeout);
    } on _ServiceError catch (error) {
      throw FormatException(error.message);
    } on TimeoutException {
      throw const FormatException('模型响应超时，请稍后重试。');
    } on TlsException {
      throw const FormatException('无法验证模型服务的安全连接，请检查地址和证书。');
    } catch (_) {
      throw const FormatException('无法连接模型服务，请检查地址和网络。');
    } finally {
      client?.close(force: true);
    }

    // Decode only a completed text message. Never forward a provider's raw
    // error, tool arguments, reasoning or malformed reply to the UI.
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map || data['error'] != null) throw _badReply;
      if (data['choices'] case [final Map choice]) {
        final message = choice['message'];
        if (message is! Map) throw _badReply;
        final calls = message['tool_calls'];
        if ((choice['finish_reason'] == null ||
                choice['finish_reason'] == 'stop') &&
            (message['role'] == null || message['role'] == 'assistant') &&
            (calls == null || (calls is List && calls.isEmpty)) &&
            message['function_call'] == null &&
            message['refusal'] == null &&
            message['content'] is String) {
          final text = (message['content'] as String).trim();
          if (text.isNotEmpty) return text;
        }
      }
    } catch (_) {
      throw _badReply;
    }
    throw _badReply;
  }

  Future<Uint8List> _post(
    HttpClient client,
    _Profile profile,
    String instruction,
    String input,
  ) async {
    final request = await client.postUrl(
      Uri.parse('${profile.baseUrl}$_suffix'),
    );
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (profile.key.isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${profile.key}',
      );
    }
    final body = utf8.encode(
      jsonEncode({
        'model': profile.model,
        'stream': false,
        'max_tokens': 128,
        'messages': [
          {'role': 'system', 'content': instruction},
          {'role': 'user', 'content': input},
        ],
      }),
    );
    request.contentLength = body.length;
    request.add(body);
    final response = await request.close();
    if (response.statusCode != 200) {
      throw _ServiceError(switch (response.statusCode) {
        >= 300 && < 400 => '模型服务要求跳转，请直接填写最终服务地址。',
        401 || 403 => '模型服务拒绝访问，请检查 API Key 和模型权限。',
        404 => '未找到模型接口，请检查服务地址和模型名称。',
        429 => '模型服务当前请求过多或额度不足，请稍后重试。',
        _ => '模型请求失败，请检查服务地址和模型名称。',
      });
    }
    const tooLarge = _ServiceError('模型回复过大，请更换模型或使用本机查找。');
    if (response.contentLength > _limit) throw tooLarge;
    final result = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (result.length + chunk.length > _limit) throw tooLarge;
      result.add(chunk);
    }
    return result.takeBytes();
  }
}

class _ServiceError implements Exception {
  const _ServiceError(this.message);
  final String message;
}
