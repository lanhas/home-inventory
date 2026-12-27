// In-memory adapter for the real React screens. The build prepends the same
// fictional household used by prototype/data.js. Never open a native channel.
import { defaultPreferences, type Routes, type Snapshot } from "../src/bridge";
import { validateDraft, type Item } from "../src/inventory";

declare const categories: { name: string }[];
declare const items: {
  id: number;
  name: string;
  sub: string;
  c: number;
  photo: number;
  loc: string;
  tags: string;
  bought: string;
}[];
type Request = {
  [K in keyof Routes]: { id: number; method: K; args: Routes[K][0] };
}[keyof Routes];

const inventory = items.map<Item>((row) => ({
  id: String(row.id),
  name: row.name,
  category: categories[row.c].name,
  subcategory: row.sub,
  location: row.loc,
  tags: row.tags.split(" "),
  photo_hash: String(row.photo),
  purchased_on: row.bought,
  created_at: row.bought + "T07:12:00Z",
  revision: 1,
  editKey: row.id + "-1",
  pending: false,
}));
const scarf = inventory[0];
const state: Snapshot = {
  preferences: { ...defaultPreferences },
  modelEnabled: false,
  items: inventory,
  outfits: [{ id: "winter", name: "冬日通勤", itemIds: ["1", "0", "2"] }],
  platform: window.matchMedia("(max-width: 640px)").matches ? "ios" : "macos",
  personalInstall: false,
  version: "演示版",
  build: 0,
  online: location.hash !== "#offline",
  paired: true,
  busy: false,
  status: "已同步",
  lastSync: new Date().toISOString(),
  address: null,
};
function send(message: unknown) {
  window.__jiayouReceive?.(JSON.stringify(message));
}
const control = (id: string) =>
  document.getElementById(id) as HTMLButtonElement;
function publish() {
  const pending = inventory.filter((item) => item.pending).length;
  const hasConflict = inventory.some((item) => item.conflict);
  state.status = !state.online
    ? "主机离线"
    : hasConflict
      ? "有物品需核对"
      : "已同步";
  if (!state.preferences.autoSync) state.status = "自动同步已关闭";
  if (pending) state.status += " · " + pending + " 待同步";
  control("everyday").setAttribute(
    "aria-pressed",
    String(state.online && !hasConflict),
  );
  control("offline").setAttribute("aria-pressed", String(!state.online));
  control("conflict").setAttribute("aria-pressed", String(hasConflict));
  send({ type: "state", state });
}
if (location.hash === "#conflict") {
  scarf.conflict = {
    ...scarf,
    name: "砖红色围巾",
    location: "玄关 / 挂架",
    tags: ["通勤", "羊毛"],
    revision: 2,
    editKey: "remote",
  };
  scarf.location = "主卧 / 衣柜 / 叠放区";
  scarf.revision = 2;
  scarf.editKey = "local";
}
control("offline").onclick = () => {
  state.online = false;
  publish();
};
control("everyday").onclick = () => {
  state.online = true;
  state.lastSync = new Date().toISOString();
  if (state.preferences.autoSync)
    inventory.forEach((item) => (item.pending = false));
  publish();
};
function restart(hash: string) {
  location.hash = hash;
  location.reload();
}
control("conflict").onclick = () => restart("conflict");
control("reset").onclick = () =>
  restart(
    location.pathname.endsWith("settings-preview.html")
      ? "settings"
      : "everyday",
  );

const pictures = new Map<string, string>();
async function photo(hash: string) {
  if (pictures.has(hash)) return pictures.get(hash)!;
  const image = document.getElementById("catalog") as HTMLImageElement;
  await image.decode();
  const cell = Number(hash),
    canvas = document.createElement("canvas");
  const w = image.naturalWidth / 4,
    h = image.naturalHeight / 4;
  canvas.width = w;
  canvas.height = h;
  canvas
    .getContext("2d")!
    .drawImage(
      image,
      (cell % 4) * w,
      Math.floor(cell / 4) * h,
      w,
      h,
      0,
      0,
      w,
      h,
    );
  const url = canvas.toDataURL();
  pictures.set(hash, url);
  return url;
}
let serial = 16;
function choose() {
  return new Promise<{ ticket: string; preview: string } | null>(
    (resolve, reject) => {
      const input = document.createElement("input");
      input.type = "file";
      input.accept = "image/png,image/jpeg,image/webp";
      input.oncancel = () => resolve(null);
      input.onchange = () => {
        const file = input.files?.[0];
        if (!file) return resolve(null);
        if (
          file.size > 20 * 1024 * 1024 ||
          !/^image\/(png|jpeg|webp)$/.test(file.type)
        )
          return reject(
            new Error("请选择 20 MiB 内的 JPEG、PNG 或 WebP 照片。"),
          );
        const ticket = "file-" + ++serial;
        const preview = URL.createObjectURL(file);
        pictures.set(ticket, preview);
        resolve({ ticket, preview });
      };
      input.click();
    },
  );
}

