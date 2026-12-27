import { useEffect, useMemo, useRef, useState } from "react";
import {
  Camera,
  Check,
  ChevronRight,
  ImagePlus,
  Layers,
  MapPin,
  Pencil,
  Trash2,
} from "lucide-react";
import {
  catalog,
  outfitsFor,
  splitTags,
  validateDraft,
  type Item,
  type Outfit,
} from "./inventory";
import {
  Dialog,
  ErrorNotice,
  Photo,
  Status,
  bridge,
  shortTime,
  useHome,
} from "./common";
import { problem } from "./bridge";
import { ConflictReview, DraftReview, fieldChanges } from "./ConflictReview";

export type InitialValues = {
  category?: string;
  subcategory?: string;
  location?: string;
  withPhoto?: boolean;
};
type Picked = { ticket: string; preview: string };

function knownPlaces(items: Item[], original?: Item) {
  const places = new Map<string, number>();
  for (const { location, category } of items) {
    if (!location) continue;
    let rank = 0;
    if (original) {
      while (
        rank < location.length &&
        location[rank] === original.location[rank]
      )
        rank++;
      if (category === original.category) rank += original.location.length + 1;
    }
    places.set(location, Math.max(places.get(location) ?? 0, rank));
  }
  return [...places].sort((a, b) => b[1] - a[1]).map(([place]) => place);
}

function MoveFields({
  original,
  place,
  setPlace,
  locations,
}: {
  original: Item;
  place: string;
  setPlace: (place: string) => void;
  locations: string[];
}) {
  const [expanded, setExpanded] = useState(false);
  const choices = locations.filter((p) => p !== original.location);
  return (
    <>
      <div className="hint-panel row move-from">
        <Photo item={original} />
        <div>
          <b>{original.name}</b>
          <div className="subtle">
            原位置 · {original.location || "未设位置"}
          </div>
        </div>
      </div>
      <div>
        <div className="between">
          <label htmlFor="destination">新位置</label>
          <button
            type="button"
            className="link"
            disabled={!place}
            onClick={() => setPlace("")}
          >
            清空位置
          </button>
        </div>
        <input
          id="destination"
          placeholder="留空表示未设位置"
          value={place}
          list="known-places"
          onChange={(e) => setPlace(e.currentTarget.value)}
        />
      </div>
      {choices.length > 0 && (
        <div>
          <p className="subtle">从已有位置选择</p>
          <div className="chips move-choices">
            {(expanded ? choices : choices.slice(0, 6)).map((p) => (
              <button
                type="button"
                key={p}
                aria-pressed={place === p}
                onClick={() => setPlace(p)}
              >
                <MapPin size={14} />
                {p}
              </button>
            ))}
            {choices.length > 6 && (
              <button
                type="button"
                className="reset"
                aria-expanded={expanded}
                onClick={() => setExpanded(!expanded)}
              >
                {expanded ? "收起" : "显示全部位置"}
              </button>
            )}
          </div>
        </div>
      )}
    </>
  );
}

function PhotoInput({
  original,
  picked,
  removed,
  picking,
  pick,
  clearPhoto,
}: {
  original?: Item;
  picked: Picked | null;
  removed: boolean;
  picking: boolean;
  pick: (camera: boolean) => Promise<void>;
  clearPhoto: (remove: boolean) => void;
}) {
  const { platform } = useHome();
  const hasPhoto = !!picked || (!!original?.photo_hash && !removed);
  return (
    <div className="photo-input">
      {picked ? (
        <img src={picked.preview} alt="照片预览" />
      ) : original && hasPhoto ? (
        <Photo item={original} />
      ) : (
        <div className="pick-placeholder">
          <ImagePlus size={27} />
        </div>
      )}
      <div>
        <div className="row wrap">
          {platform === "ios" && (
            <button
              type="button"
              className="secondary"
              onClick={() => void pick(true)}
            >
              <Camera size={17} />
              拍照
            </button>
          )}
          <button
            type="button"
            className="secondary"
            onClick={() => void pick(false)}
          >
            {picking ? "等待选择…" : hasPhoto ? "更换照片" : "选择照片"}
          </button>
          {hasPhoto && (
            <button
              type="button"
              className="icon danger"
              aria-label="移除照片"
              title="移除照片"
              onClick={() => clearPhoto(true)}
            >
              <Trash2 size={17} />
            </button>
          )}
        </div>
        {original?.photo_hash && (picked || removed) ? (
          <div className="row wrap">
            <small>{removed ? "保存后移除照片" : "保存后替换照片"}</small>
            <button
              type="button"
              className="link"
              onClick={() => clearPhoto(false)}
            >
              恢复原图
            </button>
          </div>
        ) : (
          <small className="subtle">可选实物照片或订单截图，最大 20 MB</small>
        )}
      </div>
    </div>
  );
}

