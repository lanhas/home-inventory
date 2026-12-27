import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/sync.dart' as api;
import 'package:home_inventory/sync_loop.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

const _defaults = {
  'startPage': 'ask',
  'sort': 'added',
  'view': 'grid',
  'showRecent': true,
  'quickCategories': ['衣橱', '食品饮料', '日用清洁', '家用电器', '花草园艺', '数码办公'],
  'defaultCategory': '其他物品',
  'defaultLocation': '',
  'autoSync': true,
};

final _binding = api.Binding(
  api.Target.parse({
    'url': 'https://example.invalid:8443',
    'family_id': 'family',
    'pin': '0' * 64,
  }),
  'test-device',
  'test-binding',
);

// Run the production scheduler against a local echo and an in-memory vault.
// Pausing the echo lets a write or a switch change race a running pass.
class _Sync extends api.HouseholdSync {
  _Sync(super.store);
  int runs = 0;
  int audits = 0;
  Completer<void>? gate;
  bool fail = false;

  @override
  Future<api.Binding> pair(
    String code,
    String name, {
    api.Binding? existing,
  }) async {
    if (code != 'valid') throw const api.SyncFailure('配对失败');
    return _binding;
  }

  @override
  Future<api.InventoryAudit> audit(api.Binding binding) async {
    audits++;
    return api.InventoryAudit(store.list().length, 0, store.cursor);
  }

