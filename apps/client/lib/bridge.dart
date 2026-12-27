import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import 'controller.dart';
import 'data/store.dart';
import 'question_model.dart';
import 'sync.dart' show SyncFailure;
import 'updates/config.dart';
import 'updates/github.dart';
import 'updates/platform.dart';
import 'updates/session.dart';

typedef Json = Map<String, dynamic>;
typedef PickPhoto = Future<XFile?> Function(ImageSource source);

/// Limited capabilities for the bundled TypeScript application. Do not accept
/// arbitrary paths, network requests, release manifests or executable names.
class InventoryBridge {
  static const channel = MethodChannel('app.jiayou/web');
  final LocalHome home;
  final PickPhoto picker;
  final _model = QueryModel(
    const FlutterSecureStorage(
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    ),
  );
  bool _modelEnabled = false;
  bool _savingModel = false;
  final void Function(String) send;
  late final updates = UpdateSession(
    busy: () => home.busy || _writing || _selecting || _savingModel,
    progress: (count) => _emit({'type': 'progress', 'received': count}),
  );
  ({String ticket, String path})? _choice;
  bool _writing = false;
  bool _selecting = false;
  bool _ready = false;
  bool _disposed = false;
  int _lastId = 0;

  InventoryBridge(this.home, this.send, {PickPhoto? pick})
    : picker = pick ?? _pick {
    home.addListener(_publish);
  }

  static Future<XFile?> _pick(ImageSource source) => ImagePicker().pickImage(
    source: source,
    maxWidth: Platform.isIOS ? 2400 : null,
    imageQuality: Platform.isIOS ? 92 : null,
    requestFullMetadata: false,
  );

  void _emit(Json value) {
    if (!_disposed) send(jsonEncode(value));
  }

  Json _details(Item item) => {
    ...item.toJson(),
    'pending': item.pending,
    'revision': item.revision,
    'editKey': item.editKey,
  };

  Json _snapshot() => {
    'preferences': home.preferences,
    'modelEnabled': _modelEnabled,
    'items': [
      for (final item in home.items)
        {
          ..._details(item),
          if (home.conflicts[item.id] case final remote?)
            'conflict': _details(remote),
        },
    ],
    'outfits': [
      for (final item in home.outfits)
        {'id': item.id, 'name': item.name, 'itemIds': item.itemIds},
    ],
    'platform': Platform.operatingSystem,
    'personalInstall': personalIOSInstall,
    'version': appVersion,
    'build': appBuild,
    'paired': home.paired,
    'online': home.online,
    'busy': home.busy,
    'status': home.status,
    'address': home.address,
    'lastSync': home.lastSync?.toIso8601String(),
  };

  void _publish() {
    if (_ready) _emit({'type': 'state', 'state': _snapshot()});
  }

