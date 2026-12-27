import { useState } from "react";
import {
  ArrowDown,
  ArrowUp,
  Check,
  Layers,
  Pencil,
  Plus,
  Search,
  Trash2,
  X,
} from "lucide-react";
import {
  bridge,
  Dialog,
  ErrorNotice,
  ItemGrid,
  Photo,
  useHome,
} from "./common";
import {
  filterItems,
  outfitItems,
  validateOutfit,
  type Item,
  type Outfit,
} from "./inventory";
import { problem } from "./bridge";

export function Outfits({
  edit,
  open,
  wardrobe,
}: {
  edit: (outfit?: Outfit) => void;
  open: (item: Item) => void;
  wardrobe: () => void;
}) {
  const { items, outfits } = useHome();
  const [removing, setRemoving] = useState<Outfit | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const remove = async () => {
    if (!removing || busy) return;
    setBusy(true);
    try {
      await bridge.invoke("deleteOutfit", { id: removing.id });
      setRemoving(null);
    } catch (e) {
      setError(problem(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <>
      <div className="between wrap">
        <h1>我的搭配</h1>
        <button className="secondary" onClick={() => edit()}>
          <Plus size={18} />
          新建搭配
        </button>
      </div>
      <p className="subtle">搭配仅保存在本机，衣物仍会在家庭设备间同步。</p>
      {outfits.length === 0 && (
        <section className="empty">
          <Layers size={34} />
          <h3>从一件喜欢的衣物开始</h3>
          <p>选择两件或更多衣物，就能把常穿的组合保存在这里。</p>
          <button className="secondary" onClick={wardrobe}>
            前往衣橱
          </button>
        </section>
      )}
      {outfits.map((outfit) => (
        <section className="outfit" key={outfit.id}>
          <div className="between">
            <h3>
              {outfit.name} <small>{outfit.itemIds.length} 件</small>
            </h3>
            <div className="row">
              <button
                className="icon"
                aria-label="编辑搭配"
                onClick={() => edit(outfit)}
              >
                <Pencil size={17} />
              </button>
              <button
                className="icon danger"
                aria-label="删除搭配"
                onClick={() => {
                  setError("");
                  setRemoving(outfit);
                }}
              >
                <Trash2 size={17} />
              </button>
            </div>
          </div>
          <ItemGrid items={outfitItems(outfit, items)} open={open} />
        </section>
      ))}
      {removing && (
        <Dialog
          title="删除这套搭配？"
          close={() => setRemoving(null)}
          locked={busy}
        >
          <p>将从本机删除「{removing.name}」，衣橱中的单品会保留。</p>
          <ErrorNotice text={error} />
          <div className="row end">
            <button
              onClick={() => setRemoving(null)}
              disabled={busy}
              className="plain"
            >
              取消
            </button>
            <button
              onClick={() => void remove()}
              disabled={busy}
              className="destructive"
            >
              删除搭配
            </button>
          </div>
        </Dialog>
      )}
    </>
  );
}

export function OutfitEditor({
  initial,
  start,
  close,
  done,
}: {
  initial?: Outfit;
  start?: Item;
  close: () => void;
  done: () => void;
}) {
  const { items } = useHome();
  const [name, setName] = useState(initial?.name || "");
  const [ids, setIds] = useState(initial?.itemIds || (start ? [start.id] : []));
  const [query, setQuery] = useState("");
  const [issue, setIssue] = useState("");
  const [busy, setBusy] = useState(false);
  const choices = filterItems(items, { category: "衣橱", query });
  const selected = outfitItems({ id: "", name, itemIds: ids }, items);
  const toggle = (id: string) => {
    setIds((current) =>
      current.includes(id) ? current.filter((v) => v !== id) : [...current, id],
    );
    setIssue("");
  };
  const move = (index: number, by: number) => {
    const next = [...ids];
    const to = index + by;
    if (to < 0 || to >= ids.length) return;
    next.splice(to, 0, ...next.splice(index, 1));
    setIds(next);
  };
  const save = async () => {
    if (busy) return;
    try {
      const outfit = validateOutfit(name, ids, items);
      setBusy(true);
      await bridge.invoke("saveOutfit", { ...outfit, id: initial?.id ?? null });
      done();
    } catch (e) {
      setBusy(false);
      setIssue(problem(e));
    }
  };
  return (
    <Dialog
      title={initial ? "编辑搭配" : "新建搭配"}
      close={close}
      locked={busy}
      wide
      footer={
        <>
          <ErrorNotice text={issue} />
          <div className="between">
            <span className="subtle">已选 {ids.length} 件 · 仅本机</span>
            <button
              className="primary"
              disabled={busy}
              onClick={() => void save()}
            >
              <Check size={16} />
              保存搭配
            </button>
          </div>
        </>
      }
    >
      <fieldset className="stack" disabled={busy}>
        <input
          aria-label="搭配名称"
          placeholder="给这身搭配起个名字"
          value={name}
          onChange={(e) => setName(e.currentTarget.value)}
        />
        {selected.length === 0 ? (
          <div className="hint-panel subtle">请从衣橱选择至少两件衣物。</div>
        ) : (
          <div className="selection">
            {selected.map((item, index) => (
              <div className="piece" key={item.id}>
                <Photo item={item} />
                <b>{item.name}</b>
                <button
                  type="button"
                  className="icon remove"
                  aria-label={"移除" + item.name}
                  onClick={() => toggle(item.id)}
                >
                  <X size={14} />
                </button>
                <div className="row">
                  <button
                    type="button"
                    disabled={!index}
                    aria-label={"前移" + item.name}
                    onClick={() => move(index, -1)}
                  >
                    <ArrowUp size={15} />
                  </button>
                  <button
                    type="button"
                    disabled={index === ids.length - 1}
                    aria-label={"后移" + item.name}
                    onClick={() => move(index, 1)}
                  >
                    <ArrowDown size={15} />
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
        <div className="search-line">
          <Search size={18} />
          <input
            type="search"
            aria-label="筛选衣物"
            placeholder="按名称、位置或标签查找衣物"
            value={query}
            onChange={(e) => setQuery(e.currentTarget.value)}
          />
        </div>
        {!choices.length ? (
          <p className="empty">
            {query ? "没有匹配的衣物" : "先在衣橱里记录至少两件衣物。"}
          </p>
        ) : (
          <ItemGrid
            items={choices}
            selection={ids}
            open={(item) => toggle(item.id)}
          />
        )}
      </fieldset>
    </Dialog>
  );
}
