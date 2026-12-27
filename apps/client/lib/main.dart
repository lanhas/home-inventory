import 'dart:async';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'bridge.dart';
import 'controller.dart';

void main() => runApp(const _NativeHost());

class _NativeHost extends StatefulWidget {
  const _NativeHost();
  @override
  State<_NativeHost> createState() => _NativeHostState();
}

class _NativeHostState extends State<_NativeHost> {
  InventoryBridge? bridge;
  String label = '正在打开家有…';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    try {
      final home = await LocalHome.open();
      if (!mounted) {
        home.dispose();
        return;
      }
      final service = InventoryBridge(home, (message) {
        unawaited(
          InventoryBridge.channel
              .invokeMethod<void>('deliver', message)
              .catchError((Object _) {
                /* Window closed during a reply. */
              }),
        );
      });
      bridge = service;
      await service.attach();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        label = bridge == null
            ? '无法打开本机物品库。请保留原目录，检查磁盘空间和权限后重试。'
            : Platform.isWindows
            ? '无法打开家有。请确认已安装 Microsoft Edge WebView2 运行时，再重新启动。'
            : '无法打开家有界面。请使用完整的应用安装包。';
      });
    }
  }

  @override
  void dispose() {
    bridge?.dispose();
    bridge?.home.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xfff9faf6),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            label,
            style: const TextStyle(fontSize: 17, color: Color(0xFF2B5746)),
          ),
        ),
      ),
    ),
  );
}
