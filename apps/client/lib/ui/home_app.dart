import 'package:material_ui/material_ui.dart';

import '../updates/platform.dart';
import '../catalog.dart';
import '../controller.dart';
import '../data/store.dart';
import 'add_item.dart';
import 'art.dart';
import 'design.dart';
import 'host.dart';
import 'items.dart';
import 'lookup.dart';
import 'updates.dart';

part 'navigation.dart';
part 'browse.dart';
part 'ask.dart';

class HomeApp extends StatelessWidget {
  const HomeApp({super.key, required this.controller});
  final HomeController controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '家有',
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: homeTheme(),
    home: _Home(controller),
  );
}

enum _Page {
  ask('问一问', Icons.chat_bubble_outline_rounded),
  inventory('全部物品', Icons.grid_view_rounded),
  categories('全部分类', Icons.category_outlined),
  places('存放位置', Icons.location_on_outlined),
  outfits('我的搭配', Icons.layers_outlined);

  const _Page(this.label, this.icon);
  final String label;
  final IconData icon;
}

class _Home extends StatefulWidget {
  const _Home(this.controller);
  final HomeController controller;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  _Page _page = _Page.ask;
  String? _category;
  String? _sub;
  String? _place;
  String _query = '';

  HomeController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    updateChannel.setMethodCallHandler((call) async {
      if (mounted && call.method == 'check') await _updates();
    });
  }

  Future<void> _updates() async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdatePanel(home: controller, platform: UpdatePlatform()),
    );
  }

  String get _title =>
      _category ?? (_place == '' ? '未设位置' : _place) ?? _page.label;

  @override
  void dispose() {
    updateChannel.setMethodCallHandler(null);
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _go(_Page page, {String? category, String? place}) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _search.clear();
    setState(() {
      _page = page;
      _category = category;
      _sub = null;
      _place = place;
      _query = '';
    });
  }

  void _ask(String value) {
    final q = value.trim();
    if (q.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _search.clear();
    setState(() => _query = q);
  }

  void _filter(String query) => setState(() => _query = query.trim());
  void _pickSub(String? sub) => setState(() => _sub = sub);

  Future<void> _add() async {
    final saved = await showAddItem(
      context,
      controller,
      category: _category,
      subcategory: _sub,
      location: _place,
    );
    if (saved != true || !mounted) return;
    if (_page == _Page.inventory &&
        _query.isEmpty &&
        controller.items.isNotEmpty &&
        _inSection(controller.items.first)) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } else {
      _go(_Page.ask);
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已保存到本机'), duration: Duration(seconds: 2)),
      );
  }

  void _openOutfits() => _go(_Page.outfits);

  Future<void> _newOutfit() async {
    final saved = await showOutfitEditor(context, controller);
    if (saved && mounted) _openOutfits();
  }

  bool _inSection(Item item) =>
      (_category == null || item.category == _category) &&
      (_sub == null || item.subcategory == _sub) &&
      (_place == null || item.location == _place);

  Widget _topBar(bool wide) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: wide ? 36 : 18,
      vertical: wide ? 16 : 10,
    ),
    child: Row(
      children: [
        if (wide) ...[
          const Icon(Icons.home_outlined, color: muted, size: 17),
          const SizedBox(width: 8),
          const Text('我的家', style: hintStyle),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: Icon(Icons.chevron_right, color: muted, size: 16),
          ),
          Expanded(
            child: Text(
              _title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: ink, fontWeight: FontWeight.w500),
            ),
          ),
          FilledButton.icon(
            onPressed: _add,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新增物品'),
          ),
        ] else ...[
          brandMark(27),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              _page == _Page.ask ? '家有' : _title,
              style: titleStyle.copyWith(fontSize: 18),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            child: TextButton(
              onPressed: () => showHost(context, controller),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                alignment: Alignment.centerRight,
              ),
              child: SyncStatus(controller),
            ),
          ),
          IconButton(
            tooltip: '检查更新',
            onPressed: _updates,
            icon: const Icon(
              Icons.system_update_alt_rounded,
              size: 20,
              color: pine,
            ),
          ),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 800;
    final short = size.height < 800;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final items = controller.items;
        return Scaffold(
          body: SafeArea(
            bottom: wide,
            child: Row(
              children: [
                if (wide) _sideNav(items, size.width > 1100),
                Expanded(
                  child: Column(
                    children: [
                      _topBar(wide),
                      Expanded(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: _page == _Page.ask ? 1080 : 1200,
                            ),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: wide
                                    ? size.width > 1100
                                          ? 70
                                          : 35
                                    : 18,
                              ),
                              child: CustomScrollView(
                                controller: _scroll,
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                slivers: [
                                  SliverToBoxAdapter(
                                    child: SizedBox(
                                      height:
                                          _page == _Page.ask &&
                                              _query.isEmpty &&
                                              wide &&
                                              !short
                                          ? 69
                                          : 18,
                                    ),
                                  ),
                                  ...switch (_page) {
                                    _Page.ask => _askSlivers(
                                      items,
                                      wide,
                                      short,
                                    ),
                                    _Page.inventory => _listSlivers(items),
                                    _Page.categories => _directory(
                                      items,
                                      false,
                                    ),
                                    _Page.places => _directory(items, true),
                                    _Page.outfits => [
                                      OutfitCollection(
                                        controller: controller,
                                        onCreate: _newOutfit,
                                        openWardrobe: () => _go(
                                          _Page.inventory,
                                          category: '衣橱',
                                        ),
                                      ),
                                    ],
                                  },
                                  const SliverToBoxAdapter(
                                    child: SizedBox(height: 40),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: wide ? null : _bottomNav(),
        );
      },
    );
  }
}
