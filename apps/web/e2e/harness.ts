import type { Page } from "@playwright/test";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import type { AvailableUpdate, Routes, Snapshot } from "../src/bridge";
import {
  defaultPreferences,
  type Preferences,
  type ModelSettingsData,
} from "../src/bridge";
import type { Item } from "../src/inventory";

export interface MountOptions {
  windows?: boolean;
  preferences?: Partial<Preferences>;
  modelFail?: boolean;
  preferencesFail?: boolean;
  empty?: boolean;
  paired?: boolean;
  personalInstall?: boolean;
  failFirstEdit?: boolean;
  authorized?: boolean;
  offer?: "available" | "current" | "testflight" | "appstore" | "failed";
}

type Method = keyof Routes;
type Request = {
  [K in Method]: { type: "request"; id: number; method: K; args: Routes[K][0] };
}[Method];

declare global {
  interface Window {
    __testJiayouCalls: Method[];
    __testRemoteUpdate: (
      id: string,
      change: Partial<Item>,
      conflict?: boolean,
    ) => void;
  }
}

function initialState(options: MountOptions): Snapshot {
  const paired = options.paired ?? false;
  function item(
    id: string,
    name: string,
    subcategory: string,
    location: string,
    tags: string[],
    purchased_on: string,
    color: string,
  ): Item {
    return {
      id,
      name,
      subcategory,
      location,
      tags,
      purchased_on,
      category: subcategory === "乳品" ? "食品饮料" : "衣橱",
      created_at: purchased_on + "T09:00:00.000Z",
      photo_hash: color.repeat(64),
      pending: !paired,
      revision: 1,
      editKey: id + "-1",
    };
  }
  const items = options.empty
    ? []
    : [
        item(
          "scarf",
          "格纹羊毛围巾",
          "围巾",
          "主卧 / 衣柜 / 上层收纳盒",
          ["冬季", "通勤"],
          "2025-11-18",
          "a",
        ),
        item(
          "jeans",
          "蓝色牛仔裤",
          "裤子",
          "主卧 / 衣柜 / 下层",
          ["通勤", "蓝色"],
          "2025-11-08",
          "b",
        ),
        item(
          "knit",
          "白色针织衫",
          "上衣",
          "主卧 / 衣柜 / 挂衣区",
          ["秋冬", "白色"],
          "2025-10-06",
          "c",
        ),
        item(
          "milk",
          "鲜牛奶",
          "乳品",
          "厨房 / 冰箱",
          ["冷藏"],
          "2025-09-28",
          "d",
        ),
      ];
  return {
    preferences: { ...defaultPreferences, ...options.preferences },
    modelEnabled: false,
    version: "0.4.0",
    build: 4,
    personalInstall: options.personalInstall ?? false,
    platform:
      options.personalInstall ||
      options.offer === "testflight" ||
      options.offer === "appstore"
        ? "ios"
        : options.windows
          ? "windows"
          : "macos",
    address: paired ? "https://inventory.test:8443" : null,
    items,
    outfits: [],
    paired,
    online: paired,
    busy: false,
    status: paired
      ? "已同步"
      : items.length
        ? `尚未配对 · ${items.length} 待同步`
        : "尚未配对",
    lastSync: paired ? "2026-01-01T10:00:00.000Z" : null,
  };
}

/** Test-only port installed before the real release bundle runs. No native
 * process, network, filesystem, credentials, or household service is used. */
