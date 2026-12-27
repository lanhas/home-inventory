import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/bridge.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/updates/config.dart';
import 'package:image_picker/image_picker.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
const _draft = {
  'name': '格纹围巾',
  'category': '衣橱',
  'subcategory': '围巾',
  'purchased_on': '2024-02-29',
  'location': '主卧 / 衣柜 / 上层',
  'tags': ['羊毛', '冬季'],
  'ticket': null,
};

// Exercise binding restoration from an in-memory vault without contacting
// any real home hub, opening platform dialogs or using real credentials.
class _OfflineHome extends LocalHome {
  _OfflineHome(ItemStore store) : super(store, const FlutterSecureStorage());
  @override
  Future<void> sync() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File pickerFile;
  late LocalHome home;
  late InventoryBridge bridge;
  late PickPhoto picker;
  final events = <Json>[];
  var id = 0;

  Future<void> open({bool restore = false}) async {
    id = 0;
    events.clear();
    final store = await ItemStore.open(root);
    home = restore
        ? _OfflineHome(store)
        : LocalHome(store, const FlutterSecureStorage());
    if (restore) await home.start();
    bridge = InventoryBridge(
      home,
      (message) => events.add(jsonDecode(message) as Json),
      pick: (source) => picker(source),
    );
  }

  void close() {
    bridge.dispose();
    home.dispose();
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('jiayou-bridge-');
    pickerFile = await File.fromUri(
      root.uri.resolve('selected.png'),
    ).writeAsBytes(_png);
    picker = (_) async => XFile(pickerFile.path);
    await open();
  });

  tearDown(() async {
    close();
    await root.delete(recursive: true);
    FlutterSecureStorage.setMockInitialValues({});
  });

  String request(int seq, String method, Json? args) => jsonEncode({
    'type': 'request',
    'id': seq,
    'method': method,
    'args': args,
  });

  Future<Object?> invoke(String method, [Json? args, String? error]) async {
    final seq = ++id;
    await bridge.receive(request(seq, method, args));
    final reply = events.singleWhere(
      (e) => e['type'] == 'reply' && e['id'] == seq,
    );
    if (error != null) {
      expect(reply['error'], contains(error));
      expect(reply.containsKey('data'), isFalse);
    } else {
      expect(
        reply.containsKey('error'),
        isFalse,
        reason: reply['error'] as String?,
      );
    }
    return reply['data'];
  }

  Future<Json> snapshot() async => (await invoke('snapshot')) as Json;
  Future<Json> photo() async =>
      (await invoke('selectPhoto', {'camera': false})) as Json;

  test('偏好通过桥接按设备持久化，无效修改不写入，不产生物品同步操作', () async {
    final initial = (await snapshot())['preferences'] as Json;
    expect(initial['startPage'], 'ask');
    expect(initial['autoSync'], isTrue);
    final changes = {
      'startPage': 'places',
      'view': 'list',
      'quickCategories': ['衣橱', '工具维修'],
      'defaultLocation': '卧室 / 斗柜',
      'autoSync': false,
    };
    await invoke('savePreferences', changes);
    final saved = events[events.length - 2];
    expect(saved['type'], 'state');
    expect(saved['state']['preferences'], {...initial, ...changes});
    await invoke('savePreferences', {
      'view': 'grid',
      'defaultCategory': '未定义',
    }, '分类');
    close();
    await open();
    final reopened = await snapshot();
    expect(reopened['preferences'], {...initial, ...changes});
    expect(reopened['items'], isEmpty);
    expect(home.store.pending(), isEmpty);
    expect(home.store.cursor, 0);
  });

  test('模型凭据只进本机凭据服务，重开保留启用状态，禁用和清除后拒绝发送', () async {
    expect((await snapshot())['modelEnabled'], isFalse);
    await invoke('interpretQuestion', {'question': '围巾在哪'}, '启用');
    final model = {
      'baseUrl': 'https://model.invalid/v1',
      'model': 'local-query',
      'enabled': true,
    };
    const fakeKey = 'fixture-model-secret';
    expect(await invoke('saveModel', {...model, 'key': fakeKey}), {
      ...model,
      'hasKey': true,
    });
    expect(events[events.length - 2]['state']['modelEnabled'], isTrue);
    expect(jsonEncode(events), isNot(contains(fakeKey)));
    close();
    await open();
    final state = await snapshot();
    expect(state['modelEnabled'], isTrue);
    expect(jsonEncode(state), isNot(contains('model.invalid')));
    expect(await invoke('modelSettings'), {...model, 'hasKey': true});
    expect(await invoke('saveModel', {...model, 'enabled': false}), {
      ...model,
      'enabled': false,
      'hasKey': true,
    });
    await invoke('interpretQuestion', {'question': '围巾在哪里'}, '启用');
    await invoke('clearModel');
    expect((await snapshot())['modelEnabled'], isFalse);
    expect(await invoke('modelSettings'), {
      'enabled': false,
      'model': '',
      'baseUrl': '',
      'hasKey': false,
    });
    expect(jsonEncode(events), isNot(contains(fakeKey)));
    expect(home.store.pending(), isEmpty);
  });

  test('绑定恢复只传平台和主机地址，不向视图传库路径、令牌、指纹或操作标识', () async {
    home.store.bind('private-family', 'private-epoch');
    await invoke('add', _draft);
    final operation = home.store.pending().single.opId;
    close();
    FlutterSecureStorage.setMockInitialValues({
      'home_inventory_binding_v1': jsonEncode({
        'url': 'https://example.invalid:8443',
        'family_id': 'private-family',
        'pin': 'b' * 64,
        'device_id': 'private-device',
        'token': 'private-secret',
      }),
      'jiayou_github_releases_v1': 'private-update',
    });
    await open(restore: true);
    final state = await snapshot();
    expect(state['paired'], true);
    expect(state['address'], 'https://example.invalid:8443');
    expect(state['version'], appVersion);
    expect(state['build'], appBuild);
    expect(state['platform'], Platform.operatingSystem);
    if (!Platform.isIOS) expect(state['personalInstall'], false);
    expect(await invoke('updateAccess'), true);
    await bridge.receive('{"type":"ready"}');
    expect(events.last, {'type': 'state', 'state': state});
    for (final value in [
      'private-',
      'b' * 64,
      root.path,
      operation,
      'mediaPath',
      'photoPath',
      'op_id',
    ]) {
      expect(jsonEncode(events), isNot(contains(value)));
    }
  });

  test('选中 PNG 含预览，表单修正后可提交，重开保留位置、待传及原图', () async {
    await snapshot();
    final selected = await photo();
    expect(selected.keys, unorderedEquals(['ticket', 'preview']));
    expect(selected['preview'], startsWith('data:image/png;base64,'));
    final ticket = selected['ticket'] as String;
    final withPhoto = {..._draft, 'ticket': ticket};
    await invoke('add', {...withPhoto, 'purchased_on': '2026-02-29'}, '购买日期');
    expect(home.store.pending(), isEmpty);
    await invoke('add', withPhoto);
    await invoke('add', withPhoto, '已过期');
    final changed =
        events.singleWhere((event) => event['type'] == 'state')['state']
            as Json;
    expect(changed['status'], contains('1 待同步'));
    expect(jsonEncode(events), isNot(contains(root.path)));
    final operation = home.store.pending().single.opId;
    await pickerFile.delete();
    close();
    await open();
    final state = await snapshot();
    expect(state, changed);
    final item = (state['items'] as List).single as Json;
    expect(item['pending'], true);
    for (final key in [
      'name',
      'tags',
      'category',
      'subcategory',
      'location',
      'purchased_on',
    ]) {
      expect(item[key], _draft[key]);
    }
    final hash = sha256.convert(_png).toString();
    expect(item['photo_hash'], hash);
    expect(home.store.pending().single.opId, operation);
    expect(
      await invoke('photo', {'hash': hash, 'full': true}),
      'data:image/png;base64,${base64Encode(_png)}',
    );
    expect(
      await invoke('photo', {'hash': hash, 'full': false}),
      startsWith('data:image/png;base64,'),
    );
    expect(jsonEncode(state), isNot(contains(ticket)));
    expect(jsonEncode(events), isNot(contains(root.path)));
  });

  test('新增返回标识，编辑保留身份和照片，过期表单不覆盖新内容，重开后可移除照片', () async {
    await snapshot();
    final selected = await photo();
    final itemId = await invoke('add', {
      ..._draft,
      'ticket': selected['ticket'],
    });
    final original = home.items.single;
    expect(itemId, original.id);
    final args = {
      ..._draft,
      'id': itemId,
      'expectedKey': original.editKey,
      'location': '玄关',
      'removePhoto': false,
    };
    await invoke('edit', args);
    expect(events[events.length - 2]['type'], 'state');
    final moved = home.items.single;
    expect(moved.id, original.id);
    expect(moved.createdAt, original.createdAt);
    expect(moved.photoHash, original.photoHash);
    expect(moved.location, '玄关');
    expect(moved.revision, 2);
    await invoke('edit', {...args, 'name': '过期的名称'}, '新修改');
    expect(home.store.pending(), hasLength(2));
    close();
    await open();
    final state = (await snapshot())['items'].single as Json;
    expect(state['revision'], 2);
    expect(state['editKey'], moved.editKey);
    expect(state['pending'], true);
    await invoke('edit', {
      ...args,
      'expectedKey': moved.editKey,
      'removePhoto': true,
    });
    expect(home.items.single.photoHash, '');
    await invoke('photo', {'hash': original.photoHash, 'full': true}, '未同步');
    final replacement = await photo();
    final replace = {
      ...args,
      'expectedKey': home.items.single.editKey,
      'ticket': replacement['ticket'],
    };
    await invoke('edit', {...replace, 'purchased_on': '2025-02-29'}, '购买日期');
    await invoke('edit', replace);
    await invoke('edit', replace, '已过期');
    expect(home.items.single.photoHash, original.photoHash);
    expect(home.store.pending().map((entry) => entry.baseRev), [0, 1, 2, 3]);
  });

  test('冲突时展示两份快照和对应图片，确认最新主机版本后释放原本机待传', () async {
    home.store.bind('test', 'epoch');
    final itemId = await invoke('add', _draft) as String;
    final original = home.items.single;
    final op = home.store.pending().single.opId;
    home.store.applyPage([
      {'seq': 1, 'revision': 1, 'op_id': op, 'item': original.toJson()},
    ], 1);
    await invoke('edit', {
      ..._draft,
      'id': itemId,
      'expectedKey': original.editKey,
      'location': '书房',
      'removePhoto': false,
    });
    final hash = sha256.convert(_png).toString();
    await home.store.saveMedia(hash, _png);
    home.store.applyPage([
      {
        'seq': 2,
        'revision': 2,
        'op_id': '746a40b8-2cd0-4ea8-91df-56d025a87531',
        'item': {...original.toJson(), 'location': '门厅', 'photo_hash': hash},
      },
    ], 2);
    close();
    await open();
    final item = (await snapshot())['items'].single as Json;
    final remote = item['conflict'] as Json;
    expect(item['location'], '书房');
    expect(remote['location'], '门厅');
    expect(remote['photo_hash'], hash);
    expect(remote['editKey'], isNot(item['editKey']));
    expect(
      await invoke('photo', {'hash': hash, 'full': true}),
      startsWith('data:image/png'),
    );
    final choice = {
      'id': itemId,
      'keepLocal': false,
      'remoteKey': remote['editKey'],
    };
    await invoke('resolveConflict', {
      ...choice,
      'remoteKey': item['editKey'],
    }, '重新核对');
    await invoke('resolveConflict', choice);
    expect(home.conflicts, isEmpty);
    expect(home.items.single.location, '门厅');
    expect(home.store.pending(), isEmpty);
    expect(jsonEncode(events), isNot(contains(root.path)));
    expect(jsonEncode(events), isNot(contains(op)));
  });

  test('同一次选择只有最后一张有效，放弃或网页重启时清除临时选择', () async {
    final first = await photo();
    final second = await photo();
    await invoke('add', {..._draft, 'ticket': first['ticket']}, '已过期');
    await invoke('discardPhoto', {'ticket': second['ticket']});
    await invoke('add', {..._draft, 'ticket': second['ticket']}, '已过期');
    final beforeRestart = await photo();
    events.clear();
    id = 0;
    await snapshot();
    await invoke('add', {..._draft, 'ticket': beforeRestart['ticket']}, '已过期');
    expect(home.store.pending(), isEmpty);
  });

  test('选择器取消、权限失败和无效图片均能重试，不暴露本机路径', () async {
    picker = (_) async => null;
    expect(await invoke('selectPhoto', {'camera': false}), isNull);
    picker = (_) async =>
        throw PlatformException(code: 'denied', message: root.path);
    await invoke('selectPhoto', {'camera': false}, '权限');
    picker = (_) async => XFile(pickerFile.path);
    await pickerFile.writeAsString('not image data');
    await invoke('selectPhoto', {'camera': false}, '照片');
    await pickerFile.delete();
    await invoke('selectPhoto', {'camera': false}, '文件');
    await pickerFile.writeAsBytes(_png);
    await photo();
    expect(jsonEncode(events), isNot(contains(root.path)));
    expect(home.items, isEmpty);
  });

  test('等待选择期间避免额外弹窗和并发保存', () async {
    final selecting = Completer<XFile?>();
    picker = (_) => selecting.future;
    final selected = photo();
    await invoke('selectPhoto', {'camera': false}, '当前操作');
    await invoke('add', _draft, '稍候');
    selecting.complete(XFile(pickerFile.path));
    expect((await selected)['ticket'], isA<String>());
    expect(home.store.pending(), isEmpty);
  });

  test('搭配保存、重开、改名、删除，独立于衣物和上传队列', () async {
    await invoke('add', _draft);
    await invoke('add', {..._draft, 'name': '毛衣', 'subcategory': '上衣'});
    final ids = home.items.map((i) => i.id).toList();
    final ops = home.store.pending().map((entry) => entry.opId).toList();
    await invoke('saveOutfit', {'name': '冬装', 'id': null, 'itemIds': ids});
    final before = await snapshot();
    close();
    await open();
    expect(await snapshot(), before);
    final outfit = (before['outfits'] as List).single as Json;
    expect(outfit['itemIds'], ids);
    await invoke('saveOutfit', {
      ...outfit,
      'name': '冬季通勤',
      'itemIds': ids.reversed.toList(),
    });
    expect(home.outfits.single.name, '冬季通勤');
    expect(home.outfits.single.itemIds, ids.reversed.toList());
    await invoke('deleteOutfit', {'id': outfit['id']});
    expect((await snapshot())['outfits'], isEmpty);
    expect(home.items, hasLength(2));
    expect(home.store.pending().map((entry) => entry.opId), ops);
  });

  test('非法消息、未授权文件访问和重复写入不会修改库存', () async {
    for (final malformed in [
      '{',
      '[]',
      '{"type":"unknown"}',
      '{"type":"request","id":"1"}',
      'a' * 65537,
    ]) {
      await bridge.receive(malformed);
    }
    expect(events, isEmpty);
    await invoke('noSuchAction', {'path': root.path}, '不支持');
    await invoke('photo', {'hash': pickerFile.path, 'full': true}, '未同步');
    await invoke('photo', {'hash': '', 'full': false}, '未同步');
    await invoke('install', {'archive': pickerFile.path}, '格式错误');
    await invoke('audit', null, '配对');
    await invoke('pair', {'code': 'private-invalid-code'}, '配对码');
    expect(jsonEncode(events), isNot(contains('private-invalid-code')));
    expect(jsonEncode(events), isNot(contains(root.path)));
    expect(home.items, isEmpty);
    await invoke('add', _draft);
    final sent = events.length;
    await bridge.receive(request(id, 'add', _draft));
    expect(events, hasLength(sent));
    expect(home.store.pending(), hasLength(1));
  });
}
