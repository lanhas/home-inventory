import type { Item } from "./model";
import { lookup } from "./query";

export interface InventoryFilter {
  category?: string;
  subcategory?: string;
  /** An empty string explicitly selects the "未设位置" group. */
  location?: string;
  tags?: string[];
  purchasedFrom?: string;
  purchasedTo?: string;
  pending?: boolean | "conflict";
  query?: string;
}

/** Structured filters use exact matches. A free-text query searches only the
 * resulting view so a literal hit in another room cannot shadow this room. */
export function filterItems(items: Item[], filter: InventoryFilter): Item[] {
  const rows = items.filter((item) => {
    if (filter.category && filter.category !== item.category) return false;
    if (filter.subcategory && filter.subcategory !== item.subcategory)
      return false;
    if (filter.location !== undefined && filter.location !== item.location)
      return false;
    const state = item.conflict ? "conflict" : item.pending;
    if (filter.pending !== undefined && filter.pending !== state) return false;
    if (filter.tags?.some((tag) => !item.tags.includes(tag))) return false;
    const date = item.purchased_on;
    if (filter.purchasedFrom && (!date || date < filter.purchasedFrom))
      return false;
    if (filter.purchasedTo && (!date || date > filter.purchasedTo))
      return false;
    return true;
  });
  return filter.query ? lookup(rows, filter.query) : rows;
}

export interface LocationGroup {
  location: string;
  items: Item[];
}

const order = new Intl.Collator("zh-CN", { numeric: true });

/** Keep the user's exact path for filtering and pre-filling new entries.
 * Sort places naturally (2 before 10), with unassigned items at the end. */
export function groupLocations(items: Item[]): LocationGroup[] {
  const grouped = new Map<string, Item[]>();
  for (const item of items) {
    const group = grouped.get(item.location);
    if (group) group.push(item);
    else grouped.set(item.location, [item]);
  }
  return [...grouped]
    .sort(([a], [b]) =>
      a && b ? order.compare(a, b) : Number(!a) - Number(!b),
    )
    .map(([location, items]) => ({ location, items }));
}
