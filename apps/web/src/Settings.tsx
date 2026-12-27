import { useEffect, useRef, useState, type ReactNode } from "react";
import {
  ArrowLeft,
  ArrowUp,
  ArrowDown,
  Check,
  ChevronRight,
  Grid2x2,
  List,
  Laptop,
  Smartphone,
  Monitor,
  Cloud,
  RotateCcw,
  X,
  House,
  Boxes,
  SlidersHorizontal,
  type LucideIcon,
} from "lucide-react";
import { defaultPreferences, problem, type Preferences } from "./bridge";
import { CategoryIcon, Dialog, ErrorNotice, bridge, useHome } from "./common";
import { catalog } from "./inventory";
import brand from "./art/brand.svg";
import "./settings.css";

export type PreferencePanel =
  "categories" | "location" | "reset" | "storage" | "about";
type Patch = Partial<Preferences>;

function usePreferenceWrite() {
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const lock = useRef(false);
  const save = async (change: Patch) => {
    if (lock.current) return false;
    lock.current = true;
    setSaving(true);
    setError("");
    try {
      await bridge.invoke("savePreferences", change);
      return true;
    } catch (e) {
      setError(problem(e));
      return false;
    } finally {
      lock.current = false;
      setSaving(false);
    }
  };
  return { saving, error, save };
}

function Group({
  icon: Icon,
  title,
  children,
}: {
  icon: LucideIcon;
  title: string;
  children: ReactNode;
}) {
  return (
    <section className="pref-group">
      <h2>
        <Icon size={18} />
        {title}
      </h2>
      <div className="pref-card">{children}</div>
    </section>
  );
}

function LinkRow({
  title,
  hint,
  value,
  open,
}: {
  title: string;
  hint?: string;
  value?: string;
  open: () => void;
}) {
  return (
    <button className="pref-row pref-open" onClick={open} aria-label={title}>
      <span>
        {title}
        {hint && <small>{hint}</small>}
      </span>
      {value && (
        <span className="pref-value" title={value}>
          {value}
        </span>
      )}
      <ChevronRight size={16} />
    </button>
  );
}

function SwitchRow({
  title,
  hint,
  on,
  toggle,
  busy,
}: {
  title: string;
  hint?: string;
  on: boolean;
  toggle: () => void;
  busy: boolean;
}) {
  return (
    <button
      className="pref-row pref-open"
      role="switch"
      aria-checked={on}
      aria-label={title}
      disabled={busy}
      onClick={toggle}
    >
      <span>
        {title}
        {hint && <small>{hint}</small>}
      </span>
      <span className="pref-toggle" aria-hidden="true" />
    </button>
  );
}

function SelectRow<T extends string>({
  title,
  value,
  choices,
  change,
  busy,
}: {
  title: string;
  value: T;
  choices: Record<T, string>;
  change: (value: T) => void;
  busy: boolean;
}) {
  return (
    <label className="pref-row">
      <span>{title}</span>
      <select
        aria-label={title}
        disabled={busy}
        value={value}
        onChange={(e) => change(e.currentTarget.value as T)}
      >
        {Object.keys(choices).map((key) => (
          <option key={key} value={key}>
            {choices[key as T]}
          </option>
        ))}
      </select>
    </label>
  );
}

