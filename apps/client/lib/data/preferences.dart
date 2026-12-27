part of 'store.dart';

// Device-only key/value rows keep partial updates independent. A client
// reopening a newer profile can ignore keys it does not understand.
const _preferencesSchema = '''
  CREATE TABLE IF NOT EXISTS local_preferences (
    name TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
  );
''';

const _quickDefaults = ['衣橱', '食品饮料', '日用清洁', '家用电器', '花草园艺', '数码办公'];

// Match the public category names in apps/web/src/inventory/catalog.ts.
const _categories = {
  ..._quickDefaults,
  '厨房餐具',
  '家具家纺',
  '个护美妆',
  '医药健康',
  '工具维修',
  '图书文娱',
  '运动旅行',
  '母婴儿童',
  '宠物用品',
  '证件资料',
  '其他物品',
};

const _preferenceDefaults = <String, dynamic>{
  'startPage': 'ask',
  'sort': 'added',
  'view': 'grid',
  'showRecent': true,
  'quickCategories': _quickDefaults,
  'defaultCategory': '其他物品',
  'defaultLocation': '',
  'autoSync': true,
};

Object _preference(String name, Object? value) {
  String choice(Set<String> options, String label) {
    if (value is! String || !options.contains(value)) {
      throw FormatException('请选择有效的$label。');
    }
    return value;
  }

  switch (name) {
    case 'startPage':
      return choice(const {
        'ask',
        'items',
        'places',
        'outfits',
        'categories',
      }, '启动页面');
    case 'sort':
      return choice(const {'added', 'purchased', 'name'}, '排序方式');
    case 'view':
      return choice(const {'grid', 'list'}, '显示方式');
    case 'showRecent':
    case 'autoSync':
      if (value is! bool) throw const FormatException('开关设置必须为开启或关闭。');
      return value;
    case 'defaultCategory':
      return choice(_categories, '默认分类');
    case 'quickCategories':
      if (value is! List ||
          value.length > 6 ||
          value.any(
            (entry) => entry is! String || !_categories.contains(entry),
          ) ||
          value.toSet().length != value.length) {
        throw const FormatException('快捷分类最多选择 6 个有效分类，不能重复。');
      }
      return List<String>.unmodifiable(value);
    case 'defaultLocation':
      if (value is! String) throw const FormatException('默认位置必须是文字。');
      _checkText(value, '默认位置', 512, optional: true);
      return value.trim();
    default:
      throw FormatException('暂不支持设置「$name」。');
  }
}

Map<String, dynamic> _readPreferences(Database db) {
  final result = {..._preferenceDefaults};
  for (final row in db.select('SELECT name, value FROM local_preferences')) {
    final name = row['name'] as String;
    if (!result.containsKey(name)) continue;
    try {
      result[name] = _preference(name, jsonDecode(row['value'] as String));
    } on FormatException {
      // One damaged setting should not prevent opening the inventory. Avoid
      // contacting the hub automatically if its switch cannot be recovered.
      if (name == 'autoSync') result[name] = false;
    }
  }
  return Map.unmodifiable(result);
}

void _writePreferences(Database db, Map<String, dynamic> values) {
  for (final entry in values.entries) {
    final value = _preference(entry.key, entry.value);
    db.execute(
      '''
      INSERT INTO local_preferences(name, value) VALUES (?, ?)
      ON CONFLICT(name) DO UPDATE SET value = excluded.value
    ''',
      [entry.key, jsonEncode(value)],
    );
  }
}
