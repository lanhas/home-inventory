part of 'home_app.dart';

extension _Browse on _HomeState {
  List<Widget> _listSlivers(List<Item> items) {
    final filtered = lookup(items.where(_inSection).toList(), _query);
    final category = _category;
    final parent = category != null ? _Page.categories : _Page.places;
    Widget chip(String? sub) => OutlinedButton(
      onPressed: () => _pickSub(sub),
      style: OutlinedButton.styleFrom(
        foregroundColor: _sub == sub ? Colors.white : muted,
        backgroundColor: _sub == sub ? pine : paper,
        side: BorderSide(color: _sub == sub ? pine : line),
        textStyle: const TextStyle(fontSize: 13),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        minimumSize: const Size(0, 38),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const StadiumBorder(),
      ),
      child: Text(sub ?? '全部'),
    );

    return [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (category != null || _place != null)
                  IconButton(
                    tooltip: '返回${parent.label}',
                    onPressed: () => _go(parent),
                    icon: const Icon(Icons.arrow_back_rounded, size: 19),
                  ),
                Expanded(
                  child: Text(
                    _title,
                    style: titleStyle.copyWith(fontSize: 24),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Text('${filtered.length} 条', style: hintStyle),
                if (category == '衣橱') ...[
                  const SizedBox(width: 10),
                  FilledButton.tonalIcon(
                    onPressed: _newOutfit,
                    icon: const Icon(Icons.layers_outlined, size: 18),
                    label: const Text('新建搭配'),
                  ),
                ],
                if (category == null && _place == null) ...[
                  const SizedBox(width: 10),
                  TextButton.icon(
                    onPressed: () => _go(_Page.categories),
                    icon: const Icon(Icons.category_outlined, size: 18),
                    label: const Text('按分类看'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _search,
              style: fieldStyle,
              onChanged: _filter,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, color: muted, size: 21),
                hintText: '按名称、标签、位置查找',
                fillColor: mist,
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空搜索',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _search.clear();
                          _filter('');
                        },
                      ),
              ),
            ),
            if (category != null) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  chip(null),
                  for (final sub in catalog[category]!) chip(sub),
                ],
              ),
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
      if (filtered.isNotEmpty)
        ItemGrid(
          items: filtered,
          controller: controller,
          onOutfitSaved: _openOutfits,
        )
      else
        _empty(_query.isEmpty ? '这里还没有物品' : '没有匹配的物品，换个关键词试试。'),
    ];
  }

  List<Widget> _directory(List<Item> items, bool places) {
    final counts = <String, int>{};
    for (final item in items) {
      counts.update(
        places ? item.location : item.category,
        (v) => v + 1,
        ifAbsent: () => 1,
      );
    }
    final labels = places
        ? (counts.keys.toList()..sort())
        : catalog.keys.toList();

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Text(_title, style: titleStyle.copyWith(fontSize: 24)),
        ),
      ),
      if (labels.isEmpty) _empty('新增物品并填写位置，就能按存放地点查看。'),
      SliverLayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.crossAxisExtent < 560
              ? 1
              : constraints.crossAxisExtent < 880
              ? 2
              : 3;
          return SliverGrid.builder(
            itemCount: labels.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              mainAxisExtent: 46 + MediaQuery.textScalerOf(context).scale(46),
            ),
            itemBuilder: (context, index) {
              final name = labels[index];
              final (background, foreground) = switch (index % 3) {
                1 => (cream, amber),
                2 => (const Color(0xFFF1ECE4), const Color(0xFF836F56)),
                _ => (sage, pine),
              };
              return Material(
                color: Colors.white,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: line),
                ),
                child: InkWell(
                  onTap: () => places
                      ? _go(_Page.inventory, place: name)
                      : _go(_Page.inventory, category: name),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            color: background,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          width: 43,
                          height: 43,
                          child: Icon(
                            places ? Icons.place_outlined : categoryIcon(name),
                            color: foreground,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name.isEmpty ? '未设位置' : name,
                                maxLines: places ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (!places)
                                Text(
                                  catalog[name]!.join(' · '),
                                  style: hintStyle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text('${counts[name] ?? 0} 条', style: hintStyle),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    ];
  }
}
