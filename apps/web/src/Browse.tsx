import { useMemo, useState } from "react";
import {
  ChevronRight,
  FolderOpen,
  Layers,
  MapPin,
  Search,
  SlidersHorizontal,
  X,
} from "lucide-react";
import { CategoryIcon, ItemGrid, useHome } from "./common";
import {
  catalog,
  filterItems,
  groupLocations,
  type Item,
  type InventoryFilter,
} from "./inventory";

export type Route =
  | { page: "ask" | "places" | "categories" | "outfits" }
  | { page: "items"; category?: string; location?: string };

export function titleOf(route: Route) {
  switch (route.page) {
    case "items":
      return (
        route.category ??
        (route.location === "" ? "未设位置" : route.location) ??
        "全部物品"
      );
    case "places":
      return "存放位置";
    case "categories":
      return "全部分类";
    case "outfits":
      return "我的搭配";
    case "ask":
      return "问一问";
  }
}

export function Directory({
  places,
  go,
  add,
}: {
  places: boolean;
  go: (route: Route) => void;
  add: () => void;
}) {
  const { items, preferences } = useHome();
  const [query, setQuery] = useState("");
  const rows = places
    ? groupLocations(items).map((group) => ({
        key: group.location,
        title: group.location || "未设位置",
        count: group.items.length,
        sub: group.items
          .slice(0, 4)
          .map((i) => i.name)
          .join("、"),
        route: { page: "items", location: group.location } as Route,
      }))
    : [
        ...preferences.quickCategories,
        ...Object.keys(catalog).filter(
          (key) => !preferences.quickCategories.includes(key),
        ),
      ].map((category) => ({
        key: category,
        title: category,
        count: items.filter((i) => i.category === category).length,
        sub: catalog[category].join(" · "),
        route: { page: "items", category } as Route,
      }));
  const word = query.trim().toLocaleLowerCase();
  const visible = rows.filter((r) =>
    (r.title + " " + r.sub).toLocaleLowerCase().includes(word),
  );
  const label = places ? "存放位置" : "全部分类";
  return (
    <>
      <div className="between wrap">
        <h1>{label}</h1>
        <span className="subtle">
          共 {rows.length} {places ? "处" : "类"}
        </span>
      </div>
      <div className="search-line directory-search">
        <Search size={18} />
        <input
          type="search"
          value={query}
          aria-label={"搜索" + label}
          onChange={(e) => setQuery(e.currentTarget.value)}
          placeholder={places ? "输入位置或物品名" : "输入分类或子类"}
        />
      </div>
      {visible.length === 0 ? (
        <section className="empty">
          <FolderOpen size={28} />
          <p>
            {!word
              ? "填写物品的存放位置，就能在这里按位置查找。"
              : "没有匹配的结果。"}
          </p>
          {word ? (
            <button className="secondary" onClick={() => setQuery("")}>
              清除搜索
            </button>
          ) : (
            <button className="secondary" onClick={add}>
              新增物品
            </button>
          )}
        </section>
      ) : (
        <div className="directory">
          {visible.map((row) => (
            <button
              key={row.key}
              aria-label={row.title}
              onClick={() => go(row.route)}
            >
              <span className="directory-icon">
                {places ? (
                  <MapPin size={22} />
                ) : (
                  <CategoryIcon name={row.key} size={22} />
                )}
              </span>
              <div>
                <b>{row.title}</b>
                <small>{row.sub}</small>
              </div>
              <span>{row.count}</span>
              <ChevronRight size={15} />
            </button>
          ))}
        </div>
      )}
    </>
  );
}

interface BrowseProps {
  route: Extract<Route, { page: "items" }>;
  sub: string;
  setSub: (value: string) => void;
  open: (item: Item) => void;
  add: () => void;
  compose: () => void;
}

