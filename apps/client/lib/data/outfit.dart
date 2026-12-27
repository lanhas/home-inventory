part of 'store.dart';

/// A device-only combination. The same garment can appear in several outfits.
class Outfit {
  const Outfit({required this.id, required this.name, required this.itemIds});

  final String id;
  final String name;
  final List<String> itemIds;
}

const _outfitSchema = '''
  CREATE TABLE IF NOT EXISTS local_outfits (
    id TEXT PRIMARY KEY NOT NULL,
    name TEXT NOT NULL CHECK(length(trim(name)) > 0),
    edit_order INTEGER NOT NULL UNIQUE
  );
  CREATE TABLE IF NOT EXISTS local_outfit_items (
    outfit_id TEXT NOT NULL REFERENCES local_outfits(id) ON DELETE CASCADE,
    item_id TEXT NOT NULL REFERENCES items(id) ON DELETE RESTRICT,
    position INTEGER NOT NULL CHECK(position >= 0),
    PRIMARY KEY (outfit_id, position),
    UNIQUE (outfit_id, item_id)
  );
''';

List<Outfit> _readOutfits(Database db) {
  final rows = db.select('''
    SELECT o.id, o.name, link.item_id
    FROM local_outfits o
    JOIN local_outfit_items link ON link.outfit_id = o.id
    ORDER BY o.edit_order DESC, link.position
  ''');
  final groups = <String, ({String name, List<String> ids})>{};
  for (final row in rows) {
    final group = groups.putIfAbsent(
      row['id'] as String,
      () => (name: row['name'] as String, ids: <String>[]),
    );
    group.ids.add(row['item_id'] as String);
  }
  return [
    for (final entry in groups.entries)
      Outfit(
        id: entry.key,
        name: entry.value.name,
        itemIds: List.unmodifiable(entry.value.ids),
      ),
  ];
}

// Called inside ItemStore's write transaction. Replacing the membership list
// must never leave a partial outfit or lose the previous selection on failure.
void _writeOutfit(Database db, Outfit outfit, {required bool create}) {
  _checkText(outfit.name, '搭配名称', 120);
  final ids = outfit.itemIds;
  if (ids.length < 2) throw const FormatException('请至少选择两件衣橱单品');
  if (ids.toSet().length != ids.length) {
    throw const FormatException('同一件衣物不能重复选择');
  }
  for (final itemId in ids) {
    final rows = db.select('SELECT payload FROM items WHERE id = ?', [itemId]);
    if (rows.isEmpty) throw const FormatException('找不到所选衣物，请重新选择');
    final item =
        jsonDecode(rows.single['payload'] as String) as Map<String, dynamic>;
    if (item['category'] != '衣橱') {
      throw const FormatException('搭配只能使用衣橱里的单品');
    }
  }

  // Relative order survives clock changes and rapid consecutive saves.
  final order = db.select('''
    SELECT COALESCE(MAX(edit_order), 0) + 1 AS next_order FROM local_outfits
  ''').single['next_order'];
  if (create) {
    db.execute(
      'INSERT INTO local_outfits(id, name, edit_order) VALUES (?, ?, ?)',
      [outfit.id, outfit.name, order],
    );
  } else {
    db.execute(
      'UPDATE local_outfits SET name = ?, edit_order = ? WHERE id = ?',
      [outfit.name, order, outfit.id],
    );
    if (db.updatedRows == 0) throw const FormatException('找不到要修改的搭配');
    db.execute('DELETE FROM local_outfit_items WHERE outfit_id = ?', [
      outfit.id,
    ]);
  }
  for (final (index, itemId) in ids.indexed) {
    db.execute(
      'INSERT INTO local_outfit_items(outfit_id, item_id, position) VALUES (?, ?, ?)',
      [outfit.id, itemId, index],
    );
  }
}
