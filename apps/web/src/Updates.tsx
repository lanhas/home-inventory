import { useEffect, useRef, useState } from "react";
import {
  ArrowDownToLine,
  CircleCheckBig,
  RefreshCw,
  RotateCw,
} from "lucide-react";
import { problem, type AvailableUpdate } from "./bridge";
import { bridge, Dialog, ErrorNotice, useHome } from "./common";

type Stage =
  | "checking"
  | "access"
  | "current"
  | "available"
  | "downloading"
  | "ready"
  | "installing"
  | "failed"
  | "cancelling";
const mb = (bytes: number) => (bytes / 1048576).toFixed(1) + " MB";

export function Updates({ close }: { close: () => void }) {
  const home = useHome();
  const [stage, setStage] = useState<Stage>("checking");
  const [saved, setSaved] = useState(false);
  const [token, setToken] = useState("");
  const [release, setRelease] = useState<AvailableUpdate | null>(null);
  const [error, setError] = useState("");
  const [received, setReceived] = useState(0);
  const closing = useRef(false);
  const busy =
    stage === "checking" ||
    stage === "downloading" ||
    stage === "installing" ||
    stage === "cancelling";
  const heading: Record<Stage, string> = {
    checking: "正在检查更新…",
    access: "检查更新",
    current: "已是最新版本",
    available: "发现新版本 " + (release?.version || ""),
    downloading: "正在下载更新",
    ready: "更新已就绪",
    installing: release?.store ? "正在打开更新页面…" : "正在安装，即将重启…",
    failed: "更新未完成",
    cancelling: "正在取消…",
  };
  const check = async (access?: string) => {
    setError("");
    setRelease(null);
    setStage("checking");
    try {
      if (access !== undefined) {
        setToken("");
        await bridge.invoke("saveAccess", { token: access });
      }
      if (closing.current) return;
      const configured = await bridge.invoke("updateAccess", null);
      if (closing.current) return;
      setSaved(configured);
      if (!configured) {
        setStage("access");
        return;
      }
      const offer = await bridge.invoke("checkUpdate", null);
      setRelease(offer);
      setStage(offer ? "available" : "current");
    } catch (e) {
      if (!closing.current) {
        setError(problem(e));
        setStage("failed");
      }
    }
  };
  useEffect(() => {
    const stop = bridge.watch((event) => {
      if (event.type === "progress") setReceived(event.received);
    });
    void check();
    return stop;
  }, []);
  const cancel = async () => {
    if (closing.current || stage === "installing") return;
    closing.current = true;
    setStage("cancelling");
    try {
      await bridge.invoke("cancelUpdate", null);
      close();
    } catch (e) {
      closing.current = false;
      setError(problem(e));
      setStage("failed");
    }
  };
  const download = async () => {
    if (stage !== "available") return;
    setReceived(0);
    setError("");
    setStage("downloading");
    try {
      await bridge.invoke("download", null);
      if (!closing.current) setStage("ready");
    } catch (e) {
      if (!closing.current) {
        setError(problem(e));
        setStage("failed");
      }
    }
  };
  const install = async () => {
    if (!release || (!release.store && stage !== "ready")) return;
    if (home.busy) {
      setError("正在同步，请稍后再安装。");
      return;
    }
    setError("");
    setStage("installing");
    try {
      await bridge.invoke("install", null);
      close();
    } catch (e) {
      setStage(release.store ? "available" : "ready");
      setError(problem(e));
    }
  };
  return (
    <Dialog title={heading[stage]} close={() => void cancel()} locked={busy}>
      <div className="stack">
        <div className="hint-panel row">
          {stage === "ready" || stage === "current" ? (
            <CircleCheckBig size={26} />
          ) : (
            <ArrowDownToLine size={26} />
          )}
          <div>
            <b>家有</b>
            <div className="subtle">
              当前版本 {home.version} · 构建 {home.build}
            </div>
            {release && stage !== "access" && (
              <div className="subtle">
                新版本 {release.version}
                {release.size > 0 ? " · " + mb(release.size) : ""}
              </div>
            )}
          </div>
        </div>
        {stage === "access" && (
          <form
            className="stack"
            onSubmit={(e) => {
              e.preventDefault();
              void check(token.trim());
            }}
          >
            <strong>连接私有发布库</strong>
            <span className="subtle">
              首次使用请在 GitHub 创建仅限 lanhas/home-inventory
              的细粒度令牌，将 Contents 设为只读。授权只保存在本机系统凭据库中。
            </span>
            <label>
              GitHub 只读令牌
              <input
                value={token}
                autoComplete="off"
                spellCheck={false}
                type="password"
                onChange={(e) => setToken(e.currentTarget.value)}
              />
            </label>
            <button className="primary" disabled={!token.trim()}>
              保存并检查更新
            </button>
            {saved && (
              <button
                type="button"
                className="link"
                onClick={() => void check("")}
              >
                移除本机更新授权
              </button>
            )}
          </form>
        )}
        {busy && (
          <>
            {stage === "downloading" && release ? (
              <>
                <progress
                  value={received}
                  max={release.size}
                  aria-label="下载进度"
                />
                <span className="subtle">
                  {mb(received)} / {mb(release.size)} ·{" "}
                  {Math.floor((received / release.size) * 100)}%
                </span>
                <button className="plain" onClick={() => void cancel()}>
                  取消下载
                </button>
              </>
            ) : (
              <progress aria-label="更新进度" />
            )}
            {stage === "checking" && (
              <button className="plain" onClick={() => void cancel()}>
                取消
              </button>
            )}
          </>
        )}
        <ErrorNotice text={error} />
        {(stage === "current" || stage === "failed") && (
          <button className="secondary" onClick={() => void check()}>
            <RefreshCw size={16} />
            重新检查
          </button>
        )}
        {release && (stage === "available" || stage === "ready") && (
          <>
            {release.notes && (
              <div className="release-notes">
                <strong>本次更新</strong>
                <p>{release.notes}</p>
              </div>
            )}
            {stage === "ready" && (
              <span className="subtle">
                安装包校验通过。重启后会保留本机物品和待同步记录。
              </span>
            )}
            <div className="between">
              <button className="plain" onClick={() => void cancel()}>
                稍后再说
              </button>
              {release.store ? (
                <button className="primary" onClick={() => void install()}>
                  前往 {release.store} 更新
                </button>
              ) : stage === "ready" ? (
                <button className="primary" onClick={() => void install()}>
                  <RotateCw size={17} />
                  安装并重启
                </button>
              ) : (
                <button className="primary" onClick={() => void download()}>
                  <ArrowDownToLine size={17} />
                  下载更新
                </button>
              )}
            </div>
          </>
        )}
        {!busy && stage !== "access" && (
          <button
            className="link"
            onClick={() => {
              setError("");
              setToken("");
              setStage("access");
            }}
          >
            管理更新授权
          </button>
        )}
      </div>
    </Dialog>
  );
}
