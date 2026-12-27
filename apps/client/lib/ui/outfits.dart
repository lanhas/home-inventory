part of 'items.dart';

/// Outfits reference the live inventory. Only the selection and its name are
/// local to this device, so item cards keep their own sync badges.
class OutfitCollection extends StatelessWidget {
  const OutfitCollection({
    super.key,
    required this.controller,
    required this.onCreate,
    required this.openWardrobe,
  });

  final HomeController controller;
  final VoidCallback onCreate;
  final VoidCallback openWardrobe;

  Future<void> _delete(BuildContext context, Outfit outfit) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这套搭配？'),
        content: Text('将从本机删除「${outfit.name}」，衣橱中的单品会保留。'),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: amber),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除搭配'),
          ),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return;
    try {
      controller.deleteOutfit(outfit.id);
    } catch (error) {
      final message = error is FormatException ? error.message : '未能删除搭配，请重试。';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final outfits = controller.outfits;
    final wardrobe = _wardrobe(controller);
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '我的搭配',
                      style: titleStyle.copyWith(fontSize: 24),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: onCreate,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('新建搭配'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text('搭配仅保存在本机，衣物仍会在家庭设备间同步。', style: hintStyle),
              const SizedBox(height: 20),
              if (outfits.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    vertical: 30,
                    horizontal: 14,
                  ),
                  decoration: BoxDecoration(
                    color: mist,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    children: [
                      const Icon(Icons.layers_outlined, size: 36, color: pine),
                      const SizedBox(height: 12),
                      Text(
                        wardrobe.length < 2
                            ? '先在衣橱里记录至少两件衣物。'
                            : '从喜欢的单品开始，保存一套常穿的搭配。',
                        style: hintStyle,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 14),
                      FilledButton.tonalIcon(
                        onPressed: openWardrobe,
                        icon: const Icon(Icons.checkroom_outlined, size: 18),
                        label: const Text('前往衣橱'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        for (final outfit in outfits) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      outfit.name,
                      style: titleStyle.copyWith(fontSize: 18),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text('${outfit.itemIds.length} 件', style: hintStyle),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: '编辑搭配',
                    icon: const Icon(Icons.edit_outlined, size: 19),
                    onPressed: () =>
                        showOutfitEditor(context, controller, outfit: outfit),
                  ),
                  IconButton(
                    tooltip: '删除搭配',
                    icon: const Icon(
                      Icons.delete_outline,
                      size: 20,
                      color: muted,
                    ),
                    onPressed: () => _delete(context, outfit),
                  ),
                ],
              ),
            ),
          ),
          ItemGrid(
            controller: controller,
            items: [for (final id in outfit.itemIds) ?wardrobe[id]],
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 28)),
        ],
      ],
    );
  }
}

Map<String, Item> _wardrobe(HomeController controller) => {
  for (final item in controller.items)
    if (item.category == '衣橱') item.id: item,
};

Future<bool> showOutfitEditor(
  BuildContext context,
  HomeController controller, {
  Outfit? outfit,
  Item? initial,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _OutfitEditor(controller, outfit, initial),
  );
  return saved == true;
}

class _OutfitEditor extends StatefulWidget {
  const _OutfitEditor(this.controller, this.outfit, this.initial);
  final HomeController controller;
  final Outfit? outfit;
  final Item? initial;

  @override
  State<_OutfitEditor> createState() => _OutfitEditorState();
}