async function invoke(event: Request): Promise<Routes[keyof Routes][1]> {
  switch (event.method) {
    case "savePreferences": {
      const paused = !state.preferences.autoSync;
      if (
        event.args.defaultLocation &&
        Array.from(event.args.defaultLocation).length > 512
      )
        throw Error("默认位置最多 512 个字");
      Object.assign(state.preferences, event.args);
      if (paused && state.preferences.autoSync && state.online)
        for (const item of inventory) item.pending = false;
      publish();
      return null;
    }
    case "modelSettings":
      return { baseUrl: "", model: "", hasKey: false, enabled: false };
    case "testModel":
    case "saveModel":
      throw Error("离线演示不会保存密钥或连接模型，请在客户端内配置。");
    case "snapshot":
      return state;
    case "photo":
      return photo(event.args.hash);
    case "selectPhoto":
      return choose();
    case "discardPhoto": {
      const url = pictures.get(event.args.ticket);
      if (url && !inventory.some((i) => i.photo_hash === event.args.ticket)) {
        URL.revokeObjectURL(url);
        pictures.delete(event.args.ticket);
      }
      return null;
    }
    case "add": {
      const id = "new-" + ++serial;
      inventory.unshift({
        ...validateDraft(event.args),
        id,
        created_at: new Date().toISOString(),
        pending: !state.online || !state.preferences.autoSync,
        photo_hash: event.args.ticket ?? "",
        revision: 1,
        editKey: id,
      });
      publish();
      return id;
    }
    case "edit": {
      const args = event.args;
      const item = inventory.find((i) => i.id === args.id)!;
      if (item.editKey !== args.expectedKey || item.conflict)
        throw Error("请先核对新的修改。");
      if (
        args.category !== "衣橱" &&
        state.outfits.some((o) => o.itemIds.includes(item.id))
      )
        throw Error("这件衣物正在搭配中使用，请先从搭配中移除再更改分类。");
      Object.assign(item, validateDraft(args), {
        revision: item.revision! + 1,
        editKey: "edit-" + ++serial,
        pending: !state.online || !state.preferences.autoSync,
        photo_hash: args.removePhoto ? "" : (args.ticket ?? item.photo_hash),
      });
      publish();
      return null;
    }
    case "resolveConflict": {
      const item = inventory.find((i) => i.id === event.args.id)!;
      if (!item.conflict || item.conflict.editKey !== event.args.remoteKey)
        throw Error("请重新核对。");
      if (event.args.keepLocal) {
        item.pending = !state.online || !state.preferences.autoSync;
        item.editKey = "edit-" + ++serial;
        item.revision = 3;
      } else Object.assign(item, item.conflict);
      delete item.conflict;
      publish();
      return null;
    }
    case "saveOutfit":
    case "deleteOutfit":
      state.outfits = state.outfits.filter((o) => o.id !== event.args.id);
      if (event.method === "saveOutfit")
        state.outfits.unshift({
          ...event.args,
          id: event.args.id ?? "outfit-" + ++serial,
        });
      publish();
      return null;
    case "sync":
      inventory.forEach((item) => (item.pending = false));
      control("everyday").click();
      return null;
    default:
      throw Error("这里仅演示物品编辑，不会连接真实设备或账号。");
  }
}
window.webkit = {
  messageHandlers: {
    jiayou: {
      postMessage(message) {
        const event = JSON.parse(message);
        if (event.type === "ready") {
          publish();
          return;
        }
        void invoke(event).then(
          (data) => send({ type: "reply", id: event.id, data }),
          (e: Error) => send({ type: "reply", id: event.id, error: e.message }),
        );
      },
    },
  },
};

// Enter through the exact same buttons as a desktop or narrow-screen user.
function enter(label: string, done: () => void) {
  const button = document.querySelector<HTMLButtonElement>(
    'button[aria-label="' + label + '"]',
  );
  if (button) {
    button.click();
    done();
    return;
  }
  const observer = new MutationObserver(() => {
    const node = document.querySelector<HTMLButtonElement>(
      'button[aria-label="' + label + '"]',
    );
    if (node) {
      observer.disconnect();
      node.click();
      done();
    }
  });
  observer.observe(document.getElementById("root")!, {
    childList: true,
    subtree: true,
  });
}
document.addEventListener("DOMContentLoaded", () =>
  location.hash === "#settings" ||
  (location.pathname.endsWith("settings-preview.html") && !location.hash)
    ? enter("设置", () => {})
    : enter("全部物品", () => enter(scarf.name, () => {})),
);