function CategoryFields({
  original,
  category,
  sub,
  setCategory,
  setSub,
  related,
}: {
  original?: Item;
  category: string;
  sub: string;
  setCategory: (value: string) => void;
  setSub: (value: string) => void;
  related: Outfit[];
}) {
  const subcategories = Array.isArray(catalog[category])
    ? catalog[category]
    : [];
  return (
    <>
      <div className="fields">
        <label>
          分类
          <select
            value={category}
            onChange={(e) => {
              const next = e.currentTarget.value;
              setCategory(next);
              if (next === original?.category) setSub(original.subcategory);
              else if (!original) setSub(catalog[next][0]);
              else if (!catalog[next].includes(sub)) setSub("");
            }}
          >
            {original && !Array.isArray(catalog[original.category]) && (
              <option>{original.category}</option>
            )}
            {Object.keys(catalog).map((key) => (
              <option key={key}>{key}</option>
            ))}
          </select>
        </label>
        <label>
          子类
          <select
            value={sub}
            required
            onChange={(e) => setSub(e.currentTarget.value)}
          >
            {!sub && (
              <option value="" disabled>
                请选择子类
              </option>
            )}
            {original?.category === category &&
              !subcategories.includes(original.subcategory) && (
                <option>{original.subcategory}</option>
              )}
            {subcategories.map((k) => (
              <option key={k}>{k}</option>
            ))}
          </select>
        </label>
      </div>
      {related.length ? (
        <ErrorNotice
          text={
            "这件衣物用于「" +
            related[0].name +
            "」" +
            (related.length > 1 ? "等 " + related.length + " 套搭配" : "") +
            "。请先在「我的搭配」里替换或移除它，再移出衣橱。"
          }
        />
      ) : !sub && original ? (
        <p className="subtle">
          原子类「{original.subcategory}」不在新分类下，请重新选择子类。
        </p>
      ) : null}
    </>
  );
}

