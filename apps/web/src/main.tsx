import { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  ArrowLeft,
  ChevronRight,
  Download,
  Ellipsis,
  Grid2x2,
  House,
  Layers,
  ListTree,
  MapPin,
  MessageSquare,
  PackageOpen,
  Plus,
  Server,
  Settings as SettingsIcon,
  type LucideIcon,
} from "lucide-react";
import "./style.css";
import brand from "./art/brand.svg";
import { type Snapshot, problem } from "./bridge";
import { bridge, CategoryIcon, Dialog, Home } from "./common";
import { type Item, type Outfit } from "./inventory";
import Ask from "./Ask";
import { Browse, Directory, titleOf, type Route } from "./Browse";
import { ItemEditor, Detail, type InitialValues } from "./Items";
import { OutfitEditor, Outfits } from "./Outfits";
import { Updates } from "./Updates";
import { Connection } from "./Connection";
import { ModelSettings } from "./ModelSettings";
import { Settings, PreferencesDialog, type PreferencePanel } from "./Settings";

type Overlay =
  | { name: "updates" | "connection" | "more" | "model" }
  | { name: "preferences"; panel: PreferencePanel }
  | { name: "item"; id: string; fromHost?: boolean; startEditing?: boolean }
  | { name: "add"; values: InitialValues }
  | { name: "compose"; start?: Item; original?: Outfit };

const sections: Record<Route["page"], LucideIcon> = {
  ask: MessageSquare,
  items: Grid2x2,
  places: MapPin,
  categories: ListTree,
  outfits: Layers,
};

function Status({ home }: { home: Snapshot }) {
  return (
    <span
      className={"sync-label " + (home.online ? "online" : "")}
      title={home.status}
    >
      <span className="led" />
      <span>{home.status}</span>
    </span>
  );
}

