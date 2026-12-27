import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/sync.dart' show InventoryAudit, SyncFailure;
import 'package:home_inventory/ui/home_app.dart';
import 'package:home_inventory/ui/add_item.dart';
import 'package:flutter/services.dart';
import 'package:home_inventory/ui/lookup.dart';

const scarf = Item(
  id: '1',
  name: '格纹羊毛围巾',
  category: '衣橱',
  subcategory: '围巾',
  location: '主卧 / 衣柜',
  tags: ['冬季', '通勤'],
  purchasedOn: '2025-11-18',
  pending: true,
);
const milk = Item(
  id: '2',
  name: '鲜牛奶',
  category: '食品饮料',
  subcategory: '乳品',
  location: '厨房 / 冰箱',
);

class _Controller extends HomeController {
  _Controller([List<Item> initial = const []]) : items = [...initial];

  @override
  final List<Item> items;
  @override
  bool paired = false;
  @override
  bool busy = false;
  @override
  bool online = false;
  @override
  String? address;
  @override
  String get status => online ? '主机在线' : '未配对';
  int retries = 0;
  String? lastCode;
  bool reject = false;
  InventoryAudit report = const InventoryAudit(0, 0, 0);

  @override
  Future<InventoryAudit> audit() async {
    if (reject) throw const SyncFailure('核对时主机记录有变化，请同步后重试');
    return report;
  }

  @override
  DateTime? get lastSync => paired ? DateTime(2026, 12, 27, 14, 23) : null;

  @override
  Future<void> add({
    required String name,
    required String category,
    required String subcategory,
    required String location,
    required List<String> tags,
    required String purchasedOn,
    String? photoPath,
  }) async {
    if (reject) throw const FormatException('物品保存失败');
    items.insert(
      0,
      Item(
        id: 'new',
        name: name,
        category: category,
        subcategory: subcategory,
        location: location,
        tags: tags,
        purchasedOn: purchasedOn,
        photoPath: photoPath,
        pending: true,
      ),
    );
    notifyListeners();
  }

  @override
  Future<void> pair(String code) async {
    if (code == 'bad') throw Exception('配对码无效');
    lastCode = code;
    paired = online = true;
    address = 'https://home.local';
    notifyListeners();
  }

  @override
  Future<void> sync() async {
    retries++;
    notifyListeners();
  }
}

