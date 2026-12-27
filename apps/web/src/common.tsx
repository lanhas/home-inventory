import {
  useEffect,
  useRef,
  useState,
  createContext,
  useContext,
  type ReactNode,
} from "react";
import {
  Apple,
  Armchair,
  Baby,
  BookOpen,
  Boxes,
  Check,
  CircleHelp,
  Cpu,
  Flower2,
  HousePlug,
  ImageOff,
  MapPin,
  PawPrint,
  Pill,
  ScrollText,
  Shirt,
  SoapDispenserDroplet,
  Sparkles,
  Utensils,
  Volleyball,
  Wrench,
  X,
  type LucideIcon,
} from "lucide-react";
import { syncStatus, type Item } from "./inventory";
import { DesktopBridge, type Snapshot } from "./bridge";

export const bridge = new DesktopBridge(window);
export const Home = createContext<Snapshot | null>(null);
export function useHome() {
  const home = useContext(Home);
  if (!home) throw new Error("无法读取应用状态");
  return home;
}

const iconMap: Record<string, LucideIcon> = {
  衣橱: Shirt,
  食品饮料: Apple,
  日用清洁: SoapDispenserDroplet,
  家用电器: HousePlug,
  花草园艺: Flower2,
  数码办公: Cpu,
  厨房餐具: Utensils,
  家具家纺: Armchair,
  个护美妆: Sparkles,
  医药健康: Pill,
  工具维修: Wrench,
  图书文娱: BookOpen,
  运动旅行: Volleyball,
  母婴儿童: Baby,
  宠物用品: PawPrint,
  证件资料: ScrollText,
  其他物品: Boxes,
};
export function CategoryIcon({
  name,
  size = 20,
}: {
  name: string;
  size?: number;
}) {
  const Icon = iconMap[name] ?? CircleHelp;
  return <Icon size={size} aria-hidden />;
}

const thumbs = new Map<string, string>();
const active = new Map<string, Promise<string>>();
const queue: (() => void)[] = [];
let inFlight = 0;

// The bridge serves only photos referenced by real inventory IDs. Bound memory
// and native decoding concurrency even when several outfits share a photograph.
function thumbnail(hash: string) {
  const cached = thumbs.get(hash);
  if (cached) {
    thumbs.delete(hash);
    thumbs.set(hash, cached);
    return Promise.resolve(cached);
  }
  const loading = active.get(hash);
  if (loading) return loading;
  const request = new Promise<string>((resolve, reject) => {
    const start = () => {
      inFlight++;
      bridge
        .invoke("photo", { hash, full: false })
        .then((data) => {
          while (thumbs.size >= 32) thumbs.delete(thumbs.keys().next().value!);
          thumbs.set(hash, data);
          resolve(data);
        }, reject)
        .finally(() => {
          active.delete(hash);
          inFlight--;
          queue.shift()?.();
        });
    };
    if (inFlight >= 3) queue.push(start);
    else start();
  });
  active.set(hash, request);
  return request;
}

export function Photo({
  item,
  full = false,
  alt,
}: {
  item: Item;
  full?: boolean;
  alt?: string;
}) {
  const frame = useRef<HTMLSpanElement>(null);
  const [src, setSrc] = useState("");
  const [failed, setFailed] = useState(false);
  const hash = item.photo_hash;
  useEffect(() => {
    setSrc("");
    setFailed(false);
    if (!hash) return;
    let alive = true;
    const load = () => {
      const request = full
        ? bridge.invoke("photo", { hash, full: true })
        : thumbnail(hash);
      request.then(
        (url) => {
          if (alive) setSrc(url);
        },
        () => {
          if (alive) setFailed(true);
        },
      );
    };
    let observer: IntersectionObserver | undefined;
    if (full || !("IntersectionObserver" in window)) load();
    else {
      observer = new IntersectionObserver(
        (entries) => {
          if (entries.some((e) => e.isIntersecting)) {
            observer?.disconnect();
            load();
          }
        },
        { rootMargin: "125px" },
      );
      if (frame.current) observer.observe(frame.current);
    }
    return () => {
      alive = false;
      observer?.disconnect();
    };
  }, [hash, full]);
  return (
    <span className={"photo" + (full ? " large" : "")} ref={frame}>
      {src && !failed ? (
        <img alt={alt ?? item.name} src={src} onError={() => setFailed(true)} />
      ) : failed ? (
        <span className="missing" title="图片读取失败">
          <ImageOff />
        </span>
      ) : (
        <CategoryIcon name={item.category} size={full ? 62 : 32} />
      )}
      {full && failed && <small>无法显示图片，请检查同步状态。</small>}
    </span>
  );
}

