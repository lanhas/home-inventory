import type { Item } from "./model";
import { syncStatus, todayLocal } from "./model";

export interface Answer {
  text: string;
  items: Item[];
}

const aliases = new Map<string, string>([
  ["衣服", "衣橱"],
  ["衣物", "衣橱"],
  ["衣裳", "衣橱"],
  ["鞋子", "鞋靴"],
  ["裙子", "裙装"],
  ["包包", "箱包"],
  ["食物", "食品饮料"],
  ["食品", "食品饮料"],
  ["吃的", "食品饮料"],
  ["吃的东西", "食品饮料"],
  ["日用品", "日用清洁"],
  ["电器", "家用电器"],
  ["家电", "家用电器"],
  ["植物", "花草园艺"],
  ["花草", "花草园艺"],
  ["冬天", "冬季"],
  ["冬装", "冬季"],
  ["夏天", "夏季"],
  ["秋天", "秋季"],
  ["春天", "春季"],
]);

const normalize = (value: string) =>
  value.normalize("NFKC").toLowerCase().trim();
const tidy = (value: string) =>
  normalize(value).replace(/[?。！!.，,、\s]+$/u, "");
const terms = (text: string) => text.split(/[\s,，、/]+/u).filter(Boolean);

function matchesText(
  item: Item,
  words: string[],
  allowCompounds: boolean,
): boolean {
  const fields = [
    item.name,
    item.category,
    item.subcategory,
    item.location,
    item.location.replace(/[/／\s>]+/gu, ""),
    ...item.tags,
    item.purchased_on,
  ].map(normalize);
  function has(term: string) {
    const alias = aliases.get(term);
    return fields.some(
      (field) => field.includes(term) || (!!alias && field.includes(alias)),
    );
  }
  // "冬季围巾" may be a tag and a subcategory, or part of a single name.
  // Only split at known terms. An unknown qualifier must never disappear.
  function compound(term: string) {
    const boundaries = [
      item.category,
      item.subcategory,
      ...item.tags,
      ...aliases.keys(),
    ];
    return boundaries.some((value) => {
      const word = normalize(value);
      if (!word || word.length >= term.length) return false;
      if (term.startsWith(word))
        return has(word) && has(term.slice(word.length));
      if (term.endsWith(word))
        return has(word) && has(term.slice(0, -word.length));
      return false;
    });
  }
  return words.every((word) => has(word) || (allowCompounds && compound(word)));
}

const allItems =
  /^(?:全部|所有|所有的|全部的)?(?:库存|物品|东西|记录|物件|商品)?$/u;
const allQuestion =
  /^(?:我|家里|我家|我家里|我现在|现在)?(?:还有|有)?(?:哪些|什么|多少|几件)(?:物品|东西|库存|记录)?$/u;

/** Recognized prefixes and suffixes only apply after direct matching. This
 * lets a user search for names like "我的世界" without losing the possessive. */