type Props = {
  back: () => void;
  host: () => void;
  updates: () => void;
  model: () => void;
  panel: (name: PreferencePanel) => void;
};
export function Settings({ back, host, updates, model, panel }: Props) {
  const home = useHome();
  const { preferences: p } = home;
  const { saving, error, save } = usePreferenceWrite();
  const [saved, setSaved] = useState(false);
  const timer = useRef<number | undefined>(undefined);
  const page = useRef<HTMLElement>(null);
  const mobile = home.platform === "ios";
  const Device = mobile
    ? Smartphone
    : home.platform === "windows"
      ? Monitor
      : Laptop;
  const device = mobile
    ? "iPhone"
    : home.platform === "windows"
      ? "Windows 电脑"
      : "Mac";
  const version = home.version === "演示版" ? home.version : "v" + home.version;
  useEffect(() => {
    page.current?.focus({ preventScroll: true });
    return () => window.clearTimeout(timer.current);
  }, []);
  async function apply(change: Patch) {
    if (await save(change)) {
      setSaved(true);
      window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setSaved(false), 1800);
    }
  }
  return (
    <main
      className="settings-page"
      ref={page}
      tabIndex={-1}
      onKeyDown={(e) => {
        if (e.key === "Escape" && !e.nativeEvent.isComposing) back();
      }}
    >
      <div className="pref-container">
        <header className="pref-heading">
          <button
            className="icon"
            onClick={back}
            aria-label="返回"
            title="返回"
          >
            <ArrowLeft size={21} />
          </button>
          <h1>设置</h1>
          <span role="status">
            {saving ? (
              "保存中…"
            ) : saved ? (
              <>
                <Check size={15} />
                已保存
              </>
            ) : (
              <>
                <Device size={16} />
                偏好仅存于此设备 · {device}
              </>
            )}
          </span>
        </header>
        {error && (
          <div className="pref-error">
            <ErrorNotice text={error} />
          </div>
        )}
        <div className="prefs-layout">
          <Group icon={House} title="通用">
            <SelectRow
              title="启动时打开"
              value={p.startPage}
              change={(startPage) => apply({ startPage })}
              busy={saving}
              choices={{
                ask: "问一问",
                items: "全部物品",
                categories: "全部分类",
                places: "存放位置",
                outfits: "我的搭配",
              }}
            />
            <SwitchRow
              title="首页显示最近新增"
              on={p.showRecent}
              toggle={() => apply({ showRecent: !p.showRecent })}
              busy={saving}
            />
            <div className="pref-row">
              <span>物品视图</span>
              <div className="pref-tabs" role="group" aria-label="物品视图">
                {(["grid", "list"] as const).map((view) => {
                  const Icon = view === "grid" ? Grid2x2 : List;
                  return (
                    <button
                      key={view}
                      disabled={saving}
                      aria-pressed={p.view === view}
                      onClick={() => p.view !== view && apply({ view })}
                    >
                      <Icon size={14} />
                      {view === "grid" ? "网格" : "列表"}
                    </button>
                  );
                })}
              </div>
            </div>
            <SelectRow
              title="默认排序"
              value={p.sort}
              change={(sort) => apply({ sort })}
              busy={saving}
              choices={{
                added: "最近新增",
                purchased: "最近购买",
                name: "按名称",
              }}
            />
          </Group>
          <Group icon={Boxes} title="物品管理">
            <LinkRow
              title="常用分类"
              value={p.quickCategories.length + " / 6"}
              open={() => panel("categories")}
            />
            <SelectRow
              title="新增默认分类"
              value={p.defaultCategory}
              change={(defaultCategory) => apply({ defaultCategory })}
              busy={saving}
              choices={Object.fromEntries(
                Object.keys(catalog).map((key) => [key, key]),
              )}
            />
            <LinkRow
              title="新增默认位置"
              value={p.defaultLocation || "不预填"}
              open={() => panel("location")}
            />
            <p className="pref-note">
              在分类或位置中点新增时，优先使用当前分类或位置。
            </p>
          </Group>
          <Group icon={Cloud} title="家庭与同步">
            <LinkRow
              title="家庭主机"
              value={
                !home.paired
                  ? "未配对"
                  : home.busy
                    ? "连接中"
                    : home.online
                      ? "已连接"
                      : "已配对"
              }
              hint={
                home.paired
                  ? "同步、核对物品和管理连接"
                  : "连接家里的 Windows 电脑"
              }
              open={host}
            />
            <SwitchRow
              title="自动同步"
              hint={
                p.autoSync
                  ? "打开应用和保存物品时同步"
                  : "配对时同步一次，之后需手动同步"
              }
              on={p.autoSync}
              toggle={() => apply({ autoSync: !p.autoSync })}
              busy={saving}
            />
            <LinkRow
              title="本机数据"
              value={home.items.length + " 件物品"}
              open={() => panel("storage")}
            />
          </Group>
          <Group icon={SlidersHorizontal} title="问答与应用">
            <LinkRow
              title="问答模型"
              hint="可选，用模型理解搜索问题"
              value={home.modelEnabled ? "已启用" : "本机查找"}
              open={model}
            />
            <LinkRow
              title={mobile && home.personalInstall ? "更新与续签" : "检查更新"}
              value={version}
              open={updates}
            />
            <LinkRow title="关于家有" open={() => panel("about")} />
          </Group>
        </div>
        <div className="prefs-foot">
          <button className="link" onClick={() => panel("reset")}>
            <RotateCcw size={14} />
            恢复默认偏好
          </button>
        </div>
      </div>
    </main>
  );
}

function Categories({
  selected,
  change,
}: {
  selected: string[];
  change: (value: string[]) => void;
}) {
  function move(index: number, offset: number) {
    const next = [...selected];
    [next[index], next[index + offset]] = [next[index + offset], next[index]];
    change(next);
  }
  return (
    <div className="stack">
      <p className="subtle">
        最多选 6 个。选中的分类会出现在电脑侧栏，并排在「全部分类」前面。
      </p>
      <div className="pinned-categories">
        {selected.map((name, i) => (
          <div key={name} className="row">
            <CategoryIcon name={name} size={17} />
            <b>{name}</b>
            <button
              className="icon"
              aria-label={"上移" + name}
              disabled={!i}
              onClick={() => move(i, -1)}
            >
              <ArrowUp size={16} />
            </button>
            <button
              className="icon"
              aria-label={"下移" + name}
              disabled={i === selected.length - 1}
              onClick={() => move(i, 1)}
            >
              <ArrowDown size={16} />
            </button>
            <button
              className="icon"
              aria-label={"取消常用" + name}
              onClick={() => change(selected.filter((n) => n !== name))}
            >
              <X size={16} />
            </button>
          </div>
        ))}
      </div>
      <div className="between">
        <b>其他分类</b>
        <span className="subtle">
          {selected.length === 6
            ? "已选满，请先移出一个分类"
            : selected.length + " / 6"}
        </span>
      </div>
      <div className="pref-options">
        {Object.keys(catalog)
          .filter((key) => !selected.includes(key))
          .map((name) => (
            <button
              key={name}
              className="outline"
              disabled={selected.length >= 6}
              onClick={() => change([...selected, name])}
            >
              <CategoryIcon name={name} size={15} />
              {name}
            </button>
          ))}
      </div>
    </div>
  );
}

