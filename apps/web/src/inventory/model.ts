/** These field names are shared with the native v1 inventory store. Dates such
 * as a receipt's purchase date do not carry a time zone. Only created_at does. */
export interface Draft {
  name: string;
  category: string;
  subcategory: string;
  location: string;
  tags: string[];
  purchased_on: string;
}

export interface Item extends Draft {
  id: string;
  photo_hash: string;
  created_at: string;
  pending: boolean;
  editKey?: string;
  revision?: number;
  conflict?: Item;
}

export function syncStatus(item: Item) {
  if (item.conflict) return "需核对";
  return item.pending ? "待同步" : "已同步";
}

/** One device's saved selection, ordered as the user picked the garments. */
export interface Outfit {
  id: string;
  name: string;
  itemIds: string[];
}

function clean(
  value: string,
  label: string,
  max: number,
  required = true,
): string {
  const trimmed = value.trim();
  if (!trimmed && required) throw new Error(`请填写${label}`);
  // Go counts UTF-8 codepoints and Dart counts runes. Use the same unit for
  // characters outside the BMP, and reject malformed UTF-16 before encoding.
  if (/[\u0000\ud800-\udfff]/u.test(trimmed))
    throw new Error(`请删除${label}中的无效字符`);
  if (Array.from(trimmed).length > max)
    throw new Error(`${label}不能超过 ${max} 个字`);
  return trimmed;
}

/** Accept exactly the Gregorian dates representable in a v1 purchase field.
 * Parsing a local midnight or using Date.UTC(1, …) would shift some dates. */
export function isPurchaseDate(date: string): boolean {
  if (!/^(?!0000)\d{4}-\d{2}-\d{2}$/.test(date)) return false;
  const parsed = new Date(`${date}T00:00:00Z`);
  return (
    Number.isFinite(parsed.getTime()) &&
    parsed.toISOString().slice(0, 10) === date
  );
}

export function todayLocal(day = new Date()): string {
  const two = (part: number) => String(part).padStart(2, "0");
  return `${day.getFullYear().toString().padStart(4, "0")}-${two(day.getMonth() + 1)}-${two(day.getDate())}`;
}

export function splitTags(input: string): string[] {
  return Array.from(new Set(input.split(/[\s,，、]+/u).filter(Boolean)));
}

/** Build a fresh wire draft. Do not pass transient UI fields or paths across
 * the bridge. The host checks the same limits before writing to SQLite. */
export function validateDraft(input: Draft): Draft {
  const name = clean(input.name, "物品名称", 120);
  const category = clean(input.category, "分类", 64);
  const subcategory = clean(input.subcategory, "子类", 64);
  const location = clean(input.location, "存放位置", 512, false);
  const tags = Array.from(
    new Set(input.tags.map((value) => clean(value, "标签", 64))),
  );
  if (tags.length > 32) throw new Error("最多添加 32 个标签");
  const purchased_on = input.purchased_on.trim();
  if (purchased_on && !isPurchaseDate(purchased_on)) {
    throw new Error("请填写有效的购买日期，格式为 YYYY-MM-DD");
  }
  return { name, category, subcategory, location, tags, purchased_on };
}

export function validateOutfit(
  name: string,
  ids: string[],
  items: Item[],
): Omit<Outfit, "id"> {
  if (ids.length < 2) throw new Error("请至少选择两件衣物");
  const title = clean(name, "搭配名称", 120);
  if (new Set(ids).size !== ids.length)
    throw new Error("同一件衣物不能重复选择");
  const byId = new Map(items.map((item) => [item.id, item]));
  for (const id of ids) {
    const item = byId.get(id);
    if (!item) throw new Error("找不到所选衣物，请重新选择");
    if (item.category !== "衣橱") throw new Error("搭配只能使用衣橱里的单品");
  }
  return { name: title, itemIds: [...ids] };
}

export function outfitItems(outfit: Outfit, items: Item[]): Item[] {
  const byId = new Map(items.map((item) => [item.id, item]));
  return outfit.itemIds
    .map((id) => byId.get(id))
    .filter((item): item is Item => item !== undefined);
}

export function outfitsFor(itemId: string, outfits: Outfit[]): Outfit[] {
  return outfits.filter((outfit) => outfit.itemIds.includes(itemId));
}
