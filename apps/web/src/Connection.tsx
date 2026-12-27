import { useState } from "react";
import {
  CheckCircle2,
  ChevronRight,
  ClipboardCheck,
  Link2,
  RefreshCw,
  Server,
  WifiOff,
} from "lucide-react";
import {
  Dialog,
  ErrorNotice,
  bridge,
  Photo,
  shortTime,
  useHome,
} from "./common";
import { problem, type Audit } from "./bridge";
import type { Item } from "./inventory";

function summary(audit: Audit) {
  if (!audit.records) return "本机和主机均为空库，尚无物品或图片可验证。";
  const photos = audit.photos
    ? audit.photos + " 张独立图片一致"
    : "暂无图片可验证";
  return (
    audit.records +
    " 条物品一致，" +
    photos +
    "（变更序号 " +
    audit.seq +
    "）。"
  );
}
export function Connection({
  close,
  open,
}: {
  close: () => void;
  open: (item: Item) => void;
}) {
  const home = useHome();
  const [code, setCode] = useState("");
  const [change, setChange] = useState(false);
  const [working, setWorking] = useState<"pair" | "sync" | "audit" | null>(
    null,
  );
  const [report, setReport] = useState<Audit | null>(null);
  const [error, setError] = useState("");
  const pending = home.items.filter((item) => item.pending && !item.conflict);
  const conflicts = home.items.filter((item) => item.conflict);
  const record = (item: Item) => (
    <button key={item.id} onClick={() => open(item)} disabled={!!working}>
      <Photo item={item} />
      <span>
        <b>{item.name}</b>
        <small>{item.location || item.category}</small>
      </span>
      <ChevronRight size={16} />
    </button>
  );
  const busy = !!working || home.busy;
  const entering = !home.paired || change;
  const connect = async (method: "pair" | "sync" | "audit") => {
    if (busy) return;
    setReport(null);
    setError("");
    setWorking(method);
    try {
      switch (method) {
        case "pair": {
          const value = code.replace(/\s/g, "");
          if (!value) throw new Error("请先粘贴配对码");
          if (!value.startsWith("jia1.") || value.length > 8192)
            throw new Error("请使用家庭主机生成的完整配对码。");
          await bridge.invoke("pair", { code: value });
          setCode("");
          setChange(false);
          break;
        }
        case "sync":
          await bridge.invoke("sync", null);
          break;
        case "audit":
          setReport(await bridge.invoke("audit", null));
          break;
      }
    } catch (e) {
      setError(problem(e));
    } finally {
      setWorking(null);
    }
  };
  return (
    <Dialog title="家庭主机" close={close} locked={!!working}>
      <div className="stack">
        <div className="hint-panel row">
          {home.paired && !home.online ? (
            <WifiOff size={24} />
          ) : (
            <Server size={24} />
          )}
          <div>
            <b>{home.address || "仅保存在这台设备上"}</b>
            <div className={"sync-label " + (home.online ? "online" : "")}>
              {home.status}
            </div>
            {home.lastSync && (
              <span className="subtle">
                最近同步 {shortTime(home.lastSync)} · 本机 {home.items.length}{" "}
                条物品
              </span>
            )}
          </div>
        </div>
        {home.paired && (
          <button
            type="button"
            className="link"
            disabled={busy}
            onClick={() => {
              setChange(!change);
              setCode("");
              setError("");
              setReport(null);
            }}
          >
            {change ? "取消更新地址" : "更新同一主机的地址"}
          </button>
        )}
        {entering ? (
          <form
            className="stack"
            onSubmit={(e) => {
              e.preventDefault();
              void connect("pair");
            }}
          >
            <span className="subtle">
              连接同一局域网，在家庭主机上生成一次性配对码。复制以 jia1.
              开头的完整内容，粘贴到这里。
            </span>
            <label>
              配对码
              <input
                type="password"
                placeholder="jia1.…"
                autoComplete="off"
                spellCheck={false}
                value={code}
                disabled={busy}
                onChange={(e) => setCode(e.currentTarget.value)}
              />
            </label>
            <span className="subtle">
              {change
                ? "仅用于原主机地址变动。当前物品会保留。"
                : "配对后，本机物品和照片会共享给同一家庭的其他已配对设备。"}
            </span>
            <button disabled={busy} className="primary">
              <Link2 size={17} />
              {working === "pair"
                ? "正在连接…"
                : change
                  ? "更新地址并同步"
                  : "配对并同步"}
            </button>
          </form>
        ) : (
          <>
            <div className="fields">
              <button
                className="primary"
                disabled={busy}
                onClick={() => void connect("sync")}
              >
                <RefreshCw size={16} />
                {working === "sync" ? "同步中…" : "立即同步"}
              </button>
              <button
                className="secondary"
                disabled={busy}
                onClick={() => void connect("audit")}
              >
                <ClipboardCheck size={17} />
                {working === "audit" ? "正在核对…" : "核对数据"}
              </button>
            </div>
            {report ? (
              <div role="status" className="hint-panel row">
                <CheckCircle2 size={18} />
                {summary(report)}
              </div>
            ) : (
              <span className="subtle">
                只读核对本机和主机的物品与完整图片。搭配仅保存在本机。
              </span>
            )}
          </>
        )}
        <ErrorNotice text={error} />
        {conflicts.length > 0 && (
          <section className="pending-list">
            <h3>需核对 · {conflicts.length} 条</h3>
            <p className="subtle">
              本机和主机都做了修改，点开物品可选择保留的版本。
            </p>
            {conflicts.map(record)}
          </section>
        )}
        <section className="pending-list">
          <h3>本机待同步 · {pending.length} 条</h3>
          {!pending.length && <p className="subtle">目前没有待上传的物品。</p>}
          {pending.map(record)}
        </section>
      </div>
    </Dialog>
  );
}
