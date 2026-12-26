import 'package:material_ui/material_ui.dart';

import 'controller.dart';
import 'ui/home_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    runApp(HomeApp(controller: await LocalHome.open()));
  } catch (_) {
    runApp(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Text(
                  '暂时无法打开本机物品库。请检查磁盘空间和应用权限后重新打开。为保护未同步的记录，请先保留应用数据。',
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