class _OutfitEditorState extends State<_OutfitEditor> {
  late final _name = TextEditingController(text: widget.outfit?.name);
  final _search = TextEditingController();
  final _preview = ScrollController();
  final _scroll = ScrollController();
  // A Dart set keeps insertion order, including when an item is removed and
  // added again at the end. Filtering the visible cards never changes it.
  late final Set<String> _ids =
      widget.outfit?.itemIds.toSet() ??
      {if (widget.initial != null) widget.initial!.id};
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _search.dispose();
    _preview.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toggle(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    final adding = !_ids.contains(id);
    setState(() {
      _error = null;
      if (adding) {
        _ids.add(id);
      } else {
        _ids.remove(id);
      }
    });
    if (adding) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _preview.hasClients) {
          _preview.jumpTo(_preview.position.maxScrollExtent);
        }
      });
    }
  }

  void _save() {
    final name = _name.text.trim();
    try {
      if (_ids.length < 2) throw const FormatException('请至少选择两件衣物');
      if (name.isEmpty) throw const FormatException('请填写搭配名称');
      if (name.runes.length > 120) throw const FormatException('搭配名称最多 120 个字');
      widget.controller.saveOutfit(
        id: widget.outfit?.id,
        name: name,
        itemIds: _ids.toList(),
      );
      Navigator.pop(context, true);
    } catch (error) {
      setState(() {
        _error = error is FormatException ? error.message : '搭配未保存，请重试。';
      });
      _scroll.jumpTo(0);
    }
  }

  Widget _selection(Map<String, Item> wardrobe) {
    final ids = _ids.toList();
    return ColoredBox(
      color: paper,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: mist,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFD2DED1)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('已选 ${ids.length} 件  ·  搭配仅保存在本机', style: hintStyle),
            const SizedBox(height: 6),
            if (ids.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('从下方衣橱里选择至少两件衣物。', style: fieldStyle),
              )
            else
              SizedBox(
                height: 97,
                child: Scrollbar(
                  controller: _preview,
                  child: ListView.separated(
                    controller: _preview,
                    scrollDirection: Axis.horizontal,
                    itemCount: ids.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, index) {
                      final id = ids[index];
                      final item = wardrobe[id];
                      final name = item?.name ?? '单品已移除';
                      return SizedBox(
                        width: 75,
                        child: Tooltip(
                          message: '移除$name',
                          child: InkWell(
                            key: ValueKey('remove-$id'),
                            onTap: () => _toggle(id),
                            borderRadius: BorderRadius.circular(14),
                            child: Column(
                              children: [
                                SizedBox.square(
                                  dimension: 69,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      if (item != null)
                                        _Cover(item: item)
                                      else
                                        const Icon(
                                          Icons.image_not_supported_outlined,
                                        ),
                                      const Positioned(
                                        top: 2,
                                        right: 2,
                                        child: CircleAvatar(
                                          radius: 10,
                                          backgroundColor: Colors.white,
                                          child: Icon(
                                            Icons.close,
                                            color: pine,
                                            size: 15,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Expanded(
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: hintStyle,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final wardrobe = _wardrobe(widget.controller);
    final items = lookup(wardrobe.values.toList(), _search.text);
    final preview = _selection(wardrobe);
    return LayoutBuilder(
      builder: (context, constraints) {
        final roomy = constraints.maxWidth >= 640;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            roomy ? 26 : 14,
            10,
            roomy ? 26 : 14,
            10,
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.outfit == null ? '新建搭配' : '编辑搭配',
                      style: titleStyle,
                    ),
                  ),
                  FilledButton(onPressed: _save, child: const Text('保存搭配')),
                  IconButton(
                    tooltip: '取消',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                child: CustomScrollView(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    if (constraints.maxHeight >= 500)
                      PinnedHeaderSliver(child: preview)
                    else
                      SliverToBoxAdapter(child: preview),
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('outfit-name'),
                            controller: _name,
                            style: fieldStyle,
                            textInputAction: TextInputAction.done,
                            decoration: const InputDecoration(
                              hintText: '给这身搭配起个名字',
                            ),
                          ),
                          if (_error != null) WarningText(_error!),
                          const SizedBox(height: 12),
                          TextField(
                            key: const ValueKey('outfit-search'),
                            controller: _search,
                            style: fieldStyle,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                size: 20,
                              ),
                              hintText: '按名称、子类或标签筛选衣物',
                              fillColor: mist,
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      onPressed: () => setState(_search.clear),
                                      icon: const Icon(Icons.close, size: 18),
                                      tooltip: '清空筛选',
                                    ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          if (wardrobe.length < 2)
                            const Text('衣橱还不足两件，请先在衣橱里新增衣物。', style: hintStyle)
                          else if (items.isEmpty)
                            const Text('没有匹配的衣物，换个关键词试试。', style: hintStyle),
                        ],
                      ),
                    ),
                    ItemGrid(
                      controller: widget.controller,
                      items: items,
                      selected: _ids,
                      onSelect: _toggle,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final body = ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => _content(context),
    );
    if (size.width < 680 || size.height < 520) {
      return Dialog.fullscreen(
        backgroundColor: paper,
        child: SafeArea(child: body),
      );
    }
    return Dialog(
      backgroundColor: paper,
      constraints: const BoxConstraints(maxWidth: 1040, maxHeight: 920),
      insetPadding: const EdgeInsets.all(32),
      child: body,
    );
  }
}