export function Browse({
  route,
  sub,
  setSub,
  open,
  add,
  compose,
}: BrowseProps) {
  const { items, preferences } = useHome();
  const [filter, setFilter] = useState<InventoryFilter>({});
  const [expanded, setExpanded] = useState(false);
  const scoped = useMemo(
    () =>
      filterItems(items, {
        category: route.category,
        location: route.location,
      }),
    [items, route],
  );
  const locations = useMemo(() => groupLocations(scoped), [scoped]);
  const tags = useMemo(
    () => [...new Set(scoped.flatMap((i) => i.tags))],
    [scoped],
  );
  const patch = (changes: Partial<InventoryFilter>) =>
    setFilter((old) => ({ ...old, ...changes }));
  const visible = filterItems(scoped, { ...filter, subcategory: sub });
  const filtered =
    !!sub ||
    Object.values(filter).some((value) => value !== undefined && value !== "");
  const reset = () => {
    setFilter({});
    setSub("");
  };
  const [manualSort, setSort] = useState<typeof preferences.sort>();
  const sort = manualSort ?? preferences.sort;
  if (sort === "purchased")
    visible.sort((a, b) => b.purchased_on.localeCompare(a.purchased_on));
  if (sort === "name")
    visible.sort((a, b) =>
      a.name.localeCompare(b.name, "zh-CN", { numeric: true }),
    );
  return (
    <>
      <div className="between wrap">
        <div className="row">
          <h1>{titleOf(route)}</h1>
          <span className="subtle count">{visible.length} 条</span>
        </div>
        {route.category === "衣橱" && (
          <button className="secondary" onClick={compose}>
            <Layers size={16} />
            新建搭配
          </button>
        )}
      </div>
      <div className="row filter-line">
        <div className="search-line">
          <Search size={17} />
          <input
            aria-label="查找物品"
            type="search"
            value={filter.query || ""}
            placeholder="名称、标签、存放位置…"
            onChange={(e) => patch({ query: e.currentTarget.value })}
          />
        </div>
        <button
          className={expanded ? "secondary" : "outline"}
          aria-expanded={expanded}
          onClick={() => setExpanded(!expanded)}
        >
          <SlidersHorizontal size={16} />
          筛选
        </button>
      </div>
      {expanded && (
        <div className="filters">
          {route.location === undefined && (
            <label>
              位置
              <select
                value={
                  filter.location === undefined
                    ? "all"
                    : "at:" + filter.location
                }
                onChange={(e) =>
                  patch({
                    location:
                      e.currentTarget.value === "all"
                        ? undefined
                        : e.currentTarget.value.slice(3),
                  })
                }
              >
                <option value="all">全部位置</option>
                {locations.map((r) => (
                  <option key={r.location} value={"at:" + r.location}>
                    {r.location || "未设位置"}
                  </option>
                ))}
              </select>
            </label>
          )}
          <label>
            标签
            <select
              value={filter.tags?.[0] || ""}
              onChange={(e) =>
                patch({
                  tags: e.currentTarget.value
                    ? [e.currentTarget.value]
                    : undefined,
                })
              }
            >
              <option value="">全部标签</option>
              {tags.map((tag) => (
                <option key={tag}>{tag}</option>
              ))}
            </select>
          </label>
          <label>
            购买起始日
            <input
              type="date"
              value={filter.purchasedFrom || ""}
              onChange={(e) => patch({ purchasedFrom: e.currentTarget.value })}
            />
          </label>
          <label>
            购买截止日
            <input
              type="date"
              value={filter.purchasedTo || ""}
              onChange={(e) => patch({ purchasedTo: e.currentTarget.value })}
            />
          </label>
          <label>
            同步状态
            <select
              value={String(filter.pending)}
              onChange={(e) =>
                patch({
                  pending:
                    e.currentTarget.value === "conflict"
                      ? "conflict"
                      : e.currentTarget.value === "undefined"
                        ? undefined
                        : e.currentTarget.value === "true",
                })
              }
            >
              <option value="undefined">全部状态</option>
              <option value="true">待同步</option>
              <option value="conflict">需核对</option>
              <option value="false">已同步</option>
            </select>
          </label>
          <label>
            排序
            <select
              value={sort}
              onChange={(e) => setSort(e.currentTarget.value as typeof sort)}
            >
              <option value="added">最近新增</option>
              <option value="purchased">最近购买</option>
              <option value="name">按名称</option>
            </select>
          </label>
        </div>
      )}
      <div className="chips">
        {route.category &&
          ["", ...catalog[route.category]].map((s) => (
            <button key={s} aria-pressed={s === sub} onClick={() => setSub(s)}>
              {s || "全部"}
            </button>
          ))}
        {filtered && (
          <button className="reset" onClick={reset}>
            <X size={14} />
            清空筛选
          </button>
        )}
      </div>
      {visible.length ? (
        <ItemGrid
          items={visible}
          open={open}
          list={preferences.view === "list"}
        />
      ) : (
        <section className="empty">
          <FolderOpen size={35} />
          <p>{filtered ? "没有符合条件的物品" : "这里还没有物品"}</p>
          <div className="row wrap">
            {filtered && (
              <button className="plain" onClick={reset}>
                重置条件
              </button>
            )}
            <button className="secondary" onClick={add}>
              新增物品
            </button>
          </div>
        </section>
      )}
    </>
  );
}