export function Status({ item }: { item: Item }) {
  return (
    <span
      className={
        item.conflict
          ? "badge conflict"
          : item.pending
            ? "badge pending"
            : "badge"
      }
    >
      {syncStatus(item)}
    </span>
  );
}
export function ItemGrid({
  items,
  open,
  selection,
  list = false,
}: {
  items: Item[];
  open: (item: Item) => void;
  selection?: string[];
  list?: boolean;
}) {
  const [limit, setLimit] = useState(48);
  return (
    <>
      <div
        className={
          "item-grid" +
          (selection ? " selectable" : list ? " inventory-list" : "")
        }
      >
        {items.slice(0, limit).map((item) => {
          const selected = selection?.includes(item.id);
          return (
            <button
              className={"item" + (selected ? " selected" : "")}
              key={item.id}
              onClick={() => open(item)}
              type="button"
              aria-label={item.name}
              aria-pressed={selected}
            >
              <Photo item={item} />
              {(item.pending || item.conflict) && <Status item={item} />}
              {selection && (
                <span className="tick">{selected && <Check size={16} />}</span>
              )}
              <b>{item.name}</b>
              {list && (
                <span className="item-class">
                  {item.category} / {item.subcategory}
                </span>
              )}
              <small>
                <MapPin size={13} />
                <span>{item.location || "未设位置"}</span>
              </small>
            </button>
          );
        })}
      </div>
      {items.length > limit && (
        <button
          className="secondary load-more"
          onClick={() => setLimit((n) => n + 48)}
        >
          显示更多（还有 {items.length - limit} 条）
        </button>
      )}
    </>
  );
}

export function Dialog({
  title,
  close,
  children,
  locked = false,
  wide = false,
  action,
  footer,
}: {
  title: string;
  close: () => void;
  children: ReactNode;
  locked?: boolean;
  wide?: boolean;
  action?: ReactNode;
  footer?: ReactNode;
}) {
  const box = useRef<HTMLDivElement>(null);
  const previous = useRef(document.activeElement);
  useEffect(() => {
    const restore = previous.current;
    const current = box.current;
    if (!current?.contains(document.activeElement)) current?.focus();
    return () => {
      if (restore instanceof HTMLElement && restore.isConnected)
        restore.focus({ preventScroll: true });
    };
  }, []);
  return (
    <div className="scrim">
      <div
        className={"dialog" + (wide ? " wide" : "")}
        ref={box}
        tabIndex={-1}
        role="dialog"
        aria-modal="true"
        aria-label={title}
        onKeyDown={(e) => {
          if (e.key === "Escape" && !locked && !e.nativeEvent.isComposing) {
            e.stopPropagation();
            close();
            return;
          }
          if (e.key !== "Tab") return;
          const focusables = Array.from(
            box.current!.querySelectorAll<HTMLElement>(
              "button:enabled,input:enabled,select:enabled,textarea:enabled,[tabindex='0']",
            ),
          ).filter((node) => node.getClientRects().length > 0);
          const first = focusables[0],
            last = focusables[focusables.length - 1];
          if (!first) {
            e.preventDefault();
            return;
          }
          if (
            e.shiftKey &&
            (document.activeElement === first ||
              document.activeElement === box.current)
          ) {
            last.focus();
            e.preventDefault();
          } else if (!e.shiftKey && document.activeElement === last) {
            first.focus();
            e.preventDefault();
          }
        }}
      >
        <header className="between">
          <h2>{title}</h2>
          <div className="row">
            {action}
            <button
              className="icon"
              aria-label="关闭"
              disabled={locked}
              onClick={close}
            >
              <X size={21} />
            </button>
          </div>
        </header>
        <div className="dialog-content">{children}</div>
        {footer && <footer>{footer}</footer>}
      </div>
    </div>
  );
}

export function ErrorNotice({ text }: { text: string }) {
  return text ? (
    <p role="alert" className="warning">
      {text}
    </p>
  ) : null;
}
export function shortTime(raw: string) {
  return new Intl.DateTimeFormat("zh-CN", {
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).format(new Date(raw));
}
