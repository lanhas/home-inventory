import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'data/store.dart';
import 'sync.dart' as api;
import 'sync_loop.dart';

class LocalHome extends ChangeNotifier with WidgetsBindingObserver {
  static const _key = 'home_inventory_binding_v1';
  final ItemStore store;
  final FlutterSecureStorage _secrets;
  final api.HouseholdSync _sync;
  api.Binding? _binding;
  late final _loop = SyncLoop(_pass, automatic: _autoSync);
  Map<String, dynamic> _preferences;
  Map<String, dynamic> get preferences => _preferences;
  bool get _autoSync => _preferences['autoSync'] as bool;
  bool _disposed = false;
  bool busy = false;
  bool online = false;
  String? get address => _binding?.target.url.toString();
  bool get paired => _binding != null;
  List<Item> items;
  List<Outfit> outfits;
  Map<String, Item> conflicts;
  DateTime? lastSync;
  String _message = '尚未配对';
  String get status {
    final n = items.where((i) => i.pending).length;
    return [
      if (busy)
        '正在连接'
      else if (_message != '已同步' || (n == 0 && conflicts.isEmpty))
        _message,
      if (!_autoSync) '自动同步已关闭',
      if (conflicts.isNotEmpty) '${conflicts.length} 需核对',
      if (n > 0) '$n 待同步',
    ].join(' · ');
  }

  LocalHome(this.store, this._secrets, {api.HouseholdSync? syncClient})
    : _sync = syncClient ?? api.HouseholdSync(store),
      _preferences = store.preferences,
      items = store.list(),
      conflicts = store.conflicts(),
      outfits = store.listOutfits();

  void savePreferences(Map<String, dynamic> values) {
    final wasAutomatic = _autoSync;
    store.savePreferences(values);
    _preferences = store.preferences;
    if (wasAutomatic != _autoSync) _loop.automatic = _autoSync;
    _changed();
    if (!wasAutomatic && _autoSync) _requestAutomatic();
  }

  void _requestAutomatic() {
    if (_autoSync && paired) unawaited(sync());
  }

  void saveOutfit({
    String? id,
    required String name,
    required List<String> itemIds,
  }) {
    store.saveOutfit(id: id, name: name, itemIds: itemIds);
    outfits = store.listOutfits();
    _changed();
  }

  void deleteOutfit(String id) {
    store.deleteOutfit(id);
    outfits = store.listOutfits();
    _changed();
  }

