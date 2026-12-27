import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../controller.dart';
import '../updates/config.dart';
import '../updates/github.dart';
import '../updates/platform.dart';
import '../updates/release.dart';
import 'design.dart';

enum _Step {
  checking,
  access,
  current,
  available,
  downloading,
  ready,
  installing,
  failed,
}

class UpdatePanel extends StatefulWidget {
  const UpdatePanel({super.key, required this.home, required this.platform});
  final HomeController home;
  final UpdatePlatform platform;

  @override
  State<UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends State<UpdatePanel> {
  final _token = TextEditingController();
  var _step = _Step.checking;
  String? _problem;
  ReleaseSource? _source;
  ReleaseChecker? _checker;
  Release? _release;
  File? _archive;
  Directory? _session;
  bool _saved = false;
  int _received = 0;
  bool get _busy =>
      _step == _Step.checking ||
      _step == _Step.downloading ||
      _step == _Step.installing;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  @override
  void dispose() {
    _source?.close();
    _token.dispose();
    if (_step != _Step.installing) unawaited(_discard());
    super.dispose();
  }

  Future<void> _discard() async {
    final old = _session;
    _session = null;
    _archive = null;
    if (old == null) return;
    try {
      await old.delete(recursive: true);
    } on FileSystemException {
      // A cancelled write can still be closing. Stale sessions expire later.
    }
  }

  void _change(_Step step, [String? issue]) {
    if (!mounted) return;
    setState(() {
      _step = step;
      _problem = issue;
    });
  }

  Future<void> _check({String? save}) async {
    _source?.close();
    _change(_Step.checking);
    try {
      await _discard();
      if (save != null) {
        if (save.contains(RegExp(r'\s'))) {
          throw const UpdateError('授权内容含空白，请重新粘贴。');
        }
        await widget.platform.saveAccess(save);
        if (!mounted) return;
        _token.clear();
      }
      final access = await widget.platform.readAccess();
      if (!mounted) return;
      _saved = access != null && access.isNotEmpty;
      if (!_saved) {
        _change(_Step.access);
        return;
      }
      _source = widget.platform.source(access!);
      _checker = widget.platform.checker(_source!);
      _release = await _checker!.check();
      _change(_release == null ? _Step.current : _Step.available);
    } catch (e) {
      _change(
        _Step.failed,
        e is UpdateError ? e.message : '无法检查更新，请检查网络和系统凭据权限。',
      );
    }
  }

  Future<void> _download() async {
    final release = _release!;
    _received = 0;
    _change(_Step.downloading);
    try {
      final folder = await widget.platform.createSession();
      _session = folder;
      if (!mounted) {
        await _discard();
        return;
      }
      _archive = await _checker!.download(release, folder, (bytes) {
        if (mounted) setState(() => _received = bytes);
      });
      _change(_Step.ready);
    } catch (e) {
      await _discard();
      _change(_Step.failed, e is UpdateError ? e.message : '下载失败，请检查网络和可用空间。');
    }
  }

  Future<void> _install() async {
    if (widget.home.busy) {
      _change(_step, '正在同步，请稍后再安装。');
      return;
    }
    final previous = _step;
    _change(_Step.installing);
    try {
      await widget.platform.install(_release!, _archive);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      _change(previous, switch (e) {
        UpdateError() => e.message,
        MissingPluginException() => '当前构建不含更新程序，请使用正式发行包。',
        PlatformException() => '未能完成安装。请确认应用所在目录可写，或稍后重试。',
        _ => '安装未完成，请重新检查更新。',
      });
    }
  }

  Widget _accessForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('连接私有发布库', style: TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      const Text(
        '首次使用请在 GitHub 创建仅限 lanhas/home-inventory 的细粒度令牌，将 Contents 设为只读。授权仅保存在本机系统凭据库中。',
        style: hintStyle,
      ),
      const SizedBox(height: 14),
      TextField(
        key: const ValueKey('update-token'),
        controller: _token,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(labelText: 'GitHub 只读令牌'),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _token.text.trim().isEmpty
            ? null
            : () => _check(save: _token.text.trim()),
        child: const Text('保存并检查更新'),
      ),
      if (_saved)
        TextButton(
          onPressed: () => _check(save: ''),
          child: const Text('移除本机更新授权'),
        ),
    ],
  );

  String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final r = _release;
    final isIos = r?.target == UpdateTarget.ios;
    final title = switch (_step) {
      _Step.checking => '正在检查更新…',
      _Step.current => '已是最新版本',
      _Step.available => '发现新版本 ${r!.version}',
      _Step.downloading => '正在下载 ${r!.version}',
      _Step.ready => '更新已就绪',
      _Step.installing => isIos ? '正在打开更新页面…' : '正在安装，即将重启…',
      _Step.failed => '检查或下载未完成',
      _Step.access => '检查更新',
    };
    return Panel(
      title: title,
      busy: _busy,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: mist,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.system_update_alt_rounded,
                color: pine,
                size: 26,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '家有',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Text(
                      '当前版本 $appVersion · 构建 $appBuild',
                      style: hintStyle,
                    ),
                    if (r != null &&
                        (_step == _Step.ready ||
                            _step == _Step.available ||
                            _step == _Step.downloading))
                      Text(
                        '新版本 ${r.version}${isIos ? '' : ' · ${_mb(r.size)} MB'}',
                        style: hintStyle,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (_step == _Step.access) _accessForm(),
        if (_busy) ...[
          LinearProgressIndicator(
            value: _step == _Step.downloading ? _received / r!.size : null,
          ),
          if (_step == _Step.downloading) ...[
            const SizedBox(height: 8),
            Text('${_mb(_received)} / ${_mb(r!.size)} MB', style: hintStyle),
            TextButton(
              onPressed: () => _source?.close(),
              child: const Text('取消下载'),
            ),
          ],
          if (_step == _Step.checking)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
        ],
        if (_step == _Step.available || _step == _Step.ready) ...[
          if (r!.notes.isNotEmpty) ...[
            const Text('本次更新', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(r.notes, style: fieldStyle),
            const SizedBox(height: 14),
          ],
          if (_step == _Step.ready)
            const Padding(
              padding: EdgeInsets.only(bottom: 14),
              child: Text('安装包校验通过。重启后会保留本机物品和待同步记录。', style: hintStyle),
            ),
          FilledButton(
            onPressed: (_step == _Step.ready || isIos) ? _install : _download,
            child: Text(
              isIos
                  ? (r.storeLink!.host == 'testflight.apple.com'
                        ? '前往 TestFlight 更新'
                        : '前往 App Store 更新')
                  : _step == _Step.ready
                  ? '安装并重启'
                  : '下载更新',
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('稍后再说'),
          ),
        ],
        if (_problem != null) WarningText(_problem!),
        if (_step == _Step.failed || _step == _Step.current)
          FilledButton(onPressed: () => _check(), child: const Text('重新检查')),
        if (!_busy && _step != _Step.access)
          TextButton(
            onPressed: () => _change(_Step.access),
            child: const Text('管理更新授权'),
          ),
      ],
    );
  }
}
