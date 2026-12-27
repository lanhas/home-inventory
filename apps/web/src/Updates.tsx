import { useEffect, useRef, useState } from "react";
import {
  ArrowDownToLine,
  CircleCheckBig,
  Laptop,
  RefreshCw,
  RotateCw,
} from "lucide-react";
import { problem, type AvailableUpdate } from "./bridge";
import { bridge, Dialog, ErrorNotice, useHome } from "./common";

type Stage =
  | "personal"
  | "checking"
  | "current"
  | "available"
  | "downloading"
  | "ready"
  | "installing"
  | "failed"
  | "cancelling";
const mb = (bytes: number) => (bytes / 1048576).toFixed(1) + " MB";

function PersonalInstructions() {
  return (
    <div className="personal-update">
      <strong>通过 Mac 更新或续签</strong>
      <ol>
        <li>先同步物品和照片，确认都已上传。</li>
        <li>解锁 iPhone，用数据线连接 Mac。</li>
        <li>
          双击「安装或更新家有.command」，检查正式版本并按提示覆盖安装。同一版本也可续签。
        </li>
      </ol>
      <p className="warning">
        <strong>请勿卸载</strong>，以免丢失未同步记录。免费个人签名 7
        天到期，若已打不开，可直接连接 Mac 续签。
      </p>
    </div>
  );
}

function LegacyAccess({ back }: { back: () => void }) {
  const [exists, setExists] = useState<boolean | null>(null);
  const [removing, setRemoving] = useState(false);
  const [error, setError] = useState("");
  useEffect(() => {
    bridge
      .invoke("updateAccess", null)
      .then(setExists, (e) => setError(problem(e)));
  }, []);
  const remove = async () => {
    setRemoving(true);
    setError("");
    try {
      await bridge.invoke("saveAccess", { token: "" });
      setExists(false);
    } catch (e) {
      setError(problem(e));
    } finally {
      setRemoving(false);
    }
  };
  return (
    <Dialog
      title="旧版更新授权"
      close={back}
      locked={removing || (exists === null && !error)}
    >
      <div className="stack">
        <p>
          家有已改用 GitHub
          公开版本。检查和下载更新均为匿名访问，不会使用旧授权。
        </p>
        {exists === true && (
          <p className="subtle">
            仅移除本机保存的更新授权，不影响家庭主机配对和问答模型，也不会撤销
            GitHub 上的令牌。
          </p>
        )}
        {exists === false && (
          <p className="hint-panel" role="status">
            本机没有保存旧版更新授权。
          </p>
        )}
        {exists === null && !error && (
          <p className="subtle">正在检查本机授权…</p>
        )}
        <ErrorNotice text={error} />
        <div className="end">
          <button
            className="plain"
            disabled={removing || (exists === null && !error)}
            onClick={back}
          >
            返回
          </button>
          {exists && (
            <button
              className="destructive"
              disabled={removing}
              onClick={() => void remove()}
            >
              {removing ? "正在移除…" : "移除旧授权"}
            </button>
          )}
        </div>
      </div>
    </Dialog>
  );
}

export function Updates({ close }: { close: () => void }) {
  const home = useHome();
  const personal = home.platform === "ios" && home.personalInstall;
  const [stage, setStage] = useState<Stage>(personal ? "personal" : "checking");
  const [legacy, setLegacy] = useState(false);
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
    personal: "更新与续签",
    checking: "正在检查更新…",
    current: "已是最新版本",
    available: "发现新版本 " + (release?.version || ""),
    downloading: "正在下载更新",
    ready: "更新已就绪",
    installing: release?.store ? "正在打开更新页面…" : "正在安装，即将重启…",
    failed: "更新未完成",
    cancelling: "正在取消…",
  };
  const check = async () => {
    setError("");
    setRelease(null);
    setStage("checking");
    try {
      const offer = await bridge.invoke("checkUpdate", null);
      if (closing.current) return;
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
    // Opening the personal install guide must not trigger a network check.
    if (personal) return;
    const stop = bridge.watch((event) => {
      if (event.type === "progress") setReceived(event.received);
    });
    void check();
    return stop;
  }, [personal]);
  const cancel = async () => {
    if (closing.current || stage === "installing") return;
    if (stage === "personal") return close();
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
    if (personal || stage !== "available") return;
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
    if (personal || !release || (!release.store && stage !== "ready")) return;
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
  if (legacy) return <LegacyAccess back={() => setLegacy(false)} />;
  return (
    <Dialog title={heading[stage]} close={() => void cancel()} locked={busy}>
      <div className="stack">
        <div className="hint-panel row">
          {personal ? (
            <Laptop size={26} />
          ) : stage === "ready" || stage === "current" ? (
            <CircleCheckBig size={26} />
          ) : (
            <ArrowDownToLine size={26} />
          )}
          <div>
            <b>{personal ? "家有 · 个人安装" : "家有"}</b>
            <div className="subtle">
              当前版本 {home.version} · 构建 {home.build}
            </div>
            {release && (
              <div className="subtle">
                新版本 {release.version}
                {release.size > 0 ? " · " + mb(release.size) : ""}
              </div>
            )}
          </div>
        </div>
        {personal && !busy && <PersonalInstructions />}
        {stage === "personal" && (
          <button className="secondary" onClick={() => void check()}>
            <RefreshCw size={16} />
            在本机检查版本
          </button>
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
            {!personal && (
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
            )}
          </>
        )}
        {!busy && stage !== "personal" && (
          <div className="between wrap">
            <span className="subtle">匿名访问 GitHub 公开版本</span>
            <button className="link" onClick={() => setLegacy(true)}>
              旧版更新授权
            </button>
          </div>
        )}
      </div>
    </Dialog>
  );
}
