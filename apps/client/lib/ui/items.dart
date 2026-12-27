import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../controller.dart';
import '../data/store.dart';
import 'design.dart';
import 'lookup.dart';

part 'outfits.dart';

class ItemGrid extends StatelessWidget {
  const ItemGrid({
    super.key,
    required this.items,
    required this.controller,
    this.recent = false,
    this.onOutfitSaved,
    this.selected,
    this.onSelect,
  }) : assert((selected == null) == (onSelect == null));

  final List<Item> items;
  final HomeController controller;
  final bool recent;
  final VoidCallback? onOutfitSaved;
  final Set<String>? selected;
  final ValueChanged<String>? onSelect;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.crossAxisExtent;
      final cols = width < 520
          ? 2
          : width < 720
          ? 3
          : recent && width >= 880
          ? 5
          : 4;
      final gap = width < 520 ? 12.0 : 18.0;
      final side = (width - (cols - 1) * gap) / cols;
      final textHeight = MediaQuery.textScalerOf(context).scale(15) * 3.4;
      return SliverGrid.builder(
        itemCount: recent && items.length > cols
            ? (cols == 2 ? items.length.clamp(0, 4) : cols)
            : items.length,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: 18,
          mainAxisExtent: side + 10 + textHeight,
        ),
        itemBuilder: (context, index) {
          final item = items[index];
          final place = item.location.isEmpty
              ? '未设位置'
              : item.location.replaceAll(RegExp(r'\s*[/＞>]\s*'), ' · ');
          final checked = selected?.contains(item.id);
          return InkWell(
            key: ValueKey('item-${item.id}'),
            onTap: checked != null
                ? () => onSelect!(item.id)
                : () => showDetail(
                    context,
                    controller,
                    item,
                    onOutfitSaved: onOutfitSaved,
                  ),
            borderRadius: BorderRadius.circular(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Stack(
                  children: [
                    AspectRatio(aspectRatio: 1, child: _Cover(item: item)),
                    if (checked == true)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(color: pine, width: 2),
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                        ),
                      ),
                    if (item.pending)
                      const Positioned(top: 8, left: 8, child: _Pending()),
                    if (checked != null)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Semantics(
                          checked: checked,
                          child: Container(
                            width: 23,
                            height: 23,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: checked ? pine : Colors.white,
                              border: Border.all(color: checked ? pine : line),
                            ),
                            child: checked
                                ? const Icon(
                                    Icons.check_rounded,
                                    size: 17,
                                    color: Colors.white,
                                  )
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 9),
                Text(
                  item.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    height: 1.4,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  place,
                  style: hintStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

class _Cover extends StatelessWidget {
  const _Cover({required this.item, this.detail = false});

  final Item item;
  final bool detail;

  @override
  Widget build(BuildContext context) {
    final path = item.photoPath;
    final placeholder = Center(
      child: Icon(
        categoryIcon(item.category),
        color: const Color(0xFF859984),
        size: 48,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: ColoredBox(
        color: const Color(0xFFEEF0E8),
        child: path == null || path.isEmpty
            ? placeholder
            : Image.file(
                File(path),
                fit: detail ? BoxFit.contain : BoxFit.cover,
                cacheWidth: detail ? 1200 : 540,
                errorBuilder: (_, _, _) => detail
                    ? const Center(child: Text('照片暂时无法打开', style: hintStyle))
                    : placeholder,
              ),
      ),
    );
  }
}

class _Pending extends StatelessWidget {
  const _Pending();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: cream,
      borderRadius: BorderRadius.circular(8),
    ),
    child: const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.cloud_upload_outlined, color: amber, size: 15),
        SizedBox(width: 5),
        Text('待同步', style: TextStyle(color: amber, fontSize: 12)),
      ],
    ),
  );
}

Future<void> showPhoto(BuildContext context, String path) => showDialog<void>(
  context: context,
  builder: (context) => Dialog.fullscreen(
    backgroundColor: const Color(0xFF17201B),
    child: SafeArea(
      child: Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(
            maxScale: 6,
            child: Image.file(
              File(path),
              fit: BoxFit.contain,
              cacheWidth: 1800,
              errorBuilder: (_, _, _) => const Center(
                child: Text('照片暂时无法打开', style: TextStyle(color: Colors.white)),
              ),
            ),
          ),
          Positioned(
            top: 10,
            right: 12,
            child: IconButton.filled(
              onPressed: () => Navigator.of(context).pop(),
              tooltip: '关闭图片',
              icon: const Icon(Icons.close),
            ),
          ),
        ],
      ),
    ),
  ),
);