  @override
  Future<void> run(api.Binding binding) async {
    runs++;
    store.bind(binding.target.family, 'epoch');
    final queued = store.pending();
    if (gate != null) await gate!.future;
    if (fail) throw const api.SyncFailure('连接失败');
    var seq = store.cursor;
    final changes = [
      for (final op in queued)
        {
          'seq': ++seq,
          'op_id': op.opId,
          'revision': op.baseRev + 1,
          'item': op.item.toJson(),
        },
    ];
    store.applyPage(changes, seq);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ItemStore store;
  late _Sync sync;
  LocalHome? active;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('inventory-preferences-');
    store = await ItemStore.open(root);
  });

  tearDown(() async {
    if (active == null) {
      await store.close();
    } else {
      active!.dispose();
      active = null;
    }
    await root.delete(recursive: true);
    FlutterSecureStorage.setMockInitialValues({});
  });

  Future<LocalHome> start({bool paired = true}) async {
    FlutterSecureStorage.setMockInitialValues({
      if (paired) 'home_inventory_binding_v1': _binding.encode(),
    });
    sync = _Sync(store);
    final home = active = LocalHome(
      store,
      const FlutterSecureStorage(),
      syncClient: sync,
    );
    await home.start();
    return home;
  }

  void inspect(void Function(Database db) read) {
    final db = sqlite3.open(p.join(root.path, 'inventory.sqlite'));
    try {
      read(db);
    } finally {
      db.dispose();
    }
  }

  Future<Item> add(LocalHome home) => home.add(
    name: '围巾',
    category: '衣橱',
    subcategory: '围巾',
    location: '衣柜',
    tags: const [],
    purchasedOn: '',
  );

  test('默认值完整，增量设置即时通知，输入和返回的列表都不能意外修改偏好', () async {
    final home = await start(paired: false);
    expect(store.preferences, _defaults);
    expect(home.preferences, _defaults);
    final events = <Map<String, dynamic>>[];
    home.addListener(() => events.add(home.preferences));
    final categories = ['工具维修', '个护美妆'];
    home.savePreferences({'quickCategories': categories, 'showRecent': false});
    categories.clear();
    expect(events.single['quickCategories'], ['工具维修', '个护美妆']);
    expect(
      () => (home.preferences['quickCategories'] as List).clear(),
      throwsUnsupportedError,
    );
    expect(() => home.preferences['autoSync'] = false, throwsUnsupportedError);
    home.savePreferences({'defaultLocation': '  客厅 / 边柜  ', 'view': 'list'});
    expect(events, hasLength(2));
    expect(events.first['view'], 'grid');
    expect(events.last, {
      ..._defaults,
      'quickCategories': ['工具维修', '个护美妆'],
      'showRecent': false,
      'defaultLocation': '客厅 / 边柜',
      'view': 'list',
    });
    expect(store.preferences, events.last);
    home.savePreferences({'quickCategories': []});
    expect(home.preferences['quickCategories'], isEmpty);
    expect(store.pending(), isEmpty);
    expect(sync.runs, 0);
  });

  test('完整分类目录、启动页、排序与显示选项，接受 512 个 Unicode 字符', () {
    for (final category in [
      '衣橱',
      '食品饮料',
      '日用清洁',
      '家用电器',
      '花草园艺',
      '数码办公',
      '厨房餐具',
      '家具家纺',
      '个护美妆',
      '医药健康',
      '工具维修',
      '图书文娱',
      '运动旅行',
      '母婴儿童',
      '宠物用品',
      '证件资料',
      '其他物品',
    ]) {
      store.savePreferences({
        'defaultCategory': category,
        'quickCategories': [category],
      });
      expect(store.preferences['defaultCategory'], category);
      expect(store.preferences['quickCategories'], [category]);
    }
    for (final entry in {
      'startPage': ['ask', 'items', 'places', 'outfits', 'categories'],
      'sort': ['added', 'purchased', 'name'],
      'view': ['grid', 'list'],
      'defaultLocation': ['', '🧸' * 512],
    }.entries) {
      for (final value in entry.value) {
        store.savePreferences({entry.key: value});
        expect(store.preferences[entry.key], value);
      }
    }
  });

  test('非法字段和类型整批回滚，不通知也不修改自动同步状态', () async {
    store.savePreferences({'autoSync': false});
    final home = await start();
    var notifications = 0;
    home.addListener(() => notifications++);
    final before = home.preferences;
    for (final invalid in <Map<String, dynamic>>[
      {'unknown': 1},
      {'startPage': 'edit'},
      {'sort': 1},
      {'sort': 'price'},
      {'view': 'table'},
      {'showRecent': null},
      {'showRecent': 'false'},
      {'autoSync': 1},
      {'defaultCategory': '未定义'},
      {'quickCategories': '衣橱'},
      {
        'quickCategories': ['衣橱', '衣橱'],
      },
      {
        'quickCategories': ['未知'],
      },
      {
        'quickCategories': [1],
      },
      {
        'quickCategories': [
          '衣橱',
          '食品饮料',
          '日用清洁',
          '家用电器',
          '花草园艺',
          '数码办公',
          '厨房餐具',
        ],
      },
      {'defaultLocation': 12},
      {'defaultLocation': '屋\u0000内'},
      {'defaultLocation': '🧸' * 513},
    ]) {
      expect(
        () => home.savePreferences({
          'sort': 'purchased',
          'autoSync': true,
          ...invalid,
        }),
        throwsFormatException,
      );
      expect(home.preferences, before);
      expect(store.preferences, before);
    }
    expect(notifications, 0);
    expect(sync.runs, 0);
  });

  test('已有 v1 和 v2 库增补本机设置，重开保留且不会同步到同一家庭的其他设备', () async {
    store.bind('family', 'epoch');
    final item = await store.add(
      name: '衬衫',
      category: '衣橱',
      subcategory: '上衣',
      location: '',
      tags: [],
      purchasedOn: '',
    );
    for (final version in [1, 2]) {
      if (version == 2) {
        await store.edit(
          id: item.id,
          expectedKey: item.editKey,
          name: '白衬衫',
          category: '衣橱',
          subcategory: '上衣',
          location: '',
          tags: [],
          purchasedOn: '',
        );
      }
      final queued = store.pending().map((op) => op.opId).toList();
      await store.close();
      inspect((db) {
        expect(db.userVersion, version);
        db.execute('DROP TABLE local_preferences');
      });
      store = await ItemStore.open(root);
      expect(store.preferences, _defaults);
      final changes = {
        'startPage': 'items',
        'sort': 'name',
        'quickCategories': [],
        'defaultLocation': '只在本机',
        'autoSync': false,
      };
      store.savePreferences(changes);
      await store.close();
      inspect((db) => expect(db.userVersion, version));
      store = await ItemStore.open(root);
      expect(store.preferences, {..._defaults, ...changes});
      expect(store.pending().map((op) => op.opId), queued);
      expect(store.cursor, 0);
      expect(store.familyId, 'family');
      expect(store.list().single.revision, version);
    }
    final replica = await ItemStore.open(
      Directory(p.join(root.path, 'replica')),
    );
    try {
      replica.bind('family', 'epoch');
      replica.applyPage([
        for (final (index, op) in store.pending().indexed)
          {
            'seq': index + 1,
            'op_id': op.opId,
            'revision': op.item.revision,
            'item': op.item.toJson(),
          },
      ], 2);
      expect(replica.list().single.editKey, store.list().single.editKey);
      expect(replica.preferences, _defaults);
    } finally {
      await replica.close();
    }
  });

  test('跳过未知的新版设置，单项损坏时保留其他设置并避免意外连接', () async {
    store.savePreferences({'showRecent': false});
    inspect((db) {
      db.execute("""
        INSERT INTO local_preferences VALUES
          ('future', '42'), ('view', '"invalid"'), ('autoSync', 'broken')
      """);
    });
    final home = await start();
    expect(home.preferences, {
      ..._defaults,
      'showRecent': false,
      'autoSync': false,
    });
    expect(sync.runs, 0);
    home.savePreferences({'view': 'list'});
    inspect(
      (db) => expect(
        db
            .select("SELECT value FROM local_preferences WHERE name='future'")
            .single['value'],
        '42',
      ),
    );
  });

  testWidgets('手动模式重启、前台恢复和连续保存均不连接，手动同步与核对后无定时器', (tester) async {
    store.savePreferences({'autoSync': false});
    await tester.runAsync(() async {
      await store.close();
      store = await ItemStore.open(root);
    });
    final home = await start();
    expect(home.paired, isTrue);
    expect(home.status, contains('自动同步已关闭'));
    expect(home.status, isNot(contains('尚未配对')));
    home.didChangeAppLifecycleState(AppLifecycleState.paused);
    home.didChangeAppLifecycleState(AppLifecycleState.resumed);
    final item = await add(home);
    await home.edit(
      id: item.id,
      expectedKey: item.editKey,
      name: '羊绒围巾',
      category: '衣橱',
      subcategory: '围巾',
      location: '顶层',
      tags: [],
      purchasedOn: '',
      removePhoto: false,
    );
    await tester.pump(const Duration(minutes: 3));
    expect(sync.runs, 0);
    expect(store.pending(), hasLength(2));
    expect(home.status, contains('1 待同步'));
    await home.sync();
    expect(sync.runs, 1);
    expect(store.pending(), isEmpty);
    expect(home.status, contains('自动同步已关闭'));
    expect((await home.audit()).seq, 2);
    expect(sync.audits, 1);
    await add(home);
    expect(home.status, contains('1 待同步'));
    expect(home.status, isNot(contains('已同步')));
    home.savePreferences({'showRecent': false});
    await tester.pump(const Duration(minutes: 3));
    expect(sync.runs, 1);

    home.savePreferences({'autoSync': true});
    expect(sync.runs, 2);
    await tester.pump();
    expect(home.status, '已同步');
    expect(store.pending(), isEmpty);
    home.savePreferences({'autoSync': true, 'view': 'list'});
    expect(sync.runs, 2);
    await tester.pump(const Duration(seconds: 25));
    expect(sync.runs, 3);
    home.savePreferences({'autoSync': false});
    await tester.pump(const Duration(minutes: 3));
    expect(sync.runs, 3);
  });

  testWidgets('关闭自动同步仍能配对并同步一次，配对失败和手动失败都不会重试', (tester) async {
    final home = await start(paired: false);
    home.savePreferences({'autoSync': false});
    await add(home);
    await home.pair('valid');
    expect(home.paired, isTrue);
    expect(sync.runs, 1);
    expect(store.pending(), isEmpty);
    await tester.pump(const Duration(minutes: 2));
    expect(sync.runs, 1);
    await expectLater(home.pair('invalid'), throwsA(isA<api.SyncFailure>()));
    expect(sync.runs, 1);
    sync.fail = true;
    await home.sync();
    expect(sync.runs, 2);
    expect(home.status, contains('连接失败'));
    expect(home.status, contains('自动同步已关闭'));
    await tester.pump(const Duration(minutes: 2));
    expect(sync.runs, 2);
    sync.fail = false;
    await home.sync();
    expect(sync.runs, 3);
    expect(home.online, isTrue);
  });

  testWidgets('有一轮在途且排队追加时关闭开关，只允许在途同步结束', (tester) async {
    store.savePreferences({'autoSync': false});
    final home = await start();
    final release = sync.gate = Completer<void>();
    home.savePreferences({'autoSync': true});
    expect(home.busy, isTrue);
    expect(sync.runs, 1);
    await add(home);
    home.savePreferences({'autoSync': false});
    release.complete();
    await tester.pump();
    expect(home.busy, isFalse);
    expect(home.status, isNot(contains('已同步')));
    expect(home.status, contains('1 待同步'));
    expect(home.status, contains('自动同步已关闭'));
    home.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump(const Duration(minutes: 2));
    expect(sync.runs, 1);
    await home.sync();
    expect(sync.runs, 2);
    expect(store.pending(), isEmpty);
  });

  testWidgets('手动模式下解决编辑冲突后保留待传，不隐式恢复自动同步', (tester) async {
    store.savePreferences({'autoSync': false});
    store.bind('family', 'epoch');
    final item = await store.add(
      name: '围巾',
      category: '衣橱',
      subcategory: '围巾',
      location: '',
      tags: [],
      purchasedOn: '',
    );
    await store.edit(
      id: item.id,
      expectedKey: item.editKey,
      name: '本机',
      category: '衣橱',
      subcategory: '围巾',
      location: '',
      tags: [],
      purchasedOn: '',
    );
    store.applyPage([
      {
        'seq': 1,
        'op_id': store.pending().first.opId,
        'revision': 1,
        'item': item.toJson(),
      },
      {
        'seq': 2,
        'op_id': const Uuid().v4(),
        'revision': 2,
        'item': {...item.toJson(), 'name': '主机'},
      },
    ], 2);
    final home = await start();
    expect(home.status, contains('1 需核对'));
    home.resolveConflict(
      id: item.id,
      remoteKey: home.conflicts[item.id]!.editKey,
      keepLocal: true,
    );
    expect(home.status, contains('1 待同步'));
    expect(home.status, isNot(contains('需核对')));
    await tester.pump(const Duration(minutes: 2));
    expect(sync.runs, 0);
    await home.sync();
    expect(store.pending(), isEmpty);
    expect(home.items.single.name, '本机');
  });

  testWidgets('关闭开关取消失败退避，手动失败不影响恢复后的首次 5 秒退避', (tester) async {
    var calls = 0;
    final loop = SyncLoop(() async {
      calls++;
      return false;
    });
    await loop.request();
    loop.automatic = false;
    await loop.resume();
    await loop.request();
    await tester.pump(const Duration(minutes: 2));
    expect(calls, 1);
    await loop.request(manual: true);
    await tester.pump(const Duration(minutes: 2));
    expect(calls, 2);
    loop.automatic = true;
    await loop.request();
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 4);
    loop.close();
  });
}