  Future<void> attach() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'message' && call.arguments is String) {
        unawaited(receive(call.arguments as String));
      }
    });
    updateChannel.setMethodCallHandler((call) async {
      if (call.method == 'check') _emit({'type': 'updates'});
    });
    final entry = await rootBundle.loadString('assets/jiayou.html');
    await channel.invokeMethod<void>('mount', entry);
  }

  void dispose() {
    _disposed = true;
    home.removeListener(_publish);
    updates.dispose();
    channel.setMethodCallHandler(null);
    updateChannel.setMethodCallHandler(null);
  }

  Future<void> receive(String message) async {
    if (message.length > 65536 || _disposed) return;
    int? id;
    try {
      final event = jsonDecode(message) as Json;
      if (event['type'] == 'ready') {
        _ready = true;
        _publish();
        return;
      }
      if (event['type'] != 'request' || event['id'] is! int) return;
      final seq = event['id'] as int;
      final method = event['method'] as String;
      // A recreated web process starts with a fresh initial snapshot.
      if (seq == 1 && method == 'snapshot') {
        _lastId = 0;
        _choice = null;
      }
      if (seq <= _lastId) return;
      id = _lastId = seq;
      final result = await _dispatch(method, (event['args'] as Json?) ?? {});
      _emit({'type': 'reply', 'id': id, 'data': result});
    } catch (error) {
      if (id == null) return;
      final text = switch (error) {
        FormatException() => error.message,
        SyncFailure() => error.message,
        UpdateError() => error.message,
        FileSystemException() => '无法读取或保存文件，请检查文件和可用空间。',
        PlatformException() => '系统操作未完成，请检查权限后重试。',
        _ => '无法完成操作，本机数据已保留。',
      };
      _emit({'type': 'reply', 'id': id, 'error': text});
    }
  }

  Future<Object?> _dispatch(String method, Json args) async {
    switch (method) {
      case 'snapshot':
        // A temporarily locked credential store must not block opening an
        // offline inventory. An explicit model settings request reports errors.
        try {
          _modelEnabled = (await _model.settings())['enabled'] == true;
        } catch (_) {
          _modelEnabled = false;
        }
        _ready = true;
        return _snapshot();
      case 'savePreferences':
        home.savePreferences(args);
        return null;
      case 'modelSettings':
        return _model.settings();
      case 'saveModel':
      case 'clearModel':
        if (_savingModel) throw const FormatException('正在保存模型设置，请稍候。');
        _savingModel = true;
        try {
          Json? settings;
          if (method == 'clearModel') {
            await _model.clear();
          } else {
            settings = await _model.save(args);
          }
          _modelEnabled = settings?['enabled'] == true;
          _publish();
          return settings;
        } finally {
          _savingModel = false;
        }
      case 'testModel':
        await _model.test(args);
        return null;
      case 'interpretQuestion':
        if (_savingModel || !_modelEnabled) {
          throw const FormatException('请在设置里启用问答模型。');
        }
        return _model.interpret(args['question'] as String);
      case 'photo':
        final hash = args['hash'] as String;
        if (hash.isEmpty ||
            !(home.items.any((item) => item.photoHash == hash) ||
                home.conflicts.values.any((item) => item.photoHash == hash))) {
          throw const FormatException('这张图片尚未同步。');
        }
        final file = File(home.store.mediaPath(hash));
        if (args['full'] == true) {
          final bytes = await file.readAsBytes();
          return 'data:${imageContentType(bytes)};base64,${base64Encode(bytes)}';
        }
        return _thumbnail(file);
      case 'selectPhoto':
        if (_selecting || _writing) throw const FormatException('请先完成当前操作。');
        _selecting = true;
        try {
          final camera = args['camera'] == true && Platform.isIOS;
          final picked = await picker(
            camera ? ImageSource.camera : ImageSource.gallery,
          );
          if (picked == null) return null;
          final preview = await _thumbnail(File(picked.path));
          final ticket = const Uuid().v4();
          _choice = (ticket: ticket, path: picked.path);
          return {'ticket': ticket, 'preview': preview};
        } finally {
          _selecting = false;
        }
      case 'discardPhoto':
        if (args['ticket'] == _choice?.ticket) _choice = null;
        return null;
      case 'resolveConflict':
        if (_writing || _selecting) throw const FormatException('物品正在保存，请稍候。');
        home.resolveConflict(
          id: args['id'] as String,
          remoteKey: args['remoteKey'] as String,
          keepLocal: args['keepLocal'] as bool,
        );
        return null;
      case 'add':
      case 'edit':
        if (_writing || _selecting) throw const FormatException('物品正在保存，请稍候。');
        final ticket = args['ticket'] as String?;
        if (ticket != null && ticket != _choice?.ticket) {
          throw const FormatException('照片选择已过期，请重新选择。');
        }
        _writing = true;
        try {
          final name = args['name'] as String;
          final category = args['category'] as String;
          final subcategory = args['subcategory'] as String;
          final location = args['location'] as String;
          final tags = List<String>.from(args['tags'] as List);
          final purchasedOn = args['purchased_on'] as String;
          final path = ticket == null ? null : _choice!.path;
          final item = method == 'add'
              ? await home.add(
                  name: name,
                  category: category,
                  subcategory: subcategory,
                  location: location,
                  tags: tags,
                  purchasedOn: purchasedOn,
                  photoPath: path,
                )
              : await home.edit(
                  id: args['id'] as String,
                  expectedKey: args['expectedKey'] as String,
                  name: name,
                  category: category,
                  subcategory: subcategory,
                  location: location,
                  tags: tags,
                  purchasedOn: purchasedOn,
                  photoPath: path,
                  removePhoto: args['removePhoto'] as bool,
                );
          _choice = null;
          return method == 'add' ? item.id : null;
        } finally {
          _writing = false;
        }
      case 'saveOutfit':
        home.saveOutfit(
          id: args['id'] as String?,
          name: args['name'] as String,
          itemIds: List<String>.from(args['itemIds'] as List),
        );
        return null;
      case 'deleteOutfit':
        home.deleteOutfit(args['id'] as String);
        return null;
      case 'pair':
        await home.pair(args['code'] as String);
        return null;
      case 'sync':
        await home.sync();
        return null;
      case 'audit':
        final report = await home.audit();
        return {
          'records': report.records,
          'photos': report.photos,
          'seq': report.seq,
        };
      case 'updateAccess':
      case 'saveAccess':
      case 'checkUpdate':
      case 'download':
      case 'cancelUpdate':
      case 'install':
        return updates.invoke(method, args);
      default:
        throw const FormatException('此版本不支持该操作。');
    }
  }

  Future<String> _thumbnail(File file) async {
    if (await file.length() > 20 * 1024 * 1024) {
      throw const FormatException('照片不能超过 20 MiB');
    }
    final bytes = await file.readAsBytes();
    if (imageContentType(bytes) == 'image/heic' && !Platform.isIOS) {
      throw const FormatException('请选择 JPEG、PNG 或 WebP 照片。');
    }
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (width, height) {
        final longest = width > height ? width : height;
        if (longest <= 480) return ui.TargetImageSize();
        return width >= height
            ? ui.TargetImageSize(width: 480)
            : ui.TargetImageSize(height: 480);
      },
    );
    try {
      final frame = await codec.getNextFrame();
      try {
        final data = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (data == null) throw const FormatException('照片预览失败。');
        return 'data:image/png;base64,${base64Encode(data.buffer.asUint8List())}';
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }
}
