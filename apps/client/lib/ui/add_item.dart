import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../catalog.dart';
import '../controller.dart';
import 'design.dart';
import 'items.dart';

typedef PhotoPicker = Future<XFile?> Function(ImageSource source);

Future<XFile?> _pickPhotoFile(ImageSource source) => ImagePicker().pickImage(
  source: source,
  maxWidth: Platform.isIOS ? 2400 : null,
  imageQuality: Platform.isIOS ? 92 : null,
  requestFullMetadata: false,
);

Future<bool?> showAddItem(
  BuildContext context,
  HomeController controller, {
  String? category,
  String? subcategory,
  String? location,
  PhotoPicker picker = _pickPhotoFile,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _AddItem(controller, category, subcategory, location, picker),
);

class _AddItem extends StatefulWidget {
  const _AddItem(
    this.controller,
    this.category,
    this.subcategory,
    this.location,
    this.picker,
  );
  final PhotoPicker picker;
  final HomeController controller;
  final String? category;
  final String? subcategory;
  final String? location;

  @override
  State<_AddItem> createState() => _AddItemState();
}

class _AddItemState extends State<_AddItem> {
  final _name = TextEditingController();
  final _tags = TextEditingController();
  late final _location = TextEditingController(text: widget.location);
  late String _category = widget.category ?? '其他物品';
  late String _sub = widget.subcategory ?? catalog[_category]!.first;
  DateTime? _date;
  String? _photo;
  String? _photoError;
  String? _error;
  bool _saving = false;
  bool _picking = false;
  bool _badName = false;

  @override
  void dispose() {
    _name.dispose();
    _tags.dispose();
    _location.dispose();
    super.dispose();
  }

  Future<void> _pick(ImageSource source) async {
    if (_picking || _saving) return;
    setState(() {
      _picking = true;
      _photoError = null;
    });
    try {
      final file = await widget.picker(source);
      if (file != null && mounted) {
        setState(() => _photo = file.path);
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      _photoError = error.code.contains('access')
          ? '请在系统设置里允许家有访问相机或相册。'
          : '无法读取照片，请重新选择或换一张图片。';
    } catch (_) {
      if (mounted) _photoError = '暂时无法打开相机或图片，请重试。';
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _chooseDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date ?? DateTime.now(),
      firstDate: DateTime(1900),
      lastDate: DateTime.now(),
      helpText: '购买日期',
    );
    if (selected != null && mounted) setState(() => _date = selected);
  }

  String get _dateText => _date?.toIso8601String().substring(0, 10) ?? '';

  Future<void> _save() async {
    if (_saving || _picking) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() {
        _badName = true;
        _error = '请填写物品名称';
      });
      return;
    }
    final tags = _tags.text
        .split(RegExp(r'[\s,，、]+'))
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.controller.add(
        name: name,
        category: _category,
        subcategory: _sub,
        location: _location.text.trim(),
        tags: tags,
        purchasedOn: _dateText,
        photoPath: _photo,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e is FormatException
              ? e.message
              : e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Widget _pickPhoto() {
    final mobile = Platform.isIOS;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5EE),
        border: Border.all(color: const Color(0xFFCFDECE)),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        children: [
          if (_photo != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: GestureDetector(
                  onTap: () => showPhoto(context, _photo!),
                  child: Image.file(
                    File(_photo!),
                    height: 100,
                    cacheWidth: 500,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) =>
                        const WarningText('图片无法预览，请换一张。'),
                  ),
                ),
              ),
            ),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (mobile)
                TextButton.icon(
                  onPressed: () => _pick(ImageSource.camera),
                  icon: const Icon(Icons.camera_alt_outlined, size: 20),
                  label: const Text('拍照'),
                ),
              TextButton.icon(
                onPressed: () => _pick(ImageSource.gallery),
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
                label: Text(
                  mobile
                      ? '从相册选'
                      : _photo == null
                      ? '选择图片'
                      : '更换图片',
                ),
              ),
              if (_photo != null)
                IconButton(
                  tooltip: '移除图片',
                  icon: const Icon(Icons.delete_outline, size: 19),
                  onPressed: () => setState(() => _photo = null),
                ),
            ],
          ),
          Text(
            _photo == null ? '可选一张实物照片或订单截图' : '照片将在家庭设备间共享，订单请先遮住个人信息。',
            textAlign: TextAlign.center,
            style: hintStyle,
          ),
          if (_photoError != null) WarningText(_photoError!),
        ],
      ),
    );
  }

  Widget _select(
    String label,
    String value,
    Iterable<String> choices,
    ValueChanged<String> onChange,
  ) => Captioned(
    label,
    DropdownButtonFormField<String>(
      key: ValueKey('$label/$value'),
      initialValue: value,
      isExpanded: true,
      menuMaxHeight: 360,
      decoration: const InputDecoration(
        contentPadding: EdgeInsets.symmetric(horizontal: 11, vertical: 13),
      ),
      items: [
        for (final name in choices)
          DropdownMenuItem(
            value: name,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: fieldStyle,
            ),
          ),
      ],
      onChanged: (selected) {
        if (selected != null) setState(() => onChange(selected));
      },
    ),
  );

  @override
  Widget build(BuildContext context) => Panel(
    title: '新增物品',
    busy: _saving || _picking,
    footer: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_error != null) WarningText(_error!),
        Row(
          children: [
            Expanded(
              child: Text(
                widget.controller.paired ? '先存本机，联网后同步' : '先存本机，配对后同步',
                style: hintStyle,
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.icon(
              onPressed: _saving || _picking ? null : _save,
              icon: const Icon(Icons.check, size: 18),
              label: Text(_saving ? '保存中' : '保存物品'),
            ),
          ],
        ),
      ],
    ),
    children: [
      AbsorbPointer(
        absorbing: _saving || _picking,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _pickPhoto(),
            Captioned(
              '物品名称 *',
              TextField(
                key: const ValueKey('item-name'),
                controller: _name,
                textInputAction: TextInputAction.next,
                style: fieldStyle,
                onChanged: (value) {
                  if (_badName && value.trim().isNotEmpty) {
                    setState(() {
                      _error = null;
                      _badName = false;
                    });
                  }
                },
                decoration: const InputDecoration(hintText: '比如，浅灰色羊绒围巾'),
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _select('分类', _category, catalog.keys, (selected) {
                    _category = selected;
                    _sub = catalog[selected]!.first;
                  }),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _select(
                    '子类',
                    _sub,
                    catalog[_category]!,
                    (selected) => _sub = selected,
                  ),
                ),
              ],
            ),
            Captioned(
              '存放位置',
              TextField(
                key: const ValueKey('item-place'),
                controller: _location,
                style: fieldStyle,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(hintText: '房间 / 柜子 / 层或收纳盒'),
              ),
            ),
            Captioned(
              '购买日期',
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _chooseDate,
                      icon: const Icon(Icons.calendar_today_outlined, size: 17),
                      label: Text(_date == null ? '选择日期' : _dateText),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: Colors.white,
                        alignment: Alignment.centerLeft,
                      ),
                    ),
                  ),
                  if (_date != null)
                    IconButton(
                      onPressed: () => setState(() => _date = null),
                      tooltip: '清空日期',
                      icon: const Icon(Icons.close, size: 18),
                    ),
                ],
              ),
            ),
            Captioned(
              '标签',
              TextField(
                key: const ValueKey('item-tags'),
                controller: _tags,
                style: fieldStyle,
                decoration: const InputDecoration(hintText: '用空格或逗号分隔'),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}