  static Future<LocalHome> open() async {
    final support = await getApplicationSupportDirectory();
    final store = await ItemStore.open(
      Directory(p.join(support.path, 'household-v1')),
    );
    final home = LocalHome(
      store,
      const FlutterSecureStorage(
        mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      ),
    );
    await home.start();
    return home;
  }

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    try {
      final raw = await _secrets.read(key: _key);
      if (raw != null) {
        _binding = api.Binding.decode(raw);
        _message = '已配对';
      }
      if (raw == null && store.familyId != null) {
        _message = '本机曾同步过，但未找到配对凭据。请重新配对原家庭';
      }
    } catch (_) {
      _message = '无法读取系统凭证，请检查权限';
    }
    _requestAutomatic();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && paired) {
      unawaited(_loop.resume());
    }
    if (Platform.isIOS && state != AppLifecycleState.resumed) _loop.pause();
  }

  @override
  void dispose() {
    _loop.close();
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    if (!busy) unawaited(store.close());
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // A picker may still return HEIC. Use the Apple platform decoder in that
  // case and store the resulting PNG so Windows needs no external codec.
  Future<String?> _portable(String? source) async {
    if (source == null || !Platform.isIOS) return source;
    final file = File(source);
    if (await file.length() > 20 * 1024 * 1024) {
      throw const FormatException('照片不能超过 20 MiB');
    }
    final bytes = await file.readAsBytes();
    if (imageContentType(bytes) != 'image/heic') return source;
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 1800,
      allowUpscaling: false,
    );
    try {
      final frame = await codec.getNextFrame();
      try {
        final png = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (png == null) throw const FormatException('照片转换失败，请选择 JPEG');
        final tmp = await getTemporaryDirectory();
        final name = 'home-${DateTime.now().microsecondsSinceEpoch}.png';
        return (await File(
          p.join(tmp.path, name),
        ).writeAsBytes(png.buffer.asUint8List(), flush: true)).path;
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  Future<Item> add({
    required String name,
    required String category,
    required String subcategory,
    required String location,
    required List<String> tags,
    required String purchasedOn,
    String? photoPath,
  }) => _saveItem(
    photoPath,
    (portable) => store.add(
      name: name,
      category: category,
      subcategory: subcategory,
      location: location,
      tags: tags,
      purchasedOn: purchasedOn,
      photoPath: portable,
    ),
  );

  Future<Item> edit({
    required String id,
    required String expectedKey,
    required String name,
    required String category,
    required String subcategory,
    required String location,
    required List<String> tags,
    required String purchasedOn,
    required bool removePhoto,
    String? photoPath,
  }) => _saveItem(
    photoPath,
    (portable) => store.edit(
      id: id,
      expectedKey: expectedKey,
      name: name,
      category: category,
      subcategory: subcategory,
      location: location,
      tags: tags,
      purchasedOn: purchasedOn,
      photoPath: portable,
      removePhoto: removePhoto,
    ),
  );

  Future<Item> _saveItem(
    String? photoPath,
    Future<Item> Function(String?) write,
  ) async {
    String? portable;
    final Item item;
    try {
      portable = await _portable(photoPath);
      item = await write(portable);
    } on FileSystemException {
      throw const FormatException('照片保存失败，请检查可用空间后重试');
    } finally {
      if (portable != null && portable != photoPath) {
        try {
          await File(portable).delete();
        } on FileSystemException {
          /* Temporary file. */
        }
      }
    }
    _reload();
    _requestAutomatic();
    return item;
  }

  void resolveConflict({
    required String id,
    required String remoteKey,
    required bool keepLocal,
  }) {
    store.resolveConflict(id: id, remoteKey: remoteKey, keepLocal: keepLocal);
    _reload();
    _requestAutomatic();
  }

  void _reload() {
    items = store.list();
    conflicts = store.conflicts();
    outfits = store.listOutfits();
    _changed();
  }

  String _explain(Object e) {
    if (e is api.SyncFailure) return e.message;
    if (e is HandshakeException) return '无法验证主机身份，请核对配对码和日期';
    if (e is TimeoutException) return '连接家庭主机超时，请检查主机和局域网后重试';
    if (e is HttpException) return '与家庭主机的连接中断，请重试';
    if (e is SocketException) {
      final code = e.osError?.errorCode;
      if (code == 61 || code == 10061 || code == 111) {
        return '主机拒绝连接，请检查家庭主机服务和端口';
      }
      if (code == 60 || code == 10060 || code == 110) {
        return '连接家庭主机超时，请检查主机和局域网后重试';
      }
      if (Platform.isMacOS || Platform.isIOS) {
        final settings = Platform.isMacOS ? '系统设置' : '设置';
        return '无法连接家庭主机。请确认两端在同一局域网，并在「$settings → 隐私与安全性 → 本地网络」中允许「家有」后重试。';
      }
      return '无法连接家庭主机，请检查局域网和主机服务';
    }
    if (e is StateError) return e.message.toString();
    if (e is FormatException) return e.message;
    if (e is FileSystemException) return '本机写入失败，请检查存储空间';
    return '暂时无法同步，本机记录已保留';
  }

  Future<void> pair(String code) async {
    if (busy) throw const api.SyncFailure('正在同步，请稍后再试');
    var connected = false;
    busy = true;
    _loop.pause();
    _changed();
    try {
      final result = await _sync.pair(
        code,
        Platform.operatingSystem,
        existing: _binding,
      );
      try {
        final encoded = result.encode();
        await _secrets.write(key: _key, value: encoded);
        if (await _secrets.read(key: _key) != encoded) {
          throw StateError('无法恢复刚保存的配对');
        }
      } catch (_) {
        throw const api.SyncFailure('系统凭证保存失败。请检查权限后重新生成配对码');
      }
      _binding = result;
      _message = '已配对';
      connected = true;
    } catch (e) {
      _message = _explain(e);
      online = false;
      throw api.SyncFailure(_message);
    } finally {
      _finish();
      // Pairing explicitly requests the first sync, even in manual mode.
      if (paired && !_disposed) await _loop.resume(manual: connected);
    }
  }

  void _finish() {
    busy = false;
    if (_disposed) {
      unawaited(store.close());
      return;
    }
    _reload();
  }

  Future<void> sync() async {
    if (_disposed || !paired) return;
    await _loop.request(manual: true);
  }

  Future<api.InventoryAudit> audit() async {
    if (busy) throw const api.SyncFailure('正在同步，请稍后再核对');
    final binding = _binding;
    if (binding == null) throw const api.SyncFailure('请先配对家庭主机');
    busy = true;
    _changed();
    try {
      return await _sync.audit(binding);
    } catch (e) {
      throw api.SyncFailure(_explain(e));
    } finally {
      _finish();
    }
  }

  Future<bool> _pass() async {
    if (_disposed || !paired || busy) return false;
    busy = true;
    _changed();
    try {
      await _sync.run(_binding!);
      lastSync = DateTime.now();
      _message = '已同步';
      online = true;
      return true;
    } on api.SyncNotice catch (e) {
      // The hub replied and changes have been pulled. Retry at the usual
      // cadence while waiting for a choice or a hub upgrade.
      online = true;
      _message = store.hasConflicts ? '已配对' : e.message;
      return true;
    } catch (e) {
      online = false;
      _message = _explain(e);
      return false;
    } finally {
      _finish();
    }
  }
}
