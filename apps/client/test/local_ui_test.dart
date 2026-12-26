import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/controller.dart';
import 'package:home_inventory/data/store.dart';
import 'package:home_inventory/ui/home_app.dart';
import 'package:material_ui/material_ui.dart';
import 'dart:ui' as ui;

Future<void> capture(WidgetTester tester, GlobalKey key, String file) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(file).writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  testWidgets('通过正式表单离线保存，重开本地数据库后在首页查到同一条物品', (tester) async {
    const font = String.fromEnvironment('REVIEW_FONT');
    const output = String.fromEnvironment('REVIEW_DIR');
    if (font.isNotEmpty && output.isNotEmpty) {
      await tester.runAsync(() async {
        final bytes = ByteData.sublistView(await File(font).readAsBytes());
        for (final family in ['Ahem', 'Roboto', 'PingFang SC']) {
          await (FontLoader(family)..addFont(Future.value(bytes))).load();
        }
        await (FontLoader(
          'MaterialIcons',
        )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      });
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    final temp = Directory.systemTemp.createTempSync('home-real-ui-');
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      temp.deleteSync(recursive: true);
    });
    Future<LocalHome> open() async {
      final store = await tester.runAsync(() => ItemStore.open(temp));
      return LocalHome(store!, const FlutterSecureStorage());
    }

    final key = GlobalKey();
    final first = await open();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: HomeApp(controller: first),
      ),
    );
    await tester.pumpAndSettle();
    if (font.isNotEmpty && output.isNotEmpty) {
      await capture(tester, key, '$output/first-launch.png');
    }
    for (final label in ['全部分类', '衣橱', '围巾', '新增']) {
      final control = find.text(label).last;
      await tester.ensureVisible(control);
      await tester.tap(control);
      await tester.pumpAndSettle();
    }
    await tester.enterText(find.byKey(const ValueKey('item-name')), '亚麻围巾');
    await tester.enterText(
      find.byKey(const ValueKey('item-place')),
      '主卧 / 衣柜 / 上层',
    );
    await tester.enterText(find.byKey(const ValueKey('item-tags')), '秋冬 通勤');
    await tester.tap(find.text('保存物品'));
    await tester.pumpAndSettle();
    final id = first.items.single.id;
    expect(first.items.single.subcategory, '围巾');
    expect(first.items.single.pending, isTrue);
    expect(first.store.pending().single.item.tags, ['秋冬', '通勤']);
    await tester.pumpWidget(const SizedBox.shrink());
    first.dispose();
    final second = await open();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: HomeApp(controller: second),
      ),
    );
    await tester.pumpAndSettle();
    expect(second.items.single.id, id);
    expect(second.items.single.pending, isTrue);
    await tester.tap(find.text('我的围巾放哪了？'));
    await tester.pumpAndSettle();
    expect(find.text('亚麻围巾在主卧 / 衣柜 / 上层。'), findsOneWidget);
    if (font.isNotEmpty && output.isNotEmpty) {
      await capture(tester, key, '$output/offline-query.png');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    second.dispose();
  });
}