export function ItemEditor({
  initial,
  moving = false,
  close,
  done,
}: {
  initial: InitialValues | Item;
  moving?: boolean;
  close: () => void;
  done: (id: string, name: string) => void;
}) {
  const { items, outfits, preferences } = useHome();
  // The original belongs to the open form. A snapshot must never replace its
  // fields or silently advance its edit key while the user is typing.
  const [original, setOriginal] = useState(
    "id" in initial ? initial : undefined,
  );
  const [reviewing, setReviewing] = useState(false);
  // The iOS isolated install test drives the add form by its existing ID.
  const formId = original ? "edit-item" : "new-item";
  const withPhoto = "withPhoto" in initial && initial.withPhoto;
  const latest = original && items.find((i) => i.id === original.id);
  const stale =
    original &&
    (!original.editKey ||
      latest?.editKey !== original.editKey ||
      !!latest.conflict);
  const [name, setName] = useState(original?.name ?? "");
  const [category, setCategory] = useState(initial.category || "其他物品");
  const [sub, setSub] = useState(
    initial.subcategory || catalog[category]?.[0] || "",
  );
  const [place, setPlace] = useState(initial.location || "");
  const [purchased, setPurchased] = useState(original?.purchased_on ?? "");
  const originalTags = original?.tags.join("，") ?? "";
  const [tags, setTags] = useState(originalTags);
  const [picked, setPicked] = useState<Picked | null>(null);
  const [removed, setRemoved] = useState(false);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState<"saving" | "picking" | null>(null);
  const [discarding, setDiscarding] = useState(false);
  const locations = useMemo(
    () => knownPlaces(items, original),
    [items, original],
  );
  const submitting = useRef(false);
  const related =
    original && original.category === "衣橱" && category !== "衣橱"
      ? outfitsFor(original.id, outfits)
      : [];
  // Preserve previously stored tags containing spaces when editing another field.
  const tagValues =
    original && tags === originalTags ? original.tags : splitTags(tags);
  const input = {
    name: name.trim(),
    category,
    subcategory: sub,
    location: place.trim(),
    purchased_on: purchased,
    tags: tagValues,
  };
  // A picked photo has no hash until it is imported. Never send this marker
  // to the native bridge, which only accepts its own one-use photo ticket.
  const content = {
    ...input,
    photo_hash: picked ? "picked" : removed ? "" : (original?.photo_hash ?? ""),
  };
  const changes = original && fieldChanges(original, content);
  const changed = !changes || Object.values(changes).some(Boolean);
  const canSave = changed && !busy && !stale && !!sub && !related.length;
  const pick = async (camera: boolean) => {
    if (busy) return;
    setBusy("picking");
    setError("");
    try {
      const next = await bridge.invoke("selectPhoto", { camera });
      if (next) {
        setPicked(next);
        setRemoved(false);
      }
    } catch (e) {
      setError(problem(e, "照片读取失败，请重选。"));
    } finally {
      setBusy(null);
    }
  };
  useEffect(() => {
    if (withPhoto) void pick(false);
  }, []);
  const clearPhoto = (remove: boolean) => {
    if (picked)
      void bridge
        .invoke("discardPhoto", { ticket: picked.ticket })
        .catch(() => {});
    setPicked(null);
    setRemoved(remove && !!original?.photo_hash);
  };
  const discard = () => {
    clearPhoto(false);
    close();
  };
  const cancel = () => {
    if (original && changed) setDiscarding(true);
    else discard();
  };
  const save = async () => {
    if (submitting.current || !canSave) return;
    submitting.current = true;
    setError("");
    try {
      const draft = validateDraft(input);
      const ticket = picked?.ticket ?? null;
      setBusy("saving");
      if (original) {
        await bridge.invoke("edit", {
          ...draft,
          id: original.id,
          expectedKey: original.editKey!,
          ticket,
          removePhoto: removed,
        });
        done(original.id, draft.name);
      } else {
        const id = await bridge.invoke("add", { ...draft, ticket });
        done(id, draft.name);
      }
    } catch (e) {
      setBusy(null);
      setError(problem(e));
    } finally {
      submitting.current = false;
    }
  };
  if (reviewing && original && latest && changes) {
    if (latest.conflict)
      return (
        <ConflictReview
          local={latest}
          remote={latest.conflict}
          inOutfit={!!outfitsFor(latest.id, outfits).length}
          close={() => setReviewing(false)}
        />
      );
    return (
      <DraftReview
        original={original}
        latest={latest}
        draft={content}
        close={() => setReviewing(false)}
        resume={() => {
          if (!changes.name) setName(latest.name);
          if (!changes.category) {
            setCategory(latest.category);
            setSub(latest.subcategory);
          }
          if (!changes.location) setPlace(latest.location);
          if (!changes.purchased_on) setPurchased(latest.purchased_on);
          if (!changes.tags) setTags(latest.tags.join("，"));
          if (!latest.photo_hash) setRemoved(false);
          setOriginal(latest);
          setReviewing(false);
          setError("");
        }}
      />
    );
  }
  if (discarding)
    return (
      <Dialog
        key="discard"
        title="放弃未保存的修改？"
        close={() => setDiscarding(false)}
      >
        <div className="stack">
          <p>这次对「{original?.name}」的修改不会保存。</p>
          <div className="row end">
            <button
              className="outline"
              autoFocus
              onClick={() => setDiscarding(false)}
            >
              继续编辑
            </button>
            <button className="destructive" onClick={discard}>
              放弃修改
            </button>
          </div>
        </div>
      </Dialog>
    );

  return (
    <Dialog
      title={moving ? "换位置" : original ? "编辑物品" : "新增物品"}
      close={cancel}
      locked={!!busy}
      footer={
        <>
          {stale && !busy ? (
            <div className="warning between wrap" role="alert">
              <span>这件物品已有新修改，草稿已保留。</span>
              {latest && (
                <button className="link" onClick={() => setReviewing(true)}>
                  {latest.conflict ? "核对修改" : "核对新版本"}
                  <ChevronRight size={15} />
                </button>
              )}
            </div>
          ) : (
            <ErrorNotice text={error} />
          )}
          <div className="between">
            {original ? (
              <button className="plain" disabled={!!busy} onClick={cancel}>
                取消
              </button>
            ) : (
              <span className="subtle">
                {preferences.autoSync
                  ? "先保存在本机，联网后同步"
                  : "保存在本机，需手动同步"}
              </span>
            )}
            <button
              type="submit"
              form={formId}
              disabled={!canSave}
              className="primary"
            >
              <Check size={17} />
              {busy === "saving"
                ? "正在保存…"
                : moving
                  ? "保存位置"
                  : original
                    ? "保存修改"
                    : "保存物品"}
            </button>
          </div>
        </>
      }
    >
      <form
        id={formId}
        onSubmit={(e) => {
          e.preventDefault();
          void save();
        }}
        onChange={() => setError("")}
      >
        <fieldset disabled={!!busy} className="stack">
          {moving && original ? (
            <MoveFields
              original={original}
              place={place}
              setPlace={setPlace}
              locations={locations}
            />
          ) : (
            <>
              <PhotoInput
                original={original}
                picked={picked}
                removed={removed}
                picking={busy === "picking"}
                pick={pick}
                clearPhoto={clearPhoto}
              />
              <label>
                物品名称
                <input
                  required
                  autoFocus={!original && !withPhoto}
                  placeholder="例如，格纹羊毛围巾"
                  value={name}
                  onChange={(e) => setName(e.currentTarget.value)}
                />
              </label>
              <CategoryFields
                original={original}
                category={category}
                sub={sub}
                setCategory={setCategory}
                setSub={setSub}
                related={related}
              />
              <label>
                存放位置
                <input
                  value={place}
                  placeholder="例如，主卧 / 衣柜 / 上层"
                  list="known-places"
                  onChange={(e) => setPlace(e.currentTarget.value)}
                />
              </label>
              <label>
                购买日期
                <input
                  type="date"
                  value={purchased}
                  onChange={(e) => setPurchased(e.currentTarget.value)}
                />
              </label>
              <label>
                标签
                <input
                  value={tags}
                  onChange={(e) => setTags(e.currentTarget.value)}
                  placeholder="用空格或逗号分隔，例如 冬季，通勤"
                />
              </label>
            </>
          )}
          <datalist id="known-places">
            {locations.map((p) => (
              <option value={p} key={p} />
            ))}
          </datalist>
        </fieldset>
      </form>
    </Dialog>
  );
}