export function PreferencesDialog({
  panel,
  close,
}: {
  panel: PreferencePanel;
  close: () => void;
}) {
  const home = useHome();
  const p = home.preferences;
  const { save, saving, error } = usePreferenceWrite();
  const [selected, setSelected] = useState(p.quickCategories);
  const [place, setPlace] = useState(p.defaultLocation);
  const locations = [
    ...new Set(home.items.map((i) => i.location).filter(Boolean)),
  ];
  const title = {
    reset: "恢复默认偏好",
    categories: "常用分类",
    location: "新增默认位置",
    storage: "本机数据",
    about: "关于家有",
  }[panel];
  const readOnly = panel === "storage" || panel === "about";
  const patch: Patch =
    panel === "categories"
      ? { quickCategories: selected }
      : panel === "location"
        ? { defaultLocation: place.trim() }
        : defaultPreferences;
  const unchanged =
    panel === "categories"
      ? JSON.stringify(selected) === JSON.stringify(p.quickCategories)
      : panel === "location" && place.trim() === p.defaultLocation;
  async function submit() {
    if (await save(patch)) close();
  }
  return (
    <Dialog
      title={title}
      close={close}
      locked={saving}
      footer={
        !readOnly && (
          <>
            <ErrorNotice text={error} />
            <div className="between">
              <button className="plain" disabled={saving} onClick={close}>
                取消
              </button>
              <button
                className="primary"
                disabled={saving || unchanged}
                onClick={() => void submit()}
              >
                {saving ? "保存中…" : panel === "reset" ? "确认恢复" : "保存"}
              </button>
            </div>
          </>
        )
      }
    >
      {panel === "categories" && (
        <Categories selected={selected} change={setSelected} />
      )}
      {panel === "location" && (
        <div className="stack">
          <label>
            存放位置
            <input
              autoFocus
              value={place}
              list="saved-places"
              placeholder="例如，主卧 / 衣柜"
              onChange={(e) => setPlace(e.currentTarget.value)}
            />
          </label>
          <datalist id="saved-places">
            {locations.map((v) => (
              <option key={v} value={v} />
            ))}
          </datalist>
          <button
            className="link"
            onClick={() => setPlace("")}
            disabled={!place}
          >
            清空，新增时不预填
          </button>
          {locations.length > 0 && (
            <>
              <span className="subtle">已有位置</span>
              <div className="pref-options">
                {locations.slice(0, 8).map((v) => (
                  <button
                    className="outline"
                    key={v}
                    onClick={() => setPlace(v)}
                  >
                    {v}
                  </button>
                ))}
              </div>
            </>
          )}
        </div>
      )}
      {panel === "reset" && (
        <div className="stack">
          <p>
            恢复这台设备的首页、视图、排序、常用分类和新增默认值，并打开自动同步。
          </p>
          {!p.autoSync && home.paired && (
            <p className="warning">
              恢复后，待同步的物品和照片将开始上传到家庭主机。
            </p>
          )}
          <p className="subtle">
            物品、照片、搭配、配对和问答模型配置都会保留。
          </p>
        </div>
      )}
      {panel === "storage" && (
        <div className="stack">
          <dl className="local-counts">
            {Object.entries({
              物品总数: home.items.length,
              "当前封面（去重）": new Set(
                home.items.map((item) => item.photo_hash).filter(Boolean),
              ).size,
              待同步: home.items.filter((i) => i.pending).length,
              需核对: home.items.filter((i) => i.conflict).length,
              本机搭配: home.outfits.length,
            }).map(([label, value]) => (
              <div key={label}>
                <dt>{label}</dt>
                <dd>{value}</dd>
              </div>
            ))}
          </dl>
          <p className="hint-panel">
            物品和照片通过家庭主机共享。搭配和偏好只保留在这台设备上。卸载前请确认没有待同步或待核对的物品。
          </p>
        </div>
      )}
      {panel === "about" && (
        <div className="stack about-home">
          <img src={brand} width={64} height={64} alt="" />
          <h2>家有</h2>
          <span className="subtle">
            {home.version === "演示版"
              ? home.version
              : "版本 " + home.version + "（" + home.build + "）"}{" "}
            ·{" "}
            {home.platform === "ios"
              ? "iPhone"
              : home.platform === "windows"
                ? "Windows"
                : "macOS"}
          </span>
          <p>
            管理家中的物品、位置与穿搭。家庭主机离线时仍可录入、编辑和查找。
          </p>
          <p className="subtle">
            普通查找始终在本机完成。启用问答模型后，只有使用「AI
            理解」才会向你配置的服务发送当前问题。
          </p>
        </div>
      )}
    </Dialog>
  );
}
