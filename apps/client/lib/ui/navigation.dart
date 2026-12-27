part of 'home_app.dart';

extension _Navigation on _HomeState {
  Widget _sideNav(List<Item> items, bool roomy) {
    Widget entry(_Page page, {String? category, int? count}) {
      final selected = _page == page && category == _category && _place == null;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Ink(
          decoration: BoxDecoration(
            color: selected ? const Color(0xFFDEE9DE) : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _go(page, category: category),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    category == null ? page.icon : categoryIcon(category),
                    size: 19,
                    color: selected ? pine : const Color(0xFF48594D),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      category ?? page.label,
                      style: TextStyle(
                        color: selected ? pine : const Color(0xFF3B4E40),
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (count != null) Text('$count', style: hintStyle),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final counts = <String, int>{};
    for (final item in items) {
      counts.update(item.category, (v) => v + 1, ifAbsent: () => 1);
    }
    return Material(
      color: mist,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: line)),
        ),
        width: roomy ? 236 : 204,
        padding: EdgeInsets.symmetric(
          horizontal: roomy ? 16 : 10,
          vertical: 13,
        ),
        child: Column(
          children: [
            Expanded(
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(11, 10, 10, 26),
                    child: Row(
                      children: [
                        brandMark(33),
                        const SizedBox(width: 10),
                        const Text(
                          '家有',
                          style: TextStyle(
                            fontSize: 23,
                            letterSpacing: 1,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  entry(_Page.ask),
                  entry(_Page.inventory, count: items.length),
                  entry(_Page.places),
                  entry(_Page.outfits, count: controller.outfits.length),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(14, 26, 12, 10),
                    child: Text(
                      '常用分类',
                      style: TextStyle(
                        color: muted,
                        fontSize: 12,
                        letterSpacing: 1,
                      ),
                    ),
                  ),
                  for (final category in catalog.keys.take(6))
                    entry(
                      _Page.inventory,
                      category: category,
                      count: counts[category] ?? 0,
                    ),
                  entry(_Page.categories),
                ],
              ),
            ),
            const Divider(),
            TextButton.icon(
              style: TextButton.styleFrom(
                alignment: Alignment.centerLeft,
                minimumSize: const Size(double.infinity, 42),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: _updates,
              icon: const Icon(Icons.system_update_alt_rounded, size: 20),
              label: const Text('检查更新'),
            ),
            InkWell(
              onTap: () => showHost(context, controller),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    const Icon(Icons.dns_outlined, size: 20, color: pine),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '家庭主机',
                            style: TextStyle(fontWeight: FontWeight.w500),
                          ),
                          const SizedBox(height: 4),
                          SyncStatus(controller),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 16),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomNav() {
    Widget tab(_Page? page) {
      final active = page == _page;
      final color = active || page == null ? pine : muted;
      return Expanded(
        child: Semantics(
          selected: active,
          button: true,
          child: InkWell(
            onTap: page == null ? _add : () => _go(page),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 32,
                    child: Center(
                      child: page == null
                          ? Container(
                              width: 35,
                              height: 32,
                              decoration: BoxDecoration(
                                color: pine,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.add,
                                color: Colors.white,
                                size: 23,
                              ),
                            )
                          : Icon(page.icon, color: color, size: 22),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    page?.label ?? '新增',
                    maxLines: 1,
                    style: TextStyle(
                      color: color,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: Colors.white,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: line)),
        ),
        child: SafeArea(
          top: false,
          child: Row(
            mainAxisSize: MainAxisSize.max,
            children: [
              tab(_Page.ask),
              tab(_Page.inventory),
              tab(null),
              tab(_Page.outfits),
              tab(_Page.categories),
              tab(_Page.places),
            ],
          ),
        ),
      ),
    );
  }
}
