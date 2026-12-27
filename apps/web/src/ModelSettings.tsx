import { useEffect, useState } from "react";
import { Check, CircleCheck, Plug, Sparkles } from "lucide-react";
import { problem, type ModelDraft, type ModelSettingsData } from "./bridge";
import { bridge, Dialog, ErrorNotice, useHome } from "./common";
import "./model.css";

// A change of endpoint can leave modelEnabled true. Notify an open Ask page
// without passing any credentials or waiting for an unrelated inventory sync.
export const modelUpdates = new EventTarget();

function baseAddress(value: string) {
  return value
    .trim()
    .replace(/\/+$/, "")
    .replace(/\/chat\/completions$/, "");
}

function localHost(host: string) {
  if (host === "localhost" || host === "[::1]") return true;
  const parts = host.split(".");
  if (
    parts.length !== 4 ||
    parts.some((part) => !/^(0|[1-9]\d{0,2})$/.test(part) || Number(part) > 255)
  )
    return false;
  const [a, b] = parts.map(Number);
  return (
    a === 10 ||
    a === 127 ||
    (a === 192 && b === 168) ||
    (a === 172 && b >= 16 && b <= 31)
  );
}

function modelDraft(
  address: string,
  model: string,
  enabled: boolean,
  key: string,
  retainKey: boolean,
): ModelDraft {
  const baseUrl = baseAddress(address);
  if (!baseUrl) throw new Error("请填写模型服务的基础地址。");
  if (
    baseUrl.length > 1024 ||
    !/^https?:\/\//i.test(baseUrl) ||
    /[\s\\]/u.test(baseUrl)
  )
    throw new Error("请填写完整的 HTTP 或 HTTPS 基础地址。");
  let url: URL;
  try {
    url = new URL(baseUrl);
  } catch {
    throw new Error("基础地址格式不正确，请检查主机名和端口。");
  }
  if (url.username || url.password || /[?#]/.test(baseUrl))
    throw new Error("基础地址不能带账号、密码、查询参数或片段。");
  if (url.protocol === "http:") {
    const host = baseUrl
      .match(/^http:\/\/(\[::1\]|[^/:]+)/i)?.[1]
      .toLowerCase();
    if (!host || !localHost(host))
      throw new Error("公网地址请使用 HTTPS。HTTP 仅支持本机或局域网 IP。");
    if (key || retainKey) throw new Error("使用 API Key 时请改用 HTTPS。");
  }
  if (!model) throw new Error("请填写模型名称。");
  if (Array.from(model).length > 160 || /[\u0000-\u001f\u007f]/.test(model))
    throw new Error("模型名称不能超过 160 个字，也不能包含控制字符。");
  if (!/^[!-~]{0,1024}$/.test(key))
    throw new Error(
      "请检查 API Key，最多 1024 个英文字符、数字或符号，不能包含空格。",
    );

  // Omitting key reuses a stored key only for exactly the same address.
  // The empty string explicitly clears it, including on address changes.
  return { baseUrl, model, enabled, ...(retainKey && !key ? {} : { key }) };
}

export function ModelSettings({ close }: { close: () => void }) {
  const demo = useHome().version === "演示版";
  const [saved, setSaved] = useState<ModelSettingsData | null>(null);
  const [address, setAddress] = useState("");
  const [model, setModel] = useState("");
  const [enabled, setEnabled] = useState(false);
  const [key, setKey] = useState("");
  const [removeKey, setRemoveKey] = useState(false);
  const [error, setError] = useState("");
  const [tested, setTested] = useState(false);
  const [confirm, setConfirm] = useState(false);
  const [working, setWorking] = useState<"test" | "save" | "clear" | null>(
    null,
  );
  const sameAddress =
    !!saved?.baseUrl && baseAddress(saved.baseUrl) === baseAddress(address);
  const retainKey = sameAddress && !!saved?.hasKey && !removeKey;
  const resetFeedback = () => {
    setError("");
    setTested(false);
  };
  const load = async () => {
    resetFeedback();
    try {
      const data = await bridge.invoke("modelSettings", null);
      setAddress(data.baseUrl);
      setModel(data.model);
      setEnabled(data.enabled);
      setSaved(data);
    } catch (e) {
      setError(problem(e));
    }
  };
  useEffect(() => {
    void load();
  }, []);

  const run = async (action: "test" | "save" | "clear") => {
    if (working || demo || (!saved && action !== "clear")) return;
    resetFeedback();
    try {
      setWorking(action);
      if (action === "clear") {
        await bridge.invoke("clearModel", null);
      } else {
        const draft = modelDraft(
          address,
          model.trim(),
          enabled,
          key.trim(),
          retainKey,
        );
        if (action === "test") {
          await bridge.invoke("testModel", draft);
          setTested(true);
          return;
        }
        await bridge.invoke("saveModel", draft);
      }
      setKey("");
      modelUpdates.dispatchEvent(new Event("change"));
      close();
    } catch (e) {
      setError(problem(e));
    } finally {
      setWorking(null);
    }
  };

  if (confirm) {
    const cancel = () => {
      setConfirm(false);
      resetFeedback();
      if (!saved) void load();
    };
    return (
      <Dialog
        key="confirm"
        title="清除模型配置？"
        close={cancel}
        locked={!!working}
      >
        <div className="stack">
          <p>
            将从本机移除模型地址、名称和 API Key，并关闭「AI
            理解」。家里的物品和照片都会保留。
          </p>
          <ErrorNotice text={error} />
          <div className="end">
            <button
              className="plain"
              disabled={!!working}
              autoFocus
              onClick={cancel}
            >
              取消
            </button>
            <button
              className="destructive"
              disabled={!!working}
              onClick={() => void run("clear")}
            >
              {working ? "正在清除…" : "确认清除"}
            </button>
          </div>
        </div>
      </Dialog>
    );
  }

  if (!saved)
    return (
      <Dialog title="问答模型" close={close}>
        {error ? (
          <div className="stack">
            <ErrorNotice text={error} />
            <div className="between">
              {!demo && (
                <button
                  className="link model-clear"
                  onClick={() => {
                    resetFeedback();
                    setConfirm(true);
                  }}
                >
                  清除配置
                </button>
              )}
              <button className="secondary" onClick={() => void load()}>
                重新读取
              </button>
            </div>
          </div>
        ) : (
          <p className="subtle">正在读取本机设置…</p>
        )}
      </Dialog>
    );

  return (
    <Dialog
      title="问答模型"
      close={close}
      locked={working === "save"}
      footer={
        <>
          <ErrorNotice text={error} />
          {tested && (
            <p className="model-tested row" role="status">
              <CircleCheck size={16} />
              连接成功，测试不会保存设置。
            </p>
          )}
          <div className="between model-footer">
            {saved.baseUrl ? (
              <button
                className="link model-clear"
                disabled={!!working}
                onClick={() => {
                  resetFeedback();
                  setConfirm(true);
                }}
              >
                清除配置
              </button>
            ) : (
              <button
                className="plain"
                disabled={working === "save"}
                onClick={close}
              >
                取消
              </button>
            )}
            <div className="row">
              <button
                className="secondary"
                disabled={demo || !!working}
                onClick={() => void run("test")}
              >
                <Plug size={16} />
                {working === "test" ? "测试中…" : "测试连接"}
              </button>
              <button
                className="primary"
                disabled={demo || !!working}
                onClick={() => void run("save")}
              >
                <Check size={16} />
                {working === "save" ? "保存中…" : "保存"}
              </button>
            </div>
          </div>
        </>
      }
    >
      <fieldset
        className="stack model-form"
        disabled={!!working}
        onChange={resetFeedback}
      >
        {demo && (
          <p className="warning">离线演示不保存密钥，也不会连接模型服务。</p>
        )}
        <div className="hint-panel">
          <button
            type="button"
            className="model-switch"
            role="switch"
            aria-label="启用 AI 理解"
            aria-checked={enabled}
            onClick={() => {
              setEnabled(!enabled);
              resetFeedback();
            }}
          >
            <Sparkles size={18} />
            启用 AI 理解
            <span className="pref-toggle" aria-hidden />
          </button>
          <p className="subtle">
            仅此设备生效。点「AI
            理解」才会把本次问题发给模型。不会发送库存、照片或历史问题。
          </p>
        </div>
        <div>
          <label>
            基础地址
            <input
              inputMode="url"
              autoCapitalize="none"
              autoComplete="off"
              spellCheck={false}
              placeholder="https://example.com/v1"
              value={address}
              onChange={(e) => {
                const next = e.currentTarget.value;
                if (baseAddress(next) !== baseAddress(address)) setKey("");
                setAddress(next);
              }}
            />
          </label>
          <p className="subtle">
            兼容 Chat Completions。无密钥的本机或局域网 IP 可用 HTTP。
          </p>
        </div>
        <label>
          模型名称
          <input
            value={model}
            onChange={(e) => setModel(e.currentTarget.value)}
            autoCapitalize="none"
            autoComplete="off"
            spellCheck={false}
            placeholder="填写服务提供的模型 ID"
          />
        </label>
        <div>
          <div className="between">
            <label htmlFor="model-key">API Key</label>
            {saved.hasKey && sameAddress && !key && (
              <button
                type="button"
                className="link"
                onClick={() => {
                  setRemoveKey(!removeKey);
                  resetFeedback();
                }}
              >
                {removeKey ? "保留已存密钥" : "移除已存密钥"}
              </button>
            )}
          </div>
          <input
            id="model-key"
            disabled={demo}
            type="password"
            autoComplete="off"
            autoCapitalize="none"
            spellCheck={false}
            value={key}
            onChange={(e) => setKey(e.currentTarget.value)}
            placeholder={retainKey ? "已保存，留空保留" : "可选，仅用于 HTTPS"}
          />
          <p className="subtle">
            {removeKey && sameAddress && !key
              ? "保存后将移除本机已存密钥。"
              : saved.hasKey && !sameAddress
                ? "地址已更改，原密钥不会沿用。需要时请重新输入。"
                : "更换地址不会沿用密钥。测试只发送固定示例，不保存配置。"}
          </p>
        </div>
      </fieldset>
    </Dialog>
  );
}