export function Detail({
  item,
  compose,
  close,
  startEditing,
}: {
  item: Item;
  compose: (outfit?: Outfit) => void;
  close: () => void;
  startEditing?: boolean;
}) {
  const { outfits } = useHome();
  const related = outfitsFor(item.id, outfits);
  const [editor, setEditor] = useState<{
    original: Item;
    moving: boolean;
  } | null>(
    startEditing && !item.conflict ? { original: item, moving: false } : null,
  );
  const [review, setReview] = useState(false);
  const [saved, setSaved] = useState("");
  if (editor)
    return (
      <ItemEditor
        initial={editor.original}
        moving={editor.moving}
        close={() => setEditor(null)}
        done={() => {
          setSaved(editor.moving ? "位置已更新" : "修改已保存");
          setEditor(null);
        }}
      />
    );
  if (review && item.conflict)
    return (
      <ConflictReview
        local={item}
        remote={item.conflict}
        inOutfit={!!related.length}
        close={() => setReview(false)}
      />
    );
  const time = new Date(item.created_at);
  const created = Number.isFinite(time.getTime())
    ? time.toLocaleDateString("zh-CN") + " " + shortTime(item.created_at)
    : "未知";
  const edit = (moving: boolean) => {
    setSaved("");
    setEditor({ original: item, moving });
  };
  return (
    <Dialog
      title="物品详情"
      close={close}
      wide
      action={
        <button
          className="secondary"
          disabled={!!item.conflict}
          onClick={() => edit(false)}
        >
          <Pencil size={16} />
          编辑
        </button>
      }
    >
      {item.conflict && (
        <div className="warning between wrap conflict-prompt">
          <span>本机和家庭主机都修改了这件物品，请先核对两个版本。</span>
          <button className="primary" onClick={() => setReview(true)}>
            核对修改
          </button>
        </div>
      )}
      <div className="details">
        <Photo item={item} full />
        <div>
          <div className="subtle">
            {item.category} / {item.subcategory}
          </div>
          <h2>{item.name}</h2>
          <div className="row wrap">
            <Status item={item} />
            {saved && !item.conflict && (
              <span role="status" className="row subtle saved">
                <Check size={15} />
                {saved}
              </span>
            )}
          </div>
          <dl>
            <dt>存放位置</dt>
            <dd className="item-location">
              <span>{item.location || "未设位置"}</span>
              <button
                className="link"
                disabled={!!item.conflict}
                onClick={() => edit(true)}
              >
                <MapPin size={14} />
                换位置
              </button>
            </dd>
            <dt>购买日期</dt>
            <dd>{item.purchased_on || "未知"}</dd>
            <dt>入库时间</dt>
            <dd>{created}</dd>
            {item.tags.length > 0 && (
              <>
                <dt>标签</dt>
                <dd className="tags">
                  {item.tags.map((tag) => (
                    <span key={tag}>{tag}</span>
                  ))}
                </dd>
              </>
            )}
            {related.length > 0 && (
              <>
                <dt>已有搭配</dt>
                <dd>
                  {related.map((set) => (
                    <button
                      className="link"
                      key={set.id}
                      onClick={() => compose(set)}
                    >
                      {set.name}
                      <ChevronRight size={15} />
                    </button>
                  ))}
                  {item.category !== "衣橱" && (
                    <p className="subtle">已移出衣橱，可在编辑搭配时替换。</p>
                  )}
                </dd>
              </>
            )}
          </dl>
          {item.category === "衣橱" && (
            <button className="secondary" onClick={() => compose()}>
              <Layers size={17} />
              用它搭配
            </button>
          )}
        </div>
      </div>
    </Dialog>
  );
}
