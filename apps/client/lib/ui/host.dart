import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../controller.dart';
import 'design.dart';
import 'items.dart';

class SyncStatus extends StatelessWidget {
  const SyncStatus(this.controller, {super.key});
  final HomeController controller;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.circle, size: 8, color: controller.online ? pine : amber),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          controller.status,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: controller.online ? pine : amber,
            fontSize: 12,
          ),
        ),
      ),
    ],
  );
}

Future<void> showHost(BuildContext context, HomeController controller) =>
    showDialog<void>(context: context, builder: (_) => _HostPanel(controller));

class _HostPanel extends StatefulWidget {
  const _HostPanel(this.controller);
  final HomeController controller;

  @override
  State<_HostPanel> createState() => _HostPanelState();
}

class _HostPanelState extends State<_HostPanel> {
  final _code = TextEditingController();
  String? _error;
  bool _working = false;
  bool _changeAddress = false;
  bool _auditing = false;
  String? _auditResult;

  String _clock(DateTime date) => MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true);

  Future<void> _verify() async {
    if (_working || widget.controller.busy) return;
    setState(() {
      _auditing = _working = true;
      _error = _auditResult = null;
    });
    try {
      final report = await widget.controller.audit();
      if (!mounted) return;
      final summary = switch ((report.records, report.photos)) {
        (0, _) => '本机和主机均为空库，尚无物品或图片可验证。',
        (_, 0) => '${report.records} 条物品一致，暂无图片可验证（变更序号 ${report.seq}）。',
        _ =>
          '${report.records} 条物品、${report.photos} 张独立图片一致（变更序号 ${report.seq}）。',
      };
      _auditResult = '${_clock(DateTime.now())} 核对完成 · $summary';
    } catch (e) {
      if (mounted) _error = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) {
        setState(() {
          _auditing = _working = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final value = data?.text?.trim();
      if (value == null || value.isEmpty) {
        setState(() => _error = '剪贴板里没有文字。请先复制主机上的配对码。');
        return;
      }
      _code.text = value;
      setState(() => _error = null);
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取剪贴板，请手动粘贴。');
    }
  }

  Future<void> _connect() async {
    final controller = widget.controller;
    if (_working || controller.busy) return;
    if ((!controller.paired || _changeAddress) && _code.text.trim().isEmpty) {
      setState(() => _error = '请先粘贴配对码');
      return;
    }
    setState(() {
      _working = true;
      _error = null;
      _auditResult = null;
    });
    try {
      if (controller.paired && !_changeAddress) {
        await controller.sync();
      } else {
        await controller.pair(_code.text.trim());
        if (mounted) {
          _code.clear();
          _changeAddress = false;
        }
      }
    } catch (e) {
      if (mounted) {
        _error = e is FormatException
            ? e.message
            : e.toString().replaceFirst('Exception: ', '');
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final pending = controller.items.where((item) => item.pending).toList();
        final disabled = _working || controller.busy;
        return Panel(
          title: '家庭主机',
          busy: _working,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: mist,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  const Icon(Icons.dns_outlined, size: 24, color: pine),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(
                          controller.address ?? '仅保存在这台设备上',
                          style: fieldStyle,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          controller.status,
                          style: hintStyle.copyWith(
                            color: controller.online ? pine : amber,
                          ),
                        ),
                        if (controller.lastSync case final last?)
                          Text(
                            '最近同步 ${_clock(last)} · 本机 ${controller.items.length} 条物品',
                            style: hintStyle,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (controller.paired)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: disabled
                      ? null
                      : () => setState(() {
                          _changeAddress = !_changeAddress;
                          _code.clear();
                          _error = null;
                        }),
                  icon: Icon(
                    _changeAddress ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  label: const Text('更新同一主机的地址'),
                ),
              ),
            if (!controller.paired || _changeAddress) ...[
              const Text(
                '连接同一局域网，在家庭主机上生成一次性配对码。复制以 jia1. 开头的完整内容，粘贴到这里。',
                style: hintStyle,
              ),
              Captioned(
                '配对码',
                TextField(
                  key: const ValueKey('pair-code'),
                  controller: _code,
                  enableSuggestions: false,
                  autocorrect: false,
                  obscureText: true,
                  enabled: !disabled,
                  decoration: InputDecoration(
                    hintText: 'jia1.…',
                    suffixIcon: IconButton(
                      tooltip: '粘贴配对码',
                      onPressed: _paste,
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                    ),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _changeAddress
                    ? '仅用于家庭主机地址变动。请在原主机生成新配对码，本机记录会保留。'
                    : '配对后，本机物品和照片将同步到家庭主机。其他已配对设备也能看到这些记录。',
                style: hintStyle,
              ),
              const SizedBox(height: 14),
            ],
            FilledButton.icon(
              onPressed: disabled ? null : _connect,
              icon: Icon(controller.paired ? Icons.sync : Icons.link, size: 20),
              label: Text(
                _changeAddress
                    ? (disabled ? '更新中…' : '更新地址并同步')
                    : controller.paired
                    ? (disabled && !_auditing ? '同步中…' : '立即同步')
                    : (disabled ? '连接中…' : '配对并同步'),
              ),
            ),
            if (controller.paired && !_changeAddress) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: disabled ? null : _verify,
                icon: const Icon(Icons.fact_check_outlined, size: 18),
                label: Text(_auditing ? '正在核对…' : '核对数据'),
              ),
              const SizedBox(height: 6),
              Text(
                _auditResult ?? '只读核对本机和主机的物品与完整图片。搭配仅保存在本机。',
                style: _auditResult == null
                    ? hintStyle
                    : hintStyle.copyWith(color: pine),
              ),
            ],
            if (_error != null) WarningText(_error!),
            const Divider(height: 36),
            Text(
              '本机待同步 · ${pending.length} 条',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            if (pending.isEmpty) const Text('目前没有待上传的物品。', style: hintStyle),
            for (final item in pending)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(categoryIcon(item.category), color: pine),
                title: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  item.location.isEmpty ? item.category : item.location,
                  style: hintStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right, size: 18),
                onTap: () => showDetail(context, controller, item),
              ),
          ],
        );
      },
    );
  }
}