function App() {
  const [home, setHome] = useState<Snapshot | null>(null);
  const [failure, setFailure] = useState("");
  const [route, setRoute] = useState<Route>({ page: "ask" });
  const [settings, setSettings] = useState(false);
  const [sub, setSub] = useState("");
  const [modal, setModal] = useState<Overlay | null>(null);
  const [toast, setToast] = useState<{ text: string; editId?: string } | null>(
    null,
  );
  const body = useRef<HTMLElement>(null);
  const screen = useRef<HTMLDivElement>(null);
  const boot = () => {
    setFailure("");
    bridge.invoke("snapshot", null).then(
      (data) => {
        setRoute({ page: data.preferences.startPage });
        setHome(data);
      },
      (e) => setFailure(problem(e)),
    );
  };
  useEffect(() => {
    const off = bridge.watch((event) => {
      if (event.type === "state") setHome(event.state);
      if (event.type === "updates")
        setModal((active) => active ?? { name: "updates" });
    });
    boot();
    return off;
  }, []);
  const mounted = !!home;
  useEffect(() => {
    if (mounted) bridge.ready();
  }, [mounted]);
  useEffect(() => {
    if (!toast) return;
    if (modal) {
      setToast(null);
      return;
    }
    const timer = setTimeout(() => setToast(null), toast.editId ? 8000 : 2600);
    return () => clearTimeout(timer);
  }, [toast, modal]);
  useEffect(() => {
    if (screen.current) screen.current.inert = !!modal;
  }, [modal]);
  useEffect(() => {
    if (body.current) body.current.scrollTop = 0;
  }, [route]);

  if (!home)
    return (
      <div className="splash">
        <img alt="家有" src={brand} />
        {failure || "正在读取本机物品…"}
        {failure && (
          <button className="secondary" onClick={boot}>
            重试
          </button>
        )}
      </div>
    );

  const go = (next: Route) => {
    setSettings(false);
    setRoute(next);
    setSub("");
    setModal(null);
  };
  const close = () => setModal(null);
  const showSettings = () => {
    close();
    setSettings(true);
  };
  const add = (withPhoto = false) => {
    const context = route.page === "items" ? route : undefined;
    setModal({
      name: "add",
      values: {
        category: context?.category ?? home.preferences.defaultCategory,
        subcategory: context?.category ? sub : undefined,
        location: context?.location ?? home.preferences.defaultLocation,
        withPhoto,
      },
    });
  };
  const open = (item: Item) => setModal({ name: "item", id: item.id });
  const edit = (original?: Outfit) => setModal({ name: "compose", original });
  const list = () => go({ page: "items" });
  const wardrobe = () => go({ page: "items", category: "衣橱" });
  const host = () => setModal({ name: "connection" });
  const updates = () => setModal({ name: "updates" });
  const saved = (id: string, name: string) => {
    close();
    setToast({ text: "已保存「" + name + "」到本机", editId: id });
    if (route.page !== "items") go({ page: "ask" });
    else setRoute({ ...route });
  };
  const nav = (page: Route["page"], category?: string) => {
    const dest: Route = page === "items" ? { page, category } : { page };
    const Icon = sections[page];
    const title = titleOf(dest);
    const selected =
      !settings &&
      route.page === page &&
      (route.page !== "items" || route.category === category);
    const count =
      page === "items"
        ? category
          ? home.items.filter((item) => item.category === category).length
          : home.items.length
        : page === "outfits"
          ? home.outfits.length
          : null;
    return (
      <button
        key={category || page}
        className="nav-item"
        aria-label={title}
        aria-current={selected ? "page" : undefined}
        onClick={() => go(dest)}
      >
        {category ? <CategoryIcon name={category} /> : <Icon size={19} />}
        <span>{title}</span>
        {count !== null && <small>{count}</small>}
      </button>
    );
  };
  const current =
    modal?.name === "item"
      ? home.items.find((item) => item.id === modal.id)
      : undefined;
  const detailRoute =
    route.page === "items" &&
    (!!route.category || route.location !== undefined);
  const up = () => {
    if (detailRoute) go({ page: route.category ? "categories" : "places" });
  };
  const title = titleOf(route);
  return (
    <Home.Provider value={home}>
      <div className="shell" ref={screen}>
        <aside>
          <div className="brand">
            <img width={34} height={34} src={brand} alt="" />
            家有
          </div>
          <nav className="rail" aria-label="主要功能">
            {nav("ask")}
            {nav("items")}
            {nav("places")}
            {nav("outfits")}
            {home.preferences.quickCategories.length > 0 && (
              <div className="eyebrow">常用分类</div>
            )}
            {home.preferences.quickCategories.map((key) => nav("items", key))}
            {nav("categories")}
          </nav>
          <div className="sidebar-foot">
            <div className="settings-nav">
              <button
                className="nav-item"
                aria-label="设置"
                onClick={showSettings}
                aria-current={settings ? "page" : undefined}
              >
                <SettingsIcon size={19} />
                设置
              </button>
              {!settings && (
                <button
                  className="icon"
                  title="检查更新"
                  aria-label="检查更新"
                  onClick={updates}
                >
                  <Download size={18} />
                </button>
              )}
            </div>
            <button
              className="nav-item host-link"
              aria-label={settings ? "主机状态" : "家庭主机"}
              onClick={host}
            >
              <Server size={20} />
              <span>
                家庭主机
                <Status home={home} />
              </span>
              <ChevronRight size={15} />
            </button>
          </div>
        </aside>
        <div className={settings ? "workspace showing-settings" : "workspace"}>
          {settings && (
            <Settings
              back={() => setSettings(false)}
              host={host}
              updates={updates}
              model={() => setModal({ name: "model" })}
              panel={(panel) => setModal({ name: "preferences", panel })}
            />
          )}
          <header className="topbar">
            <div className="desktop-crumb">
              <House size={17} />
              <button onClick={() => go({ page: "ask" })}>我的家</button>
              <ChevronRight size={14} />
              {detailRoute && (
                <>
                  <button onClick={up}>
                    {route.category ? "全部分类" : "存放位置"}
                  </button>
                  <ChevronRight size={14} />
                </>
              )}
              <b>{title}</b>
            </div>
            <button className="primary top-add" onClick={() => add()}>
              <Plus size={17} />
              新增物品
            </button>
            <div className="mobile-head">
              {detailRoute ? (
                <button className="icon" aria-label="返回" onClick={up}>
                  <ArrowLeft size={22} />
                </button>
              ) : (
                <img src={brand} alt="" width={27} height={27} />
              )}
              <b>{route.page === "ask" ? "家有" : title}</b>
              <button
                className="mobile-host"
                aria-label="家庭主机"
                onClick={host}
              >
                <Status home={home} />
              </button>
              <button className="icon" aria-label="设置" onClick={showSettings}>
                <SettingsIcon size={19} />
              </button>
              <button className="icon" aria-label="检查更新" onClick={updates}>
                <Download size={19} />
              </button>
            </div>
          </header>
          <main ref={body}>
            <div className="content">
              {route.page === "ask" && (
                <Ask
                  items={home.items}
                  add={() => add(true)}
                  open={open}
                  browse={list}
                />
              )}
              {route.page === "items" && (
                <Browse
                  key={title}
                  route={route}
                  sub={sub}
                  setSub={setSub}
                  open={open}
                  add={() => add()}
                  compose={() => edit()}
                />
              )}
              {route.page === "outfits" && (
                <Outfits edit={edit} open={open} wardrobe={wardrobe} />
              )}
              {(route.page === "categories" || route.page === "places") && (
                <Directory
                  key={route.page}
                  places={route.page === "places"}
                  go={go}
                  add={() => add()}
                />
              )}
            </div>
          </main>
          <nav className="mobile-nav" aria-label="底部导航">
            {nav("ask")}
            {nav("items")}
            <button className="nav-item central" onClick={() => add()}>
              <Plus size={23} />
              <span>新增</span>
            </button>
            {nav("categories")}
            <button
              className="nav-item"
              onClick={() => setModal({ name: "more" })}
            >
              <Ellipsis size={20} />
              <span>更多</span>
            </button>
          </nav>
        </div>
      </div>
      {modal?.name === "more" && (
        <Dialog title="更多" close={close}>
          {nav("places")}
          {nav("outfits")}
          <button className="nav-item" aria-label="设置" onClick={showSettings}>
            <SettingsIcon size={19} />
            设置
          </button>
          <button className="nav-item" onClick={host}>
            <Server size={19} />
            家庭主机
          </button>
          <button className="nav-item" onClick={updates}>
            <Download size={19} />
            检查更新
          </button>
        </Dialog>
      )}
      {modal?.name === "model" && <ModelSettings close={close} />}
      {modal?.name === "preferences" && (
        <PreferencesDialog panel={modal.panel} close={close} />
      )}
      {modal?.name === "updates" && <Updates close={close} />}
      {modal?.name === "connection" && (
        <Connection
          close={close}
          open={(item) =>
            setModal({ name: "item", id: item.id, fromHost: true })
          }
        />
      )}
      {modal?.name === "add" && (
        <ItemEditor initial={modal.values} close={close} done={saved} />
      )}
      {modal?.name === "item" && current && (
        <Detail
          item={current}
          startEditing={modal.startEditing}
          close={modal.fromHost ? host : close}
          compose={(original) =>
            setModal({ name: "compose", start: current, original })
          }
        />
      )}
      {modal?.name === "compose" && (
        <OutfitEditor
          initial={modal.original}
          start={modal.start}
          close={close}
          done={() => {
            go({ page: "outfits" });
            setToast({ text: "搭配已保存到本机" });
          }}
        />
      )}
      {toast && !modal && (
        <div
          className={toast.editId ? "toast with-action" : "toast"}
          role="status"
        >
          <PackageOpen size={17} />
          <span>{toast.text}</span>
          {toast.editId && (
            <button
              className="secondary"
              onClick={() =>
                setModal({
                  name: "item",
                  id: toast.editId!,
                  startEditing: true,
                })
              }
            >
              继续编辑
            </button>
          )}
        </div>
      )}
    </Home.Provider>
  );
}

createRoot(document.getElementById("root")!).render(<App />);
