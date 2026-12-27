import { useMemo, useRef, useState } from "react";
import {
  ArrowRight,
  ArrowUp,
  Camera,
  ChevronLeft,
  ChevronRight,
  Refrigerator,
  PackageOpen,
  MapPin,
  Plus,
  Search,
  Shirt,
} from "lucide-react";
import cat from "./art/cat.svg";
import brand from "./art/brand.svg";
import { ItemGrid } from "./common";
import { answer, type Item } from "./inventory";
import "./ask.css";

interface AskProps {
  items: Item[];
  add: () => void;
  open: (item: Item) => void;
  browse: () => void;
}

interface Turn {
  query: string;
  /** A followup always uses the list the user saw when they asked. */
  previous?: Item[];
}

const samples = [
  { icon: MapPin, question: "我的围巾放哪了？" },
  { icon: Refrigerator, question: "冰箱里有什么？" },
  { icon: Shirt, question: "有哪些衣服？" },
];

function followups(items: Item[]): string[] {
  if (!items.length) return [];
  if (items.length === 1) return ["什么时候买的？", "有什么标签？", "放在哪？"];
  const questions = ["第一件什么时候买的？", "第二件在哪？"];
  if (
    items.some((item) => item.pending) &&
    items.some((item) => !item.pending)
  ) {
    questions.push("只看待同步的");
  }
  return questions;
}

export default function Ask({ items, add, open, browse }: AskProps) {
  const [query, setQuery] = useState("");
  const [turns, setTurns] = useState<Turn[]>([]);
  const [index, setIndex] = useState(-1);
  const input = useRef<HTMLInputElement>(null);
  const turn = turns[index];
  const result = useMemo(
    () => turn && answer(items, turn.query, turn.previous),
    [items, turn],
  );

  function ask(question: string) {
    const text = question.trim();
    if (!text) {
      input.current?.focus();
      return;
    }
    // Branching from an earlier question discards only its later followups.
    const next = [
      ...turns.slice(0, index + 1),
      { query: text, previous: result?.items },
    ].slice(-20);
    setTurns(next);
    setIndex(next.length - 1);
    setQuery("");
    input.current?.blur();
  }

  function reset() {
    setTurns([]);
    setIndex(-1);
    setQuery("");
    input.current?.focus();
  }

  return (
    <section className={turn ? "ask-page ask-active" : "ask-page"}>
      {turn ? (
        <div className="ask-toolbar">
          <h1>问一问</h1>
          {turns.length > 1 && (
            <nav className="ask-history" aria-label="本次对话">
              <button
                className="icon"
                type="button"
                aria-label="上一问"
                title="上一问"
                disabled={index === 0}
                onClick={() => setIndex(index - 1)}
              >
                <ChevronLeft size={17} />
              </button>
              <span className="subtle">
                {index + 1} / {turns.length}
              </span>
              <button
                className="icon"
                type="button"
                aria-label="下一问"
                title="下一问"
                disabled={index === turns.length - 1}
                onClick={() => setIndex(index + 1)}
              >
                <ChevronRight size={17} />
              </button>
            </nav>
          )}
          <button type="button" className="ask-link" onClick={reset}>
            <Plus size={16} />
            重新查找
          </button>
        </div>
      ) : (
        <div className="ask-welcome">
          <img src={cat} alt="" width={186} height={86} />
          <h1>想找家里的什么？</h1>
        </div>
      )}

      <form
        className="ask-form"
        onSubmit={(event) => {
          event.preventDefault();
          ask(query);
        }}
      >
        <input
          type="text"
          aria-label="问一问"
          ref={input}
          value={query}
          placeholder={
            turn
              ? "继续问，或查找其他物品…"
              : "问问家有，或输入物品、位置、标签…"
          }
          maxLength={512}
          autoComplete="off"
          enterKeyHint="search"
          onKeyDown={(event) => {
            if (event.key === "Enter" && event.nativeEvent.isComposing)
              event.preventDefault();
          }}
          onChange={(event) => setQuery(event.target.value)}
        />
        <div className="ask-actions">
          <button
            type="button"
            onClick={add}
            aria-label="从照片新增物品"
            title="从照片新增物品"
            className="icon"
          >
            <Camera size={20} />
          </button>
          <span className="ask-local">
            <Search size={14} />
            本地查找
          </span>
          <button
            type="submit"
            className="ask-send"
            aria-label="查找"
            title="查找"
          >
            <ArrowUp size={22} />
          </button>
        </div>
      </form>

      {turn && result ? (
        <section className="ask-results">
          <div className="ask-bubble">{turn.query}</div>
          <div className="ask-reply" role="status" aria-live="polite">
            <img src={brand} width="27" height="27" alt="家有" />
            <div>
              <p>{result.text}</p>
              <span className="subtle">
                本机记录
                {result.items.some((item) => item.pending)
                  ? " · 含待同步物品"
                  : ""}
              </span>
            </div>
          </div>
          {result.items.length > 0 && (
            <>
              <div className="ask-chips ask-next">
                {followups(result.items).map((question) => (
                  <button
                    type="button"
                    onClick={() => ask(question)}
                    key={question}
                  >
                    {question}
                  </button>
                ))}
              </div>
              <ItemGrid items={result.items} open={open} />
            </>
          )}
          {!items.length && (
            <div className="ask-new">
              <button className="secondary" onClick={add}>
                <Plus size={16} />
                新增物品
              </button>
            </div>
          )}
        </section>
      ) : (
        <>
          <div className="ask-chips ask-samples">
            {samples.map(({ icon: Icon, question }) => (
              <button
                key={question}
                type="button"
                onClick={() => ask(question)}
              >
                <Icon size={15} />
                {question}
              </button>
            ))}
          </div>
          <section className="ask-recent">
            <div className="between">
              <h2>最近新增</h2>
              <button type="button" className="ask-link" onClick={browse}>
                查看全部 <ArrowRight size={16} />
              </button>
            </div>
            {items.length ? (
              <ItemGrid items={items.slice(0, 5)} open={open} />
            ) : (
              <div className="empty ask-empty">
                <PackageOpen size={28} strokeWidth={1.5} />
                <p>还没有记录，从家里的第一件物品开始吧。</p>
                <button type="button" className="secondary" onClick={add}>
                  <Plus size={16} />
                  新增物品
                </button>
              </div>
            )}
          </section>
        </>
      )}
    </section>
  );
}