Future<void> showDetail(
  BuildContext context,
  HomeController controller,
  Item item, {
  VoidCallback? onOutfitSaved,
}) => showDialog<void>(
  context: context,
  builder: (context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final current = controller.items.firstWhere(
        (i) => i.id == item.id,
        orElse: () => item,
      );
      return Panel(
        title: '物品详情',
        width: 730,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth > 570;
              final side = wide ? constraints.maxWidth * .44 : 205.0;
              final path = current.photoPath;
              final image = SizedBox.square(
                dimension: side,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _Cover(item: current, detail: true),
                    if (path != null) ...[
                      Positioned.fill(
                        child: Semantics(
                          button: true,
                          label: '查看大图',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => showPhoto(context, path),
                          ),
                        ),
                      ),
                      const Positioned(
                        right: 9,
                        bottom: 9,
                        child: IgnorePointer(
                          child: CircleAvatar(
                            radius: 15,
                            backgroundColor: Colors.white,
                            child: Icon(Icons.zoom_in, size: 18, color: pine),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
              final details = _Fields(
                item: current,
                outfits: controller.outfits.where(
                  (o) => o.itemIds.contains(current.id),
                ),
                compose: (outfit) async {
                  final saved = await showOutfitEditor(
                    context,
                    controller,
                    initial: current,
                    outfit: outfit,
                  );
                  if (!saved || !context.mounted) return;
                  Navigator.pop(context);
                  onOutfitSaved?.call();
                },
              );
              return wide
                  ? Row(
                      children: [
                        image,
                        const SizedBox(width: 26),
                        Expanded(child: details),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: image),
                        const SizedBox(height: 20),
                        details,
                      ],
                    );
            },
          ),
        ],
      );
    },
  ),
);

class _Fields extends StatelessWidget {
  const _Fields({
    required this.item,
    required this.compose,
    required this.outfits,
  });
  final Item item;
  final Iterable<Outfit> outfits;
  final ValueChanged<Outfit?> compose;

  @override
  Widget build(BuildContext context) {
    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 78, child: Text(label, style: hintStyle)),
          Expanded(child: value),
        ],
      ),
    );
    final created = DateTime.tryParse(item.createdAt)?.toLocal();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          [
            item.category,
            item.subcategory,
          ].where((v) => v.isNotEmpty).join(' / '),
          style: hintStyle,
        ),
        const SizedBox(height: 6),
        SelectableText(item.name, style: titleStyle),
        const SizedBox(height: 10),
        if (item.pending)
          const _Pending()
        else
          const Text('●  已同步', style: TextStyle(color: pine, fontSize: 13)),
        const Divider(height: 28),
        row(
          '存放位置',
          SelectableText(item.location.isEmpty ? '未设位置' : item.location),
        ),
        row('购买日期', Text(item.purchasedOn.isEmpty ? '未知' : item.purchasedOn)),
        if (created != null)
          row('入库时间', Text(created.toString().substring(0, 16))),
        if (item.tags.isNotEmpty)
          row(
            '标签',
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in item.tags)
                  Container(
                    decoration: BoxDecoration(
                      color: sage,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    child: Text(
                      tag,
                      style: const TextStyle(color: pine, fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),
        if (item.photoHash.isNotEmpty && item.photoPath == null)
          const WarningText('照片尚未下载，连接家庭主机后重试同步。'),
        if (item.category == '衣橱') ...[
          if (outfits.isNotEmpty)
            row(
              '已有搭配',
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final outfit in outfits)
                    ActionChip(
                      label: Text(outfit.name, overflow: TextOverflow.ellipsis),
                      onPressed: () => compose(outfit),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => compose(null),
            icon: const Icon(Icons.layers_outlined, size: 18),
            label: const Text('用它搭配'),
          ),
        ],
      ],
    );
  }
}
