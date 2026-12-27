part of 'home_app.dart';

extension _Questions on _HomeState {
  Widget _questionField(bool wide) => Container(
    constraints: const BoxConstraints(maxWidth: 718),
    padding: EdgeInsets.fromLTRB(wide ? 18 : 12, 10, wide ? 18 : 12, 11),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(wide ? 23 : 19),
      border: Border.all(color: const Color(0xFFD7DDD3)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x0E395031),
          blurRadius: 26,
          offset: Offset(0, 9),
        ),
      ],
    ),
    child: Column(
      children: [
        TextField(
          key: const ValueKey('ask'),
          controller: _search,
          textInputAction: TextInputAction.search,
          style: const TextStyle(fontSize: 16),
          decoration: InputDecoration(
            hintText: '问问家有，或输入物品、位置、标签…',
            hintStyle: TextStyle(
              fontSize: wide ? 16 : 15,
              color: const Color(0xFF8B958A),
            ),
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 5,
              vertical: 12,
            ),
          ),
          onSubmitted: _ask,
        ),
        const SizedBox(height: 9),
        Row(
          children: [
            IconButton(
              onPressed: _add,
              tooltip: '从照片新增物品',
              icon: const Icon(
                Icons.add_a_photo_outlined,
                size: 20,
                color: muted,
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.search, color: pine, size: 17),
            const SizedBox(width: 4),
            const Text('本地查找', style: TextStyle(color: pine, fontSize: 13)),
            const Spacer(),
            IconButton.filled(
              style: IconButton.styleFrom(backgroundColor: pine),
              tooltip: '查找',
              onPressed: () => _ask(_search.text),
              icon: const Icon(Icons.arrow_upward_rounded, size: 22),
            ),
          ],
        ),
      ],
    ),
  );

  List<Widget> _askSlivers(List<Item> items, bool wide, bool short) {
    final querying = _query.isNotEmpty;
    final list = querying ? lookup(items, _query) : items;
    final result = switch (list.length) {
      0 => '没有找到对应记录，可以试试名称、位置或标签。',
      1 when list.first.location.isNotEmpty =>
        '${list.first.name}在${list.first.location}。',
      1 => '找到${list.first.name}，还没有记录存放位置。',
      _ => '找到了 ${list.length} 条相关记录。',
    };
    Widget sample(String title, IconData icon, Color color) =>
        OutlinedButton.icon(
          onPressed: () => _ask(title),
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFF536356),
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 11),
            minimumSize: const Size(0, 37),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: Theme.of(
              context,
            ).textTheme.labelLarge?.copyWith(fontSize: wide ? 13 : 12),
          ),
          icon: Icon(icon, size: 15, color: color),
          label: Text(title),
        );
    return [
      SliverToBoxAdapter(
        child: Column(
          children: [
            if (!querying) ...[
              sleepingCat(wide && !short ? 186 : 158),
              const SizedBox(height: 20),
              Text(
                '想找家里的什么？',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: wide ? 33 : 25,
                  fontWeight: FontWeight.w600,
                  color: ink,
                  letterSpacing: .5,
                ),
              ),
              SizedBox(height: wide ? 26 : 22),
            ] else
              Row(
                children: [
                  const Expanded(child: Text('问一问', style: titleStyle)),
                  TextButton.icon(
                    onPressed: () => _go(_Page.ask),
                    icon: const Icon(Icons.refresh, size: 17),
                    label: const Text('重新查找'),
                  ),
                ],
              ),
            _questionField(wide),
            const SizedBox(height: 16),
            if (!querying) ...[
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 7,
                children: [
                  sample('我的围巾放哪了？', Icons.place_outlined, pine),
                  sample('冰箱里有什么？', Icons.kitchen_outlined, amber),
                  sample(
                    '有哪些衣服？',
                    Icons.checkroom_rounded,
                    const Color(0xFF896B48),
                  ),
                ],
              ),
              SizedBox(height: wide && !short ? 72 : 34),
              Row(
                children: [
                  const Expanded(child: Text('最近新增', style: titleStyle)),
                  TextButton(
                    onPressed: () => _go(_Page.inventory),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('查看全部'),
                        SizedBox(width: 6),
                        Icon(Icons.arrow_forward, size: 16),
                      ],
                    ),
                  ),
                ],
              ),
            ] else ...[
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  decoration: const BoxDecoration(
                    color: sage,
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(17),
                      topRight: Radius.circular(17),
                      bottomLeft: Radius.circular(17),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  child: Text(_query, style: fieldStyle),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  brandMark(26),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          result,
                          style: const TextStyle(
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                            height: 1.7,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text('本机记录 · ${controller.status}', style: hintStyle),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
          ],
        ),
      ),
      if (list.isNotEmpty)
        ItemGrid(
          items: list,
          controller: controller,
          recent: !querying,
          onOutfitSaved: _openOutfits,
        )
      else if (!querying)
        _empty('还没有记录，从家里的第一件物品开始吧。', connect: !controller.paired),
    ];
  }

  Widget _empty(String title, {bool connect = false}) => SliverToBoxAdapter(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      decoration: BoxDecoration(
        color: mist,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          const Icon(Icons.inventory_2_outlined, size: 28, color: muted),
          const SizedBox(height: 10),
          Text(title, style: hintStyle, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: _add,
                icon: const Icon(Icons.add, size: 17),
                label: const Text('新增物品'),
              ),
              if (connect)
                Builder(
                  builder: (context) => TextButton.icon(
                    onPressed: () => showHost(context, controller),
                    icon: const Icon(Icons.dns_outlined, size: 17),
                    label: const Text('连接家庭主机'),
                  ),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
