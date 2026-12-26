import '../data/store.dart';

const _aliases = {
  '衣服': '衣橱',
  '衣物': '衣橱',
  '鞋子': '鞋靴',
  '食物': '食品饮料',
  '食品': '食品饮料',
  '吃的': '食品饮料',
  '日用品': '日用清洁',
  '电器': '家用电器',
  '植物': '花草园艺',
  '冬天': '冬季',
};

// Match literal inventory terms first. Only strip known question forms when
// no literal match exists, so a name such as “我的世界” remains searchable.
List<Item> lookup(List<Item> items, String query) {
  final literal = query
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[？?。！!]+$'), '')
      .trim();
  if (literal.isEmpty) return query.trim().isEmpty ? items : [];
  List<Item> match(String terms) {
    if (terms.isEmpty) return [];
    final parts = terms
        .split(RegExp(r'[\s,，、/]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.isEmpty) return [];
    return items.where((item) {
      final fields = [
        item.name,
        item.category,
        item.subcategory,
        item.location,
        ...item.tags,
        item.purchasedOn,
      ].join(' ').toLowerCase();
      return parts.every(
        (p) =>
            fields.contains(p) ||
            (_aliases.containsKey(p) && fields.contains(_aliases[p]!)),
      );
    }).toList();
  }

  final direct = match(literal);
  if (direct.isNotEmpty) return direct;
  final terms = literal
      .replaceFirst(
        RegExp(
          r'^(?:请问|帮我找找|帮我找|看看|我家里|家里|我家|我现在|我的|我有|我|现在|还有|有哪些|有什么|哪些|什么|的|有|\s)+',
        ),
        '',
      )
      .replaceFirst(
        RegExp(
          r'(?:都)?(?:放在|放|在)?(?:哪里|哪儿|哪|什么地方|什么位置|位置|还有多少|有多少|有没有|里有什么|里有哪些|有哪些|有什么)(?:了|呢|吗)?$',
        ),
        '',
      )
      .replaceAll(RegExp(r'里(?:面)?(?:有哪些|有什么|还有|有|的)'), ' ')
      .replaceAll(RegExp(r'(?:能穿|穿)?的(?=衣服|衣物|围巾|帽子|食物|食品)'), ' ')
      .trim();
  return match(terms);
}
