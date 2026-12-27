import { useState, type ReactNode } from "react";
import { Check } from "lucide-react";
import { problem } from "./bridge";
import { bridge, Dialog, ErrorNotice, Photo } from "./common";
import type { Draft, Item } from "./inventory";

const fieldNames = {
  name: "物品名称",
  location: "存放位置",
  category: "分类 / 子类",
  purchased_on: "购买日期",
  tags: "标签",
  photo_hash: "照片",
};

type Content = Draft & { photo_hash: string };

// Category and subcategory must follow the same version when merging edits.
export function fieldChanges(first: Content, second: Content) {
  return {
    name: first.name !== second.name,
    location: first.location !== second.location,
    category:
      first.category !== second.category ||
      first.subcategory !== second.subcategory,
    purchased_on: first.purchased_on !== second.purchased_on,
    tags: JSON.stringify(first.tags) !== JSON.stringify(second.tags),
    photo_hash: first.photo_hash !== second.photo_hash,
  };
}

function picture(item: Item, label: string) {
  return item.photo_hash ? (
    <Photo item={item} alt={label + "照片"} />
  ) : (
    "无照片"
  );
}

function Differences({
  first,
  second,
  labels,
}: {
  first: Item;
  second: Item;
  labels: [string, string];
}) {
  const rows: [string, ReactNode, ReactNode][] = [];
  const diff = fieldChanges(first, second);
  if (diff.name) rows.push([fieldNames.name, first.name, second.name]);
  if (diff.location)
    rows.push([
      fieldNames.location,
      first.location || "未设位置",
      second.location || "未设位置",
    ]);
  if (diff.category)
    rows.push([
      fieldNames.category,
      first.category + " / " + first.subcategory,
      second.category + " / " + second.subcategory,
    ]);
  if (diff.purchased_on)
    rows.push([
      fieldNames.purchased_on,
      first.purchased_on || "未知",
      second.purchased_on || "未知",
    ]);
  if (diff.tags)
    rows.push([
      fieldNames.tags,
      first.tags.join("、") || "无标签",
      second.tags.join("、") || "无标签",
    ]);
  if (diff.photo_hash)
    rows.push([
      fieldNames.photo_hash,
      picture(first, labels[0]),
      picture(second, labels[1]),
    ]);
  if (!rows.length) return <p>两个版本的物品信息和照片一致。</p>;
  return (
    <div className="differences">
      <div className="versions">
        <b>{labels[0]}</b>
        <b>{labels[1]}</b>
      </div>
      {rows.map(([field, a, b]) => (
        <div key={field} className="difference">
          <div className="subtle">{field}</div>
          <div className="versions">
            <div>{a}</div>
            <div>{b}</div>
          </div>
        </div>
      ))}
    </div>
  );
}

export function DraftReview({
  original,
  latest,
  draft,
  close,
  resume,
}: {
  original: Item;
  latest: Item;
  draft: Content;
  close: () => void;
  resume: () => void;
}) {
  const [reviewed] = useState(latest);
  const changed = reviewed.editKey !== latest.editKey;
  const yours = fieldChanges(original, draft);
  const theirs = fieldChanges(original, reviewed);
  const different = fieldChanges(draft, reviewed);
  const shared = (Object.keys(yours) as (keyof typeof yours)[])
    .filter((key) => yours[key] && theirs[key] && different[key])
    .map((key) => fieldNames[key]);
  return (
    <Dialog
      title="核对新版本"
      close={close}
      footer={
        <>
          <ErrorNotice
            text={changed ? "物品又有更新，请返回草稿后重新核对。" : ""}
          />
          <div className="between">
            <button className="plain" onClick={close}>
              返回草稿
            </button>
            <button className="primary" disabled={changed} onClick={resume}>
              保留草稿继续编辑
            </button>
          </div>
        </>
      }
    >
      <div className="stack">
        <p>编辑期间，「{original.name}」有了新版本。</p>
        {shared.length > 0 && (
          <ErrorNotice
            text={
              "双方都修改了" +
              shared.join("、") +
              "。继续编辑会保留草稿中的内容，请在保存前确认。"
            }
          />
        )}
        <Differences
          first={original}
          second={reviewed}
          labels={["打开时", "新版本"]}
        />
        <p className="subtle">
          你修改的字段会保留，其余字段采用新版本。继续编辑不会自动保存。
        </p>
      </div>
    </Dialog>
  );
}

export function ConflictReview({
  local,
  remote,
  inOutfit,
  close,
}: {
  local: Item;
  remote: Item;
  inOutfit: boolean;
  close: () => void;
}) {
  const [choice, setChoice] = useState<{
    key: string;
    keepLocal: boolean;
  } | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const changed = !!choice && choice.key !== remote.editKey;
  const choose = (keepLocal: boolean) => {
    if (!remote.editKey) return;
    setError("");
    setChoice({ key: remote.editKey, keepLocal });
  };
  const resolve = async () => {
    if (busy || !choice || changed) return;
    setBusy(true);
    try {
      await bridge.invoke("resolveConflict", {
        id: local.id,
        remoteKey: choice.key,
        keepLocal: choice.keepLocal,
      });
      close();
    } catch (e) {
      setError(problem(e));
      setBusy(false);
    }
  };
  return (
    <Dialog
      title="核对修改"
      close={close}
      locked={busy}
      footer={
        <>
          <ErrorNotice
            text={changed ? "主机版又有更新，请重新核对并选择。" : error}
          />
          <div className="between">
            <button className="plain" disabled={busy} onClick={close}>
              取消
            </button>
            <button
              className="primary"
              disabled={busy || !choice || changed}
              onClick={() => void resolve()}
            >
              <Check size={16} />
              {busy ? "正在保存…" : "确认选择"}
            </button>
          </div>
        </>
      }
    >
      <div className="stack">
        <p>
          「{local.name}」有两个版本。请核对以下差异，选择要保留的完整版本。
        </p>
        <Differences
          first={local}
          second={remote}
          labels={["本机版", "主机版"]}
        />
        <div className="fields version-choice">
          {[true, false].map((keepLocal) => {
            const selected = !changed && choice?.keepLocal === keepLocal;
            const title = keepLocal ? "保留本机版" : "使用主机版";
            return (
              <button
                key={title}
                aria-pressed={selected}
                className={selected ? "secondary" : "outline"}
                disabled={busy}
                onClick={() => choose(keepLocal)}
              >
                {selected && <Check size={15} />}
                {title}
              </button>
            );
          })}
        </div>
        <p className="subtle" role="status">
          {changed || !choice
            ? "确认前，两个版本都会保留。"
            : choice.keepLocal
              ? "下次同步时，本机版将替换主机版。"
              : "主机版将替换本机版，本机尚未同步的修改会被放弃。"}
          {inOutfit &&
            remote.category !== "衣橱" &&
            "使用主机版后，这件物品将移出衣橱，可在编辑搭配时替换。"}
        </p>
      </div>
    </Dialog>
  );
}