function keywords(question: string): string[] {
  return terms(
    question
      .replace(
        /^(?:请问|请|帮我找找|帮我查查|帮我查一下|帮我找|帮我看看|看看|查找|搜索|我家里|家里|我家|我现在|我的|我|现在|还|有没有|有几件|有几个|有多少件?|有哪些|有什么|哪些|什么|有|所有的?|全部的?|\s)+/u,
        "",
      )
      .replace(/(?:了|呢|吗|呀|吧)$/u, "")
      .replace(
        /(?:都|是)?(?:收在|放在|放到|放|在)?(?:哪儿|哪里|哪|什么地方|什么位置|存放位置|位置|还有多少|有多少|有几件|有几个|有几条|有几种|有没有|里面有什么|里面有哪些|里有什么|里有哪些|有哪些|有什么|有哪些标签|有什么标签|标签|购买日期|购买时间|入库时间|什么时候买的?|哪天买的?|几号买的?|什么时候购入的?|什么时候购买的?)$/u,
        "",
      )
      .replace(/^(?:什么时候买的?|哪天买的?|几号买的?|在|放在|存放在)/u, "")
      .replace(/里(?:面)?(?:有哪些|有什么|还有哪些|还有什么|还有|有|的)/gu, " ")
      .replace(/(?:还有哪些|还有什么|有哪些|有什么|有没有|有多少)/gu, " ")
      .replace(/吃的(?:东西)?/gu, "食物")
      .replace(/(?:能穿|穿|购买|买|购入|添加|入库)?的(?!东西)/gu, " ")
      .replace(/(?:^|\s)(?:所有|全部|东西|物品|记录)(?=\s|$)/gu, " ")
      .replace(/(?:里|里面)$/u, "")
      .replace(/(?:标签为|标签是|带有|标记为)/gu, " ")
      .replace(/(?:标签)(?=\s|$)/gu, " ")
      .replace(/(?:^|\s)#/gu, " "),
  );
}

function dateTerm(value: string): string {
  const now = todayLocal();
  switch (value) {
    case "今天":
      return now;
    case "昨天": {
      const day = new Date();
      day.setDate(day.getDate() - 1);
      return todayLocal(day);
    }
    case "这个月":
    case "本月":
      return now.slice(0, 7);
    case "上个月":
    case "上月": {
      const day = new Date();
      day.setDate(1);
      day.setMonth(day.getMonth() - 1);
      return todayLocal(day).slice(0, 7);
    }
    case "今年":
      return now.slice(0, 4);
    case "去年":
      return String(Number(now.slice(0, 4)) - 1);
    default:
      return value
        .replace(/年|月/gu, "-")
        .replace(/[日号-]$/u, "")
        .split("-")
        .map((part) => part.padStart(2, "0"))
        .join("-");
  }
}

function search(items: Item[], question: string): Item[] {
  if (!question) return [];
  const literal = terms(question);
  if (!literal.length) return [];
  const direct = items.filter((item) => matchesText(item, literal, false));
  if (direct.length) return direct;

  // A purchase date never matches a similarly named tag or an entry's
  // creation timestamp. In particular, records with no purchase date stay out.
  const filters: Array<(item: Item) => boolean> = [];
  const rest = question
    .replace(
      /(?:\d{4}年(?:\d{1,2}月(?:\d{1,2}[日号])?)?|\d{4}-\d{1,2}(?:-\d{1,2})?|今天|昨天|这个月|本月|上个月|上月|今年|去年)(?:购买|买|购入)?的?/gu,
      (word) => {
        const date = dateTerm(word.replace(/(?:购买|买|购入)?的?$/u, ""));
        filters.push((item) => item.purchased_on.startsWith(date));
        return " ";
      },
    )
    .replace(
      /(?:还?没(?:有)?|未)(?:填|填写|记|记录|设置|设)?(?:购买)?日期/gu,
      () => {
        filters.push((item) => !item.purchased_on);
        return " ";
      },
    )
    .replace(
      /(?:还?没(?:有)?|未)(?:填写|填|记录|记|设置|设)?(?:存放)?位置/gu,
      () => {
        filters.push((item) => !item.location);
        return " ";
      },
    )
    .replace(/未同步|待同步|还没同步|已同步|需核对|有冲突/gu, (status) => {
      if (status === "未同步" || status === "还没同步") {
        filters.push((item) => syncStatus(item) !== "已同步");
      } else {
        const expected = status === "有冲突" ? "需核对" : status;
        filters.push((item) => syncStatus(item) === expected);
      }
      return " ";
    })
    .replace(/有照片|有图片|没照片|没有照片|没有图片|无照片/gu, (status) => {
      filters.push((item) => !!item.photo_hash === status.startsWith("有"));
      return " ";
    })
    .trim();
  const words = keywords(rest);
  if (
    !words.length &&
    !filters.length &&
    !allItems.test(question) &&
    !allQuestion.test(question)
  ) {
    return [];
  }
  return items.filter(
    (item) =>
      filters.every((ok) => ok(item)) &&
      (!words.length || matchesText(item, words, true)),
  );
}

/** Free text search for lists, outfit picker and collection filters. */
export function lookup(items: Item[], query: string): Item[] {
  return query.trim() ? search(items, tidy(query)) : items;
}

const numeral = "零一二三四五六七八九";
function number(value: string): number {
  if (/^\d+$/u.test(value)) return Number(value);
  if (value === "两") return 2;
  const [tens, units] = value.split("十");
  if (units === undefined) return numeral.indexOf(value);
  return (
    (tens ? numeral.indexOf(tens) : 1) * 10 +
    (units ? numeral.indexOf(units) : 0)
  );
}

function describe(question: string, rows: Item[]): string {
  if (!rows.length) return "没有找到对应记录，可以试试名称、位置或标签。";
  const bought = /购买|购入|买的|几号买|哪天买|什么时候买/u.test(question);
  const tag = /(?:有什么|有哪些|什么)?标签(?:呢|吗)?$/u.test(question);
  const where = /位置|在哪|放哪|哪里|哪儿|什么地方/u.test(question);
  const entered = question.includes("入库时间");
  const detail = (item: Item) => {
    const remote = item.conflict;
    if (remote && !entered) {
      const field = bought ? "购买日期" : tag ? "标签" : "位置";
      const value = (i: Item) =>
        bought
          ? i.purchased_on || "未填写"
          : tag
            ? i.tags.join("、") || "无标签"
            : i.location || "未设位置";
      if (value(item) !== value(remote)) {
        return `${item.name}的${field}需核对。本机记录为「${value(item)}」，主机记录为「${value(remote)}」`;
      }
    }
    if (bought)
      return item.purchased_on
        ? `${item.name}的购买日期是 ${item.purchased_on}`
        : `${item.name}没有填写购买日期`;
    if (entered)
      return `${item.name}的入库日期是 ${todayLocal(new Date(item.created_at))}`;
    if (tag)
      return item.tags.length
        ? `${item.name}的标签有${item.tags.join("、")}`
        : `${item.name}没有填写标签`;
    return item.location
      ? `${item.name}在${item.location}`
      : `${item.name}还没有记录存放位置`;
  };
  if (rows.length === 1) return detail(rows[0]) + "。";
  if (rows.length <= 3 && (where || bought || tag || entered)) {
    return rows.map(detail).join("；") + "。";
  }
  return `找到了 ${rows.length} 条相关记录。`;
}

/** Handle followups from the last visible result, resolving by ID against the
 * latest snapshot. Never reuse a stale location or silently renumber records. */
export function answer(
  items: Item[],
  query: string,
  previous?: Item[],
): Answer {
  const q = tidy(query);
  if (!q) return { text: "请输入物品名称、位置或标签。", items: [] };
  if (/到期|过期|临期|保质期/u.test(q)) {
    return { text: "当前记录没有到期日期，无法判断是否过期。", items: [] };
  }
  const ordinal = q.match(
    /^(?:请问|那)?(?:最后一|(?:倒数)?第([1-9]\d*|[一二两三四五六七八九]?十[一二三四五六七八九]?|[一二两三四五六七八九]))(?:个|条|项|件|张|本|双|种|套|瓶|盒|包|只|袋)/u,
  );
  const scope = q.match(
    /^(?:其中|这些|它们|里面的|只看|只要|刚才的|上面这些|上面的|这里面|上一轮|这几件)/u,
  );
  const detail =
    /^(?:那|它|这个|这件|那个|那件)?(?:是)?(?:什么时候买|哪天买|几号买|购买日期|(?:有什么|有哪些|什么)?标签|入库时间|位置|放哪|放在哪|在哪)(?:里|儿|的)?(?:呢|了|吗)?$/u.test(
      q,
    );
  const followup = ordinal || scope || (detail && previous !== undefined);
  if (!followup) {
    const rows = search(items, q);
    return { text: describe(q, rows), items: rows };
  }
  if (!previous?.length)
    return { text: "上次没有可供筛选的记录，请先查找物品。", items: [] };
  const current = new Map(items.map((item) => [item.id, item]));
  if (ordinal) {
    const n = ordinal[1] ? number(ordinal[1]) : 1;
    const index = /倒数|最后/u.test(ordinal[0]) ? previous.length - n : n - 1;
    const selected = previous[index];
    if (!selected)
      return {
        text: `上次只找到 ${previous.length} 条记录，请换一个序号。`,
        items: [],
      };
    const item = current.get(selected.id);
    if (!item)
      return { text: "这条记录已经不在本机库存中，请重新查找。", items: [] };
    return { text: describe(q, [item]), items: [item] };
  }
  const prior = previous
    .map((item) => current.get(item.id))
    .filter((row): row is Item => row !== undefined);
  const refinement = scope
    ? q
        .slice(scope[0].length)
        .replace(/^(?:的|只看|里|里面|还有|呢|都|\s)+/u, "")
    : "";
  const rows =
    !refinement ||
    /^(?:放在哪|放哪|在哪|购买日期|什么时候买|哪天买|标签|位置|有几件)/u.test(
      refinement,
    )
      ? prior
      : search(prior, refinement);
  return { text: describe(q, rows), items: rows };
}
