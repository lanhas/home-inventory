import { useEffect, useRef, useState } from "react";
import {
  Camera,
  Check,
  ChevronRight,
  ImagePlus,
  Layers,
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

export type InitialValues = {
  category?: string;
  subcategory?: string;
  location?: string;
  withPhoto?: boolean;
};
type Picked = { ticket: string; preview: string };

export function AddItem({
  initial,
  close,
  done,
}: {
  initial: InitialValues;
  close: () => void;
  done: (itemName: string) => void;
}) {
  const { items, platform } = useHome();
  const [name, setName] = useState("");
  const [category, setCategory] = useState(initial.category || "其他物品");
  const [sub, setSub] = useState(initial.subcategory || catalog[category][0]);
  const [place, setPlace] = useState(initial.location || "");
  const [purchased, setPurchased] = useState("");
  const [tags, setTags] = useState("");
  const [picked, setPicked] = useState<Picked | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState<"saving" | "picking" | null>(null);
  const locations = [...new Set(items.map((i) => i.location).filter(Boolean))];
  const submitting = useRef(false);
  const pick = async (camera: boolean) => {
    if (busy) return;
    setBusy("picking");
    setError("");
    try {
      const next = await bridge.invoke("selectPhoto", { camera });
      if (next) setPicked(next);
    } catch (e) {
      setError(problem(e, "照片读取失败，请重选。"));
    } finally {
      setBusy(null);
    }
  };
  useEffect(() => {
    if (initial.withPhoto) void pick(false);
  }, []);
  const clearPhoto = () => {
    if (picked)
      void bridge
        .invoke("discardPhoto", { ticket: picked.ticket })
        .catch(() => {});
    setPicked(null);
  };
  const cancel = () => {
    clearPhoto();
    close();
  };
  const save = async () => {
    if (submitting.current || busy) return;
    submitting.current = true;
    setError("");
    try {
      const draft = validateDraft({
        name,
        category,
        subcategory: sub,
        location: place,
        purchased_on: purchased,
        tags: splitTags(tags),
      });
      setBusy("saving");
      await bridge.invoke("add", { ...draft, ticket: picked?.ticket ?? null });
      done(draft.name);
    } catch (e) {
      setBusy(null);
      setError(problem(e));
    } finally {
      submitting.current = false;
    }
  };
  return (
    <Dialog
      title="新增物品"
      close={cancel}
      locked={!!busy}
      footer={
        <>
          <ErrorNotice text={error} />
          <div className="between">
            <span className="subtle">先保存在本机，联网后同步</span>
            <button
              type="submit"
              form="new-item"
              disabled={!!busy}
              className="primary"
            >
              <Check size={17} />
              {busy === "saving" ? "正在保存…" : "保存物品"}
            </button>
          </div>
        </>
      }
    >
      <form
        id="new-item"
        onSubmit={(e) => {
          e.preventDefault();
          void save();
        }}
      >
        <fieldset disabled={!!busy} className="stack">
          <div className="photo-input">
            {picked ? (
              <img src={picked.preview} alt="照片预览" />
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
                  {busy === "picking"
                    ? "等待选择…"
                    : picked
                      ? "更换照片"
                      : "选择照片"}
                </button>
                {picked && (
                  <button
                    type="button"
                    className="icon danger"
                    aria-label="移除照片"
                    onClick={clearPhoto}
                  >
                    <Trash2 size={17} />
                  </button>
                )}
              </div>
              <small className="subtle">
                可选实物照片或订单截图，最大 20 MB
              </small>
            </div>
          </div>
          <label>
            物品名称
            <input
              required
              autoFocus={!initial.withPhoto}
              placeholder="例如，格纹羊毛围巾"
              value={name}
              onChange={(e) => setName(e.currentTarget.value)}
            />
          </label>
          <div className="fields">
            <label>
              分类
              <select
                value={category}
                onChange={(e) => {
                  const next = e.currentTarget.value;
                  setCategory(next);
                  setSub(catalog[next][0]);
                }}
              >
                {Object.keys(catalog).map((key) => (
                  <option key={key}>{key}</option>
                ))}
              </select>
            </label>
            <label>
              子类
              <select
                value={sub}
                onChange={(e) => setSub(e.currentTarget.value)}
              >
                {catalog[category].map((k) => (
                  <option key={k}>{k}</option>
                ))}
              </select>
            </label>
          </div>
          <label>
            存放位置
            <input
              value={place}
              placeholder="例如，主卧 / 衣柜 / 上层"
              list="known-places"
              onChange={(e) => setPlace(e.currentTarget.value)}
            />
          </label>
          <datalist id="known-places">
            {locations.map((p) => (
              <option value={p} key={p} />
            ))}
          </datalist>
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
        </fieldset>
      </form>
    </Dialog>
  );
}

export function Detail({
  item,
  compose,
  close,
}: {
  item: Item;
  compose: (outfit?: Outfit) => void;
  close: () => void;
}) {
  const { outfits } = useHome();
  const related = outfitsFor(item.id, outfits);
  const time = new Date(item.created_at);
  const created = Number.isFinite(time.getTime())
    ? time.toLocaleDateString("zh-CN") + " " + shortTime(item.created_at)
    : "未知";
  return (
    <Dialog title="物品详情" close={close} wide>
      <div className="details">
        <Photo item={item} full />
        <div>
          <div className="subtle">
            {item.category} / {item.subcategory}
          </div>
          <h2>{item.name}</h2>
          <Status item={item} />
          <dl>
            <dt>存放位置</dt>
            <dd>{item.location || "未设位置"}</dd>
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
