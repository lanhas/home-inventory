import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/ui/home_app.dart';
import 'package:material_ui/material_ui.dart';

import 'local_ui_test.dart' show capture;

const _font = String.fromEnvironment('REVIEW_FONT');
const _output = String.fromEnvironment('REVIEW_DIR');

Future<LocalHome> _start(
  WidgetTester tester,
  Size size, {
  GlobalKey? boundary,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  final temp = Directory.systemTemp.createTempSync('outfit-ui-');
  final store = await tester.runAsync(() async {
    if (boundary != null && _font.isNotEmpty && _output.isNotEmpty) {
      final bytes = ByteData.sublistView(await File(_font).readAsBytes());
      for (final family in ['Ahem', 'Roboto', 'PingFang SC']) {
        await (FontLoader(family)..addFont(Future.value(bytes))).load();
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
    final db = await ItemStore.open(temp);
    for (final (name, sub) in [
      ('鲜牛奶', '乳品'),
      ('围巾', '围巾'),
      ('牛仔裤', '裤子'),
      ('针织衫', '上衣'),
    ]) {
      await db.add(
        name: name,
        category: sub == '乳品' ? '食品饮料' : '衣橱',
        subcategory: sub,
        location: sub == '乳品' ? '冰箱' : '主卧 / 衣柜',
        tags: sub == '上衣' ? ['秋冬'] : [],
        purchasedOn: '',
      );
    }
    return db;
  });
  // Construct directly with the temporary database. Do not call start(),
  // which would read the device pairing and start network synchronization.
  final home = LocalHome(store!, const FlutterSecureStorage());
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    home.dispose();
    temp.deleteSync(recursive: true);
  });
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: HomeApp(controller: home),
    ),
  );
  await tester.pumpAndSettle();
  return home;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.pumpAndSettle();
  await tester.ensureVisible(target.last);
  await tester.pumpAndSettle();
  await tester.tap(target.last);
  await tester.pumpAndSettle();
}

Finder _field(String key) => find.byKey(ValueKey(key));

void main() {
  testWidgets('小屏从衣物详情新建搭配，筛选、移除、保存后直达单品', (t) async {
    final home = await _start(t, const Size(320, 568));
    final ids = {for (final item in home.items) item.name: item.id};
    await _tap(t, find.text('全部物品'));
    await _tap(t, _field('item-${ids['围巾']}'));
    await _tap(t, find.text('用它搭配'));
    expect(find.textContaining('已选 1 件'), findsOneWidget);
    await _tap(t, find.text('保存搭配'));
    expect(find.text('请至少选择两件衣物'), findsOneWidget);
    await t.enterText(_field('outfit-search'), '秋冬');
    await t.pumpAndSettle();
    await _tap(t, _field('item-${ids['针织衫']}'));
    await _tap(t, find.text('保存搭配'));
    expect(find.text('请填写搭配名称'), findsOneWidget);
    await t.enterText(_field('outfit-name'), '  冬日通勤  ');
    await _tap(t, _field('remove-${ids['围巾']}'));
    await _tap(t, find.byTooltip('清空筛选'));
    await _tap(t, _field('item-${ids['牛仔裤']}'));
    await _tap(t, find.text('保存搭配'));
    expect(home.store.listOutfits().single.name, '冬日通勤');
    expect(home.outfits.single.itemIds, [ids['针织衫'], ids['牛仔裤']]);
    expect(home.store.pending(), hasLength(4));
    expect(find.textContaining('搭配仅保存在本机'), findsOneWidget);
    await _tap(t, _field('item-${ids['针织衫']}'));
    expect(find.text('物品详情'), findsOneWidget);
    expect(find.text('已有搭配'), findsOneWidget);
    await _tap(t, find.text('冬日通勤'));
    expect(find.text('编辑搭配'), findsOneWidget);
    await _tap(t, find.byTooltip('取消'));
    expect(home.outfits, hasLength(1));
  });

  testWidgets('桌面从侧栏创建、重命名换单品、取消和确认删除，原衣物不变', (t) async {
    final boundary = GlobalKey();
    final home = await _start(t, const Size(1280, 900), boundary: boundary);
    final ids = {for (final item in home.items) item.name: item.id};
    await _tap(t, find.text('我的搭配'));
    await _tap(t, find.text('新建搭配'));
    expect(find.text('鲜牛奶'), findsNothing);
    await _tap(t, find.text('针织衫'));
    await _tap(t, find.text('牛仔裤'));
    await t.enterText(_field('outfit-name'), '午后散步');
    await t.pumpAndSettle();
    if (_font.isNotEmpty && _output.isNotEmpty) {
      await capture(t, boundary, '$_output/outfit-editor.png');
    }
    await _tap(t, find.text('保存搭配'));
    final id = home.outfits.single.id;
    await _tap(t, find.byTooltip('编辑搭配'));
    await t.enterText(_field('outfit-name'), '冬日散步');
    await _tap(t, _field('item-${ids['针织衫']}'));
    await _tap(t, _field('item-${ids['围巾']}'));
    await _tap(t, find.text('保存搭配'));
    expect(home.outfits.single.id, id);
    expect(home.outfits.single.name, '冬日散步');
    expect(home.outfits.single.itemIds, [ids['牛仔裤'], ids['围巾']]);
    await _tap(t, find.byTooltip('删除搭配'));
    await _tap(t, find.text('取消'));
    expect(home.outfits, hasLength(1));
    await _tap(t, find.byTooltip('删除搭配'));
    await _tap(t, find.text('删除搭配'));
    expect(home.store.listOutfits(), isEmpty);
    expect(home.store.list(), hasLength(4));
    expect(home.store.pending(), hasLength(4));
  });

  testWidgets('衣橱入口可用，超长名称不能保存，取消后不留草稿', (t) async {
    final home = await _start(t, const Size(390, 844));
    await _tap(t, find.text('全部分类'));
    await _tap(t, find.text('衣橱'));
    await _tap(t, find.text('新建搭配'));
    await _tap(t, find.text('针织衫'));
    await _tap(t, find.text('牛仔裤'));
    await t.enterText(_field('outfit-name'), '春' * 121);
    await _tap(t, find.text('保存搭配'));
    expect(find.text('搭配名称最多 120 个字'), findsOneWidget);
    await _tap(t, find.byTooltip('取消'));
    expect(home.outfits, isEmpty);
  });
}
