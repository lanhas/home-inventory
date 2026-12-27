part of 'store.dart';

/// Only the fields in [toJson] form the wire payload. Revision is conveyed
/// separately by the operation and its receipt.
class Item {
  const Item({
    required this.id,
    required this.name,
    required this.category,
    required this.subcategory,
    this.location = '',
    this.tags = const [],
    this.purchasedOn = '',
    this.photoHash = '',
    this.createdAt = '',
    this.photoPath,
    this.pending = false,
    this.revision = 1,
  });

  final String id;
  final String name;
  final String category;
  final String subcategory;
  final String location;
  final List<String> tags;
  final String purchasedOn;
  final String photoHash;
  final String createdAt;
  final String? photoPath;
  final bool pending;
  final int revision;

  // An acknowledgement alone must not invalidate an open editor. Two
  // competing updates may have the same revision but different contents.
  String get editKey =>
      sha256.convert(utf8.encode(jsonEncode([revision, toJson()]))).toString();

  // Stable key order keeps the body of an operation identical across retries.
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'category': category,
    'subcategory': subcategory,
    'location': location,
    'tags': tags,
    'purchased_on': purchasedOn,
    'photo_hash': photoHash,
    'created_at': createdAt,
  };

  factory Item._read(
    Map<String, dynamic> data,
    String Function(String) mediaPath, {
    required bool pending,
    required int revision,
  }) {
    String field(String key) {
      final value = data[key];
      if (value is! String) throw FormatException('物品字段 $key 的格式不正确');
      return value;
    }

    final tags = data['tags'];
    if (tags is! List || tags.any((tag) => tag is! String)) {
      throw const FormatException('标签列表格式不正确');
    }
    final hash = field('photo_hash');
    return Item(
      id: field('id'),
      name: field('name'),
      category: field('category'),
      subcategory: field('subcategory'),
      location: field('location'),
      tags: List<String>.unmodifiable(tags),
      purchasedOn: field('purchased_on'),
      photoHash: hash,
      createdAt: field('created_at'),
      photoPath: hash.isEmpty ? null : mediaPath(hash),
      pending: pending,
      revision: revision,
    );
  }

  void _validate() {
    _checkUuid(id);
    _checkText(name, '名称', 120);
    _checkText(category, '分类', 64);
    _checkText(subcategory, '子类', 64);
    _checkText(location, '存放位置', 512, optional: true);
    if (tags.length > 32) throw const FormatException('最多添加 32 个标签');
    for (final tag in tags) {
      _checkText(tag, '标签', 64);
    }
    if (purchasedOn.isNotEmpty && !_validDate(purchasedOn)) {
      throw const FormatException('请填写有效的购买日期，格式为 YYYY-MM-DD');
    }
    if (!_utcTime.hasMatch(createdAt) ||
        !_validDate(createdAt.substring(0, 10))) {
      throw const FormatException('入库时间格式不正确');
    }
  }
}

final _uuidV4 = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  caseSensitive: false,
);
final _utcTime = RegExp(
  r'^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:Z|\+00:00)$',
);
final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');

void _checkUuid(String id) {
  if (!_uuidV4.hasMatch(id)) throw const FormatException('标识符格式不正确');
}

void _checkText(String text, String label, int max, {bool optional = false}) {
  if (!optional && text.trim().isEmpty) throw FormatException('请填写$label');
  if (text.contains('\u0000')) throw FormatException('请删除$label中的无效字符');
  if (text.runes.length > max) throw FormatException('$label不能超过 $max 个字');
}

bool _validDate(String date) {
  if (!_date.hasMatch(date) || date.startsWith('0000')) return false;
  // DateTime.parse normalizes 2026-02-29 to March. Reject this explicitly.
  final parsed = DateTime.tryParse('${date}T00:00:00Z');
  return parsed != null && parsed.toIso8601String().startsWith(date);
}