Future<void> _load(
  WidgetTester t,
  _Controller controller, {
  Size size = const Size(390, 844),
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
    controller.dispose();
  });
  await t.pumpWidget(HomeApp(controller: controller));
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String text) async {
  final target = find.text(text).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Finder _input(String key) => find.byKey(ValueKey(key));

void main() {
  test('本地查询支持首页示例、多条件、标签、日期与位置', () {
    const items = [scarf, milk];
    for (final query in [
      '我的围巾放哪了？',
      '有哪些衣服？',
      '衣橱 冬季',
      '我有哪些冬天能穿的衣服？',
      '2025-11-18',
      '通勤',
    ]) {
      expect(lookup(items, query), [scarf], reason: query);
    }
    expect(lookup(items, '冰箱里有什么？'), [milk]);
    expect(lookup(items, '冰箱里有哪些食物？'), [milk]);
    expect(lookup(items, '？？？'), isEmpty);
    expect(lookup(items, '不存在'), isEmpty);
  });

  testWidgets('手机分类里新增，保留子类、位置、标签和待同步标记', (t) async {
    final c = _Controller();
    await _load(t, c);
    await _tap(t, '全部分类');
    await _tap(t, '衣橱');
    await _tap(t, '帽子');
    await _tap(t, '新增');
    await _tap(t, '保存物品');
    expect(find.text('请填写物品名称'), findsOneWidget);
    expect(c.items, isEmpty);
    await t.enterText(_input('item-name'), '  灰色毛线帽  ');
    await t.enterText(_input('item-place'), '玄关 / 鞋柜');
    await t.enterText(_input('item-tags'), '冬季、 冬季，通勤');
    await _tap(t, '保存物品');
    expect(c.items.single.category, '衣橱');
    expect(c.items.single.subcategory, '帽子');
    expect(c.items.single.purchasedOn, isEmpty);
    expect(c.items.single.tags, ['冬季', '通勤']);
    expect(find.text('待同步'), findsOneWidget);
    await _tap(t, '灰色毛线帽');
    expect(find.text('物品详情'), findsOneWidget);
    expect(find.text('玄关 / 鞋柜'), findsOneWidget);
    expect(find.text('未知'), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    await _tap(t, '存放位置');
    await _tap(t, '玄关 / 鞋柜');
    expect(find.text('灰色毛线帽'), findsOneWidget);
  });

  testWidgets('退出图片选择或拒绝相机权限时保留草稿', (t) async {
    final c = _Controller();
    addTearDown(c.dispose);
    var calls = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAddItem(
                context,
                c,
                picker: (_) async {
                  calls++;
                  if (calls == 1) return null;
                  throw PlatformException(code: 'photo_access_denied');
                },
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await _tap(t, '打开');
    await t.enterText(_input('item-name'), '亚麻衬衫');
    await _tap(t, '选择图片');
    expect(find.text('亚麻衬衫'), findsOneWidget);
    await _tap(t, '选择图片');
    expect(find.textContaining('系统设置'), findsOneWidget);
    expect(find.text('亚麻衬衫'), findsOneWidget);
    await _tap(t, '保存物品');
    expect(c.items.single.name, '亚麻衬衫');
    expect(c.items.single.photoPath, isNull);
  });

  testWidgets('小屏本机查询、重新查询与空结果', (t) async {
    await _load(t, _Controller([scarf, milk]), size: const Size(320, 568));
    await _tap(t, '我的围巾放哪了？');
    expect(find.text('格纹羊毛围巾在主卧 / 衣柜。'), findsOneWidget);
    expect(find.text('鲜牛奶'), findsNothing);
    await t.enterText(_input('ask'), '笔记本');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.textContaining('没有找到对应记录'), findsOneWidget);
    await _tap(t, '重新查找');
    expect(find.text('最近新增'), findsOneWidget);
    await _tap(t, '全部物品');
    expect(find.text('格纹羊毛围巾'), findsOneWidget);
    await t.enterText(find.byType(TextField), '冰箱');
    await t.pumpAndSettle();
    expect(find.text('鲜牛奶'), findsOneWidget);
    expect(find.text('格纹羊毛围巾'), findsNothing);
  });

  testWidgets('桌面配对、失败重试与更新主机地址', (t) async {
    final c = _Controller([scarf]);
    await _load(t, c, size: const Size(1360, 900));
    await _tap(t, '家庭主机');
    expect(find.text('核对数据'), findsNothing);
    expect(find.text('本机待同步 · 1 条'), findsOneWidget);
    await t.enterText(_input('pair-code'), 'bad');
    await _tap(t, '配对并同步');
    expect(find.text('配对码无效'), findsOneWidget);
    await t.enterText(_input('pair-code'), '  jia1.first  ');
    await _tap(t, '配对并同步');
    expect(c.lastCode, 'jia1.first');
    await _tap(t, '立即同步');
    expect(c.retries, 1);
    await _tap(t, '更新同一主机的地址');
    await t.enterText(_input('pair-code'), 'jia1.next');
    await _tap(t, '更新地址并同步');
    expect(c.lastCode, 'jia1.next');
    expect(c.items, [scarf]);
  });

  testWidgets('只读核对区分空库、无照片和有照片，失败后撤下旧结论', (t) async {
    final c = _Controller()..paired = true;
    await _load(t, c, size: const Size(1000, 750));
    await _tap(t, '家庭主机');
    expect(find.textContaining('最近同步 14:23'), findsOneWidget);
    await _tap(t, '核对数据');
    expect(find.textContaining('均为空库'), findsOneWidget);
    c.report = const InventoryAudit(2, 0, 2);
    await _tap(t, '核对数据');
    expect(find.textContaining('暂无图片可验证'), findsOneWidget);
    c.report = const InventoryAudit(3, 2, 3);
    await _tap(t, '核对数据');
    expect(find.textContaining('3 条物品、2 张独立图片一致'), findsOneWidget);
    c.reject = true;
    await _tap(t, '核对数据');
    expect(find.textContaining('核对时主机记录有变化'), findsOneWidget);
    expect(find.textContaining('核对完成'), findsNothing);
    expect(c.retries, 0);
  });

  testWidgets('选择购买日写入独立日期字段', (t) async {
    final c = _Controller();
    await _load(t, c);
    await _tap(t, '新增');
    await t.enterText(_input('item-name'), '薄荷');
    final today = DateTime.now().toIso8601String().substring(0, 10);
    await _tap(t, '选择日期');
    final datePicker = find.byType(DatePickerDialog);
    expect(datePicker, findsOneWidget);
    final ok = MaterialLocalizations.of(t.element(datePicker)).okButtonLabel;
    await _tap(t, ok);
    expect(find.text(today), findsOneWidget);
    await _tap(t, '保存物品');
    expect(c.items.single.purchasedOn, today);
  });

  testWidgets('横屏键盘弹出时可以继续填写长位置并保存', (t) async {
    final c = _Controller();
    await _load(t, c, size: const Size(640, 360));
    await _tap(t, '新增');
    await t.enterText(_input('item-name'), '毛衣');
    addTearDown(t.view.resetViewInsets);
    t.view.viewInsets = const FakeViewPadding(bottom: 205);
    await t.pumpAndSettle();
    final place = '储物间 / 收纳箱' * 20;
    await t.ensureVisible(_input('item-place'));
    await t.pumpAndSettle();
    await t.enterText(_input('item-place'), place);
    await t.pumpAndSettle();
    await _tap(t, '保存物品');
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(c.items.single.location, place);
    await _tap(t, '存放位置');
    await _tap(t, place);
    expect(find.text('毛衣'), findsOneWidget);
  });

  testWidgets('新增失败保留输入，重试可用默认分类创建', (t) async {
    final c = _Controller()..reject = true;
    await _load(t, c, size: const Size(980, 620));
    await _tap(t, '新增物品');
    await t.enterText(_input('item-name'), '猫咪水杯');
    await _tap(t, '保存物品');
    expect(find.text('物品保存失败'), findsOneWidget);
    expect(find.text('猫咪水杯'), findsOneWidget);
    c.reject = false;
    await _tap(t, '保存物品');
    expect(c.items.single.category, '其他物品');
    expect(c.items.single.subcategory, '待整理');
  });
}
