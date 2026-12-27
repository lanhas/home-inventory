import type { Item, Outfit, Draft } from "./inventory";

export interface Preferences {
  startPage: "ask" | "items" | "categories" | "places" | "outfits";
  sort: "added" | "purchased" | "name";
  view: "grid" | "list";
  showRecent: boolean;
  quickCategories: string[];
  defaultCategory: string;
  defaultLocation: string;
  autoSync: boolean;
}

export const defaultPreferences: Preferences = {
  startPage: "ask",
  sort: "added",
  view: "grid",
  showRecent: true,
  quickCategories: [
    "衣橱",
    "食品饮料",
    "日用清洁",
    "家用电器",
    "花草园艺",
    "数码办公",
  ],
  defaultCategory: "其他物品",
  defaultLocation: "",
  autoSync: true,
};

export interface ModelSettingsData {
  baseUrl: string;
  model: string;
  enabled: boolean;
  hasKey: boolean;
}
export type ModelDraft = Omit<ModelSettingsData, "hasKey"> & {
  key?: string | null;
};

export interface Snapshot {
  preferences: Preferences;
  modelEnabled: boolean;
  items: Item[];
  outfits: Outfit[];
  paired: boolean;
  online: boolean;
  busy: boolean;
  address: string | null;
  status: string;
  lastSync: string | null;
  platform: string;
  personalInstall: boolean;
  version: string;
  build: number;
}

export interface Audit {
  records: number;
  photos: number;
  seq: number;
}

export interface AvailableUpdate {
  version: string;
  build: number;
  notes: string;
  size: number;
  store: "App Store" | "TestFlight" | null;
}

// Protocol surface. No file paths, database handles, household credentials,
// arbitrary URLs, SQL statements or executable commands cross this boundary.
export interface Routes {
  snapshot: [null, Snapshot];
  savePreferences: [Partial<Preferences>, null];
  modelSettings: [null, ModelSettingsData];
  saveModel: [ModelDraft, ModelSettingsData];
  clearModel: [null, null];
  testModel: [ModelDraft, null];
  interpretQuestion: [{ question: string }, string];
  selectPhoto: [
    { camera: boolean },
    { ticket: string; preview: string } | null,
  ];
  discardPhoto: [{ ticket: string }, null];
  photo: [{ hash: string; full: boolean }, string];
  add: [Draft & { ticket: string | null }, string];
  edit: [
    Draft & {
      id: string;
      expectedKey: string;
      ticket: string | null;
      removePhoto: boolean;
    },
    null,
  ];
  resolveConflict: [
    { id: string; remoteKey: string; keepLocal: boolean },
    null,
  ];
  saveOutfit: [{ id: string | null; name: string; itemIds: string[] }, null];
  deleteOutfit: [{ id: string }, null];
  sync: [null, null];
  pair: [{ code: string }, null];
  audit: [null, Audit];
  updateAccess: [null, boolean];
  saveAccess: [{ token: string }, null];
  checkUpdate: [null, AvailableUpdate | null];
  download: [null, null];
  cancelUpdate: [null, null];
  install: [null, null];
}

export type Event =
  | { type: "state"; state: Snapshot }
  | { type: "updates" }
  | { type: "progress"; received: number };

type NativeMessage =
  Event | { type: "reply"; id: number; error?: string; data: unknown };

interface Port {
  postMessage(message: string): void;
}
interface WindowsPort extends Port {
  addEventListener(
    name: "message",
    receive: (event: MessageEvent<string>) => void,
  ): void;
}

declare global {
  interface Window {
    webkit?: { messageHandlers?: { jiayou?: Port } };
    chrome?: { webview?: WindowsPort };
    __jiayouReceive?: (message: string) => void;
  }
}

interface Pending {
  resolve: (value: unknown) => void;
  reject: (why: Error) => void;
}

export class DesktopBridge {
  private nextId = 1;
  private pending = new Map<number, Pending>();
  private observers = new Set<(event: Event) => void>();
  private port?: Port;

  constructor(host: Window) {
    this.port = host.webkit?.messageHandlers?.jiayou ?? host.chrome?.webview;
    host.__jiayouReceive = this.receive;
    host.chrome?.webview?.addEventListener("message", (e) =>
      this.receive(e.data),
    );
  }

  private receive = (message: string) => {
    if (typeof message !== "string") return;
    let value: NativeMessage;
    try {
      value = JSON.parse(message);
    } catch {
      return;
    }
    if (!value || typeof value !== "object") return;
    if (value.type === "reply") {
      const task = this.pending.get(value.id);
      if (!task) return;
      this.pending.delete(value.id);
      if (value.error) task.reject(new Error(value.error));
      else task.resolve(value.data);
      return;
    }
    this.observers.forEach((observer) => observer(value));
  };

  watch(callback: (event: Event) => void) {
    this.observers.add(callback);
    return () => {
      this.observers.delete(callback);
    };
  }

  ready() {
    this.port?.postMessage(JSON.stringify({ type: "ready" }));
  }

  invoke<K extends keyof Routes>(
    method: K,
    args: Routes[K][0],
  ): Promise<Routes[K][1]> {
    return new Promise((resolve, reject) => {
      if (!this.port) {
        reject(new Error("请从本机的家有应用打开。"));
        return;
      }
      const id = this.nextId++;
      this.pending.set(id, {
        resolve: (value) => resolve(value as Routes[K][1]),
        reject,
      });
      try {
        this.port.postMessage(
          JSON.stringify({ type: "request", id, method, args }),
        );
      } catch {
        this.pending.delete(id);
        reject(new Error("暂时无法连接本机服务，请重新打开家有。"));
      }
    });
  }
}

export function problem(error: unknown, fallback = "未能完成操作，请重试。") {
  return error instanceof Error && error.message ? error.message : fallback;
}