export async function mount(page: Page, options: MountOptions = {}) {
  await page.addInitScript(
    ({ state, options }) => {
      let authorized = options.authorized ?? options.offer !== undefined;
      const blankModel: ModelSettingsData = {
        baseUrl: "",
        model: "",
        enabled: false,
        hasKey: false,
      };
      let model = blankModel;
      let choice: string | null = null;
      let sequence = 0;
      let available: AvailableUpdate | null = null;
      let downloaded = false;
      let transfer = 0;
      const windowsListeners = new Set<(event: MessageEvent<string>) => void>();
      window.__testJiayouCalls = [];

      function send(payload: unknown) {
        const message = JSON.stringify(payload);
        if (options.windows) {
          const event = new MessageEvent("message", { data: message });
          windowsListeners.forEach((listener) => listener(event));
        } else {
          window.__jiayouReceive?.(message);
        }
      }

      function publish() {
        const pending = state.items.filter((item) => item.pending).length;
        state.status = state.items.some((item) => item.conflict)
          ? "有物品需核对"
          : state.paired
            ? "已同步"
            : "尚未配对";
        if (pending > 0) state.status += " · " + pending + " 待同步";
        send({ type: "state", state });
      }

      window.__testRemoteUpdate = (id, change, conflict) => {
        const item = state.items.find((item) => item.id === id)!;
        const source = item.conflict ?? item;
        const remote = {
          ...source,
          ...change,
          revision: source.revision! + 1,
          editKey: "remote-" + ++sequence,
          pending: false,
        };
        if (conflict) {
          item.conflict = remote;
          item.pending = false;
        } else {
          Object.assign(item, remote);
          delete item.conflict;
        }
        publish();
      };

      function synchronize() {
        if (!state.paired) throw new Error("请先配对家庭主机");
        state.online = true;
        state.lastSync = new Date().toISOString();
        state.items.forEach((item) => {
          item.pending = false;
        });
        publish();
      }

      // Local sample pixels exercise both preview and original photo requests.
      function photo(hash: string, full: boolean) {
        const canvas = document.createElement("canvas");
        canvas.width = canvas.height = full ? 256 : 80;
        const context = canvas.getContext("2d")!;
        const colors: Record<string, string> = {
          a: "#a2503b",
          b: "#456a86",
          c: "#f8f5ee",
          d: "#8cb6b7",
          e: "#deb27d",
        };
        context.fillStyle = "#e3e7dc";
        context.fillRect(0, 0, canvas.width, canvas.height);
        context.fillStyle = colors[hash[0]] ?? "#405945";
        context.fillRect(
          canvas.width / 4,
          canvas.height / 8,
          canvas.width / 2,
          canvas.height * 0.75,
        );
        return canvas.toDataURL("image/png");
      }

      function clearUpdate() {
        transfer++;
        available = null;
        downloaded = false;
      }

      async function invoke(request: Request): Promise<Routes[Method][1]> {
        switch (request.method) {
          case "savePreferences":
            if (options.preferencesFail) throw Error("本机设置保存失败");
            if (
              !state.preferences.autoSync &&
              request.args.autoSync &&
              state.online
            )
              synchronize();
            Object.assign(state.preferences, request.args);
            publish();
            return null;
          case "modelSettings":
            return model;
          case "testModel":
            if (options.modelFail) throw Error("无法连接模型服务");
            return null;
          case "saveModel": {
            const { baseUrl, enabled, model: id, key } = request.args;
            model = {
              baseUrl,
              model: id,
              enabled,
              hasKey:
                key == null ? model.hasKey && model.baseUrl === baseUrl : !!key,
            };
            state.modelEnabled = enabled;
            publish();
            return model;
          }
          case "clearModel":
            model = blankModel;
            state.modelEnabled = false;
            publish();
            return null;
          case "interpretQuestion":
            if (!state.modelEnabled || options.modelFail)
              throw Error("无法连接模型服务");
            return "围巾";
          case "snapshot":
            return state;
          case "selectPhoto":
            choice = "selection-" + ++sequence;
            return { ticket: choice, preview: photo("e", false) };
          case "discardPhoto":
            if (choice === request.args.ticket) choice = null;
            return null;
          case "photo":
            if (
              !state.items.some(
                (item) =>
                  (item.photo_hash === request.args.hash && item.photo_hash) ||
                  (item.conflict?.photo_hash === request.args.hash &&
                    item.conflict.photo_hash),
              )
            ) {
              throw new Error("这张图片尚未同步。");
            }
            return photo(request.args.hash, request.args.full);
          case "add": {
            const { ticket, ...draft } = request.args;
            if (ticket !== null && ticket !== choice)
              throw new Error("照片选择已过期，请重新选择。");
            if (!draft.name.trim()) throw new Error("请填写名称");
            const id = "item-" + ++sequence;
            state.items.unshift({
              ...draft,
              id,
              editKey: id + "-1",
              revision: 1,
              photo_hash: ticket ? "e".repeat(64) : "",
              pending: !state.online || !state.preferences.autoSync,
              created_at: new Date().toISOString(),
            });
            choice = null;
            publish();
            return id;
          }
          case "edit": {
            const { id, expectedKey, ticket, removePhoto, ...draft } =
              request.args;
            const item = state.items.find((item) => item.id === id);
            if (!item || item.conflict || item.editKey !== expectedKey)
              throw new Error("物品已更新，请重新核对。");
            if (ticket !== null && (ticket !== choice || removePhoto))
              throw new Error("照片选择已过期，请重新选择。");
            if (options.failFirstEdit) {
              options.failFirstEdit = false;
              throw new Error("本机暂时无法保存，请重试。");
            }
            Object.assign(item, draft, {
              revision: item.revision! + 1,
              editKey: "local-" + ++sequence,
              photo_hash: ticket
                ? "e".repeat(64)
                : removePhoto
                  ? ""
                  : item.photo_hash,
              pending: !state.online || !state.preferences.autoSync,
            });
            choice = null;
            publish();
            return null;
          }
          case "resolveConflict": {
            const { id, remoteKey, keepLocal } = request.args;
            const item = state.items.find((item) => item.id === id);
            if (!item?.conflict || item.conflict.editKey !== remoteKey)
              throw new Error("主机版已更新，请重新核对。");
            if (keepLocal) {
              item.revision = item.conflict.revision! + 1;
              item.editKey = "local-" + ++sequence;
              item.pending = true;
            } else {
              Object.assign(item, item.conflict);
            }
            delete item.conflict;
            publish();
            return null;
          }
          case "saveOutfit": {
            const { id, name, itemIds } = request.args;
            if (
              !name.trim() ||
              itemIds.length < 2 ||
              new Set(itemIds).size !== itemIds.length ||
              !itemIds.every((key) =>
                state.items.some(
                  (item) => item.id === key && item.category === "衣橱",
                ),
              )
            ) {
              throw new Error("请选择至少两件不同的衣橱单品并填写名称。");
            }
            if (id && !state.outfits.some((item) => item.id === id))
              throw new Error("找不到要修改的搭配");
            state.outfits = state.outfits.filter((item) => item.id !== id);
            state.outfits.unshift({
              id: id ?? "outfit-" + ++sequence,
              name: name.trim(),
              itemIds,
            });
            publish();
            return null;
          }
          case "deleteOutfit":
            state.outfits = state.outfits.filter(
              (item) => item.id !== request.args.id,
            );
            publish();
            return null;
          case "pair":
            if (!/^jia1\..+/.test(request.args.code.trim()))
              throw new Error("请输入主机生成的完整配对码");
            state.paired = true;
            state.address = "https://inventory.test:8443";
            synchronize();
            return null;
          case "sync":
            synchronize();
            return null;
          case "audit":
            if (!state.paired || state.items.some((item) => item.pending))
              throw new Error("请先同步");
            return {
              records: state.items.length,
              seq: state.items.length,
              photos: new Set(
                state.items.map((item) => item.photo_hash).filter(Boolean),
              ).size,
            };
          case "updateAccess":
            return authorized;
          case "saveAccess":
            if (
              request.args.token &&
              !/^[A-Za-z0-9._-]+$/.test(request.args.token.trim())
            ) {
              throw new Error("GitHub 访问令牌格式不正确，请检查后重试");
            }
            authorized = request.args.token.trim().length > 0;
            clearUpdate();
            return null;
          case "checkUpdate":
            clearUpdate();
            if (!authorized) throw new Error("请先配置 GitHub 只读授权。");
            if (options.offer === "failed")
              throw new Error("更新签名验证失败，已停止更新。");
            if (options.offer === "current") return null;
            available = {
              version: "0.4.1",
              build: 5,
              notes: "改善物品查找与照片预览",
              size: state.platform === "ios" ? 0 : 12 * 1024 * 1024,
              store:
                options.offer === "testflight"
                  ? "TestFlight"
                  : options.offer === "appstore"
                    ? "App Store"
                    : null,
            };
            return available;
          case "download": {
            if (!available || available.store || downloaded)
              throw new Error("请先检查可下载的更新。");
            const size = available.size;
            const task = ++transfer;
            for (let step = 1; step <= 4; step++) {
              await new Promise((resolve) => setTimeout(resolve, 80));
              if (transfer !== task) throw new Error("更新已取消");
              send({ type: "progress", received: (size * step) / 4 });
            }
            downloaded = true;
            return null;
          }
          case "cancelUpdate":
            clearUpdate();
            return null;
          case "install":
            if (!available || (!available.store && !downloaded))
              throw new Error("请先完成更新检查和下载。");
            clearUpdate();
            return null;
        }
      }

      const port = {
        postMessage(message: string) {
          const event: Request | { type: "ready" } = JSON.parse(message);
          if (event.type === "ready") {
            queueMicrotask(publish);
            return;
          }
          window.__testJiayouCalls.push(event.method);
          void invoke(event).then(
            (data) => send({ type: "reply", id: event.id, data }),
            (error: Error) =>
              send({ type: "reply", id: event.id, error: error.message }),
          );
        },
      };
      if (options.windows) {
        window.chrome ??= {};
        window.chrome.webview = {
          ...port,
          addEventListener(_name, listener) {
            windowsListeners.add(listener);
          },
        };
      } else {
        window.webkit = { messageHandlers: { jiayou: port } };
      }
    },
    { state: initialState(options), options },
  );
  await page.goto(pathToFileURL(resolve("../client/assets/jiayou.html")).href);
}

export async function calls(page: Page): Promise<Method[]> {
  return page.evaluate(() => window.__testJiayouCalls.slice());
}
