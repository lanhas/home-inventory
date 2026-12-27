import { afterEach, describe, expect, it, vi } from "vitest";
import {
  answer,
  catalog,
  filterItems,
  groupLocations,
  isPurchaseDate,
  lookup,
  outfitItems,
  outfitsFor,
  splitTags,
  todayLocal,
  validateDraft,
  validateOutfit,
  type Draft,
  type Item,
  type Outfit,
} from "../src/inventory";

const draft: Draft = {
  name: "格纹羊毛围巾",
  category: "衣橱",
  subcategory: "围巾",
  location: "主卧 / 衣柜 / 上层收纳盒",
  tags: ["通勤", "冬季"],
  purchased_on: "2025-11-18",
};
const scarf: Item = {
  ...draft,
  id: "1",
  created_at: "2026-01-04T11:00:00.000Z",
  photo_hash: "a".repeat(64),
  pending: true,
};
const hat: Item = {
  ...scarf,
  id: "2",
  name: "蓝色棒球帽",
  subcategory: "帽子",
  tags: ["通勤", "夏季"],
  location: "玄关 / 2 号箱",
  photo_hash: "",
  purchased_on: "2025-12-31",
  pending: false,
};
const coat: Item = {
  ...hat,
  id: "3",
  name: "白色羊绒大衣",
  subcategory: "外套",
  tags: ["冬季"],
  location: "玄关 / 10 号箱",
  purchased_on: "2025-12-19",
};
const milk: Item = {
  ...hat,
  id: "4",
  name: "鲜牛奶",
  category: "食品饮料",
  subcategory: "乳品",
  tags: [],
  location: "厨房 / 冰箱 / 冷藏室",
  purchased_on: "2026-01-01",
};
const book: Item = {
  ...hat,
  id: "5",
  name: "我的世界",
  category: "图书文娱",
  subcategory: "书籍",
  tags: ["Minecraft"],
  location: "",
  purchased_on: "",
};
const title: Item = { ...book, id: "6", name: "世界地图", tags: ["地理"] };
const stock = [scarf, hat, milk, coat, book];
const winter = [scarf, coat];

describe("v1 物品录入", () => {
  it("保留已有 17 个分类和子类顺序，未归类的物品有默认选项", () => {
    expect(Object.keys(catalog)).toHaveLength(17);
    expect(catalog["其他物品"][0]).toBe("待整理");
    expect(catalog["衣橱"]).toEqual(
      expect.arrayContaining(["裤子", "帽子", "围巾"]),
    );
    expect(catalog["食品饮料"]).toContain("乳品");
    expect(catalog["花草园艺"]).toContain("鲜花");
    expect(catalog["日用清洁"]).toContain("纸品");
    for (const options of Object.values(catalog)) {
      expect(options.length).toBeGreaterThan(0);
      expect(new Set(options).size).toBe(options.length);
    }
  });

  it("保留用户输入和标签顺序，清理空白及重复标签，不传出 UI 字段", () => {
    const fields = {
      ...draft,
      name: "  格纹羊毛围巾 ",
      tags: [" 通勤", "冬季", "通勤 "],
      localPath: "private.jpg",
    };
    expect(validateDraft(fields)).toStrictEqual(draft);
    expect(fields.tags).toEqual([" 通勤", "冬季", "通勤 "]);
    expect(splitTags(" 通勤、冬季, 通勤， 休闲\n \t通勤")).toEqual([
      "通勤",
      "冬季",
      "休闲",
    ]);
    expect(splitTags(" , 、")).toEqual([]);
  });

  it("未填写的可选信息必须留空，日期不默认成入库日", () => {
    const bare = { ...draft, tags: [], location: "", purchased_on: "" };
    expect(validateDraft(bare)).toEqual(bare);
  });

  it("遵循 Unicode 码点长度限制，接受汉字、表情及合法非 BMP 字符", () => {
    const name = "🧣".repeat(120);
    expect(validateDraft({ ...draft, name }).name).toBe(name);
    expect(() => validateDraft({ ...draft, name: name + "衫" })).toThrow(/120/);
    expect(() => validateDraft({ ...draft, name: "毛\u0000衣" })).toThrow(
      /无效/,
    );
    expect(() => validateDraft({ ...draft, name: "毛\uD83D衣" })).toThrow(
      /无效/,
    );
  });

  it.each<[Partial<Draft>, RegExp]>([
    [{ name: " " }, /名称/],
    [{ category: "\t" }, /分类/],
    [{ subcategory: "" }, /子类/],
    [{ category: "a".repeat(65) }, /64/],
    [{ subcategory: "a".repeat(65) }, /64/],
    [{ tags: ["毛衣", "  "] }, /标签/],
    [{ tags: ["a".repeat(65)] }, /64/],
    [{ tags: Array.from({ length: 33 }, (_, i) => String(i)) }, /32/],
    [{ location: "x".repeat(513) }, /512/],
    [{ purchased_on: "2025-02-29" }, /日期/],
  ])("不提交无效草稿 #%#", (fields, error) => {
    expect(() => validateDraft({ ...draft, ...fields })).toThrow(error);
  });

  it("只接受真实且补零的公历日期，跨时区不改变原值", () => {
    for (const date of [
      "0001-01-01",
      "2000-02-29",
      "2024-02-29",
      "9999-12-31",
    ]) {
      expect(isPurchaseDate(date)).toBe(true);
      expect(validateDraft({ ...draft, purchased_on: date }).purchased_on).toBe(
        date,
      );
    }
    for (const date of [
      "",
      "2026-7-2",
      "2026/07/02",
      "0000-01-01",
      "1900-02-29",
      "2026-04-31",
      "2026-00-12",
      "2025-12-01T00:00:00Z",
    ]) {
      expect(isPurchaseDate(date)).toBe(false);
    }
    expect(todayLocal(new Date(2025, 11, 31, 23, 59))).toBe("2025-12-31");
  });
});

describe("衣物引用与筛选", () => {
  it("保留选择顺序。保存后仍然可以从最新库存查到照片、位置和同步状态", () => {
    const ids = [coat.id, scarf.id];
    const saved = validateOutfit(" 冬日通勤 ", ids, stock);
    ids.pop();
    const outfit: Outfit = { id: "1", ...saved };
    expect(outfit.name).toBe("冬日通勤");
    expect(outfit.itemIds).toEqual([coat.id, scarf.id]);
    const updated = { ...scarf, pending: false, location: "客厅" };
    expect(outfitItems(outfit, [updated, coat])).toEqual([coat, updated]);
    const other = { ...outfit, id: "2", itemIds: [scarf.id, hat.id] };
    expect(outfitsFor(scarf.id, [outfit, other])).toEqual([outfit, other]);
    expect(outfitsFor(hat.id, [outfit, other])).toEqual([other]);
  });

  it("拒绝不完整、重复、失效和非衣橱单品", () => {
    expect(() => validateOutfit("冬日", [scarf.id], stock)).toThrow(/两件/);
    expect(() => validateOutfit("冬日", [scarf.id, scarf.id], stock)).toThrow(
      /重复/,
    );
    expect(() => validateOutfit("冬日", [scarf.id, "gone"], stock)).toThrow(
      /找不到/,
    );
    expect(() => validateOutfit("冬日", [scarf.id, milk.id], stock)).toThrow(
      /衣橱/,
    );
    expect(() => validateOutfit(" ", [scarf.id, coat.id], stock)).toThrow(
      /名称/,
    );
    expect(() =>
      validateOutfit("春".repeat(121), [scarf.id, coat.id], stock),
    ).toThrow(/120/);
  });

  it("明确选择未设位置和已同步时，不会因空值误选所有物品", () => {
    expect(filterItems(stock, { location: "" })).toEqual([book]);
    expect(filterItems(stock, { category: "衣橱", pending: false })).toEqual([
      hat,
      coat,
    ]);
    expect(
      filterItems(stock, {
        category: "衣橱",
        subcategory: "围巾",
        query: "通勤",
      }),
    ).toEqual([scarf]);
    expect(filterItems(stock, { tags: ["通勤", "冬季"] })).toEqual([scarf]);
    expect(
      filterItems(stock, { location: milk.location, query: "通勤" }),
    ).toEqual([]);
  });

  it("按购买日的闭区间过滤时，空日期不参与比较", () => {
    expect(filterItems(stock, { purchasedTo: "2025-11-18" })).toEqual([scarf]);
    expect(
      filterItems(stock, {
        purchasedFrom: "2025-12-19",
        purchasedTo: "2025-12-31",
      }),
    ).toEqual([hat, coat]);
    expect(filterItems(stock, { purchasedFrom: "2026-01-01" })).toEqual([milk]);
  });

  it("位置保留路径原文并按数字自然排序，同位置保留原始次序", () => {
    const second = { ...hat, id: "second" };
    expect(groupLocations([book, coat, hat, second])).toEqual([
      { location: hat.location, items: [hat, second] },
      { location: coat.location, items: [coat] },
      { location: "", items: [book] },
    ]);
    expect(groupLocations([])).toEqual([]);
  });
});

describe("本机问答", () => {
  afterEach(() => vi.useRealTimers());
  it.each<[string, Item[]]>([
    ["我的围巾放哪了？", [scarf]],
    ["有哪些衣服？", [scarf, hat, coat]],
    ["我有几件衣服？", [scarf, hat, coat]],
    ["衣橱 冬季", winter],
    ["我有哪些冬天能穿的衣服？", winter],
    ["2025-11-18", [scarf]],
    ["通勤", [scarf, hat]],
    ["冰箱里有什么？", [milk]],
    ["冰箱里有哪些食物？", [milk]],
    ["冰箱里还有什么吃的？", [milk]],
    ["主卧衣柜 上层 通勤", [scarf]],
    ["有没有蓝色帽子", [hat]],
    ["家里有哪些冬季衣物？", winter],
    ["我的围巾是什么时候买的？", [scarf]],
    ["2025年12月买的衣服", [hat, coat]],
    ["2025年12月31日买的帽子", [hat]],
    ["什么还没填购买日期？", [book]],
    ["未设位置的物品", [book]],
    ["哪些衣物有照片？", [scarf]],
    ["哪些还没同步？", [scarf]],
    ["待同步的围巾", [scarf]],
    ["已同步 衣橱", [hat, coat]],
    ["家里有哪些东西？", stock],
    ["ＭＩＮＥＣＲＡＦＴ", [book]],
    ["", stock],
    ["？？？", []],
    ["不存在", []],
    ["冰箱里的围巾", []],
    ["衣橱 蓝色 不存在", []],
  ])("查找 %s", (query, expected) => {
    expect(lookup(stock, query)).toEqual(expected);
  });

  it("冲突只计一件，按状态查找和追问位置时展示两端记录", () => {
    const disputed: Item = {
      ...scarf,
      pending: false,
      conflict: { ...scarf, pending: false, location: "玄关 / 挂架" },
    };
    const inventory = [disputed, hat, { ...milk, pending: true }];
    expect(filterItems(inventory, { pending: "conflict" })).toEqual([disputed]);
    expect(lookup(inventory, "需核对")).toEqual([disputed]);
    expect(lookup(inventory, "哪些还没同步？")).toEqual([
      disputed,
      inventory[2],
    ]);
    expect(lookup(inventory, "待同步")).toEqual([inventory[2]]);
    expect(lookup(inventory, "已同步")).toEqual([hat]);
    const result = answer(inventory, "我的围巾放哪了？");
    expect(result.items).toEqual([disputed]);
    expect(result.text).toContain("需核对");
    expect(result.text).toContain(scarf.location);
    expect(result.text).toContain("玄关 / 挂架");
    const accepted = { ...disputed.conflict! };
    const after = answer([accepted, hat], "它在哪？", result.items);
    expect(after.text).toContain("玄关 / 挂架");
    expect(after.text).not.toContain("需核对");
  });

  it("使用本地日历计算相对购买日期，跨年仍可追溯", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 0, 1, 0, 30));
    expect(lookup(stock, "昨天买的")).toEqual([hat]);
    expect(lookup(stock, "上个月买的衣服")).toEqual([hat, coat]);
    expect(lookup(stock, "今年买的")).toEqual([milk]);
    expect(lookup(stock, "今天买的")).toEqual([milk]);
  });

  it("优先匹配真实名称，只显示库存里有的字段", () => {
    expect(lookup([title, book], "我的世界")).toEqual([book]);
    expect(answer(stock, "我的围巾放哪了？").text).toContain(scarf.location);
    expect(answer(stock, "牛奶什么时候买的").text).toContain(milk.purchased_on);
    expect(answer(stock, "我的世界在哪").text).toContain("还没有记录");
    expect(answer(stock, "哪些食物快到期").text).toContain("无法判断");
    expect(answer(stock, "奶酪").items).toEqual([]);
  });

  it("按上一轮显示顺序追问，过滤后保留物品的最新状态", () => {
    const results = answer(stock, "我有哪些衣服？").items;
    expect(results).toEqual([scarf, hat, coat]);
    const next = { ...hat, location: "储藏间" };
    expect(answer([coat, next, scarf], "第二件在哪？", results)).toEqual({
      text: "蓝色棒球帽在储藏间。",
      items: [next],
    });
    expect(answer(stock, "有什么标签？", [hat]).text).toContain("通勤、夏季");
    expect(answer(stock, "放在哪？", [hat]).text).toContain(hat.location);
    expect(answer(stock, "什么时候买的？", [hat]).text).toContain(
      hat.purchased_on,
    );
    expect(answer(stock, "第2件什么时候买的？", results).text).toContain(
      hat.purchased_on,
    );
    expect(answer(stock, "最后一件有什么标签", results).text).toContain("冬季");
    expect(answer(stock, "倒数第二件放哪了", results).items).toEqual([hat]);
    expect(answer(stock, "其中只看冬季的", results).items).toEqual(winter);
    expect(answer(stock, "只看待同步的", results).items).toEqual([scarf]);
    expect(answer(stock, "这些都放在哪里？", results).text).toContain(
      hat.location,
    );
    expect(answer(stock, "冰箱里有什么？", results).items).toEqual([milk]);
  });

  it("没有上轮、序号越界或结果已删除时，不扩展成全部库存", () => {
    expect(answer(stock, "第二件在哪？").items).toEqual([]);
    expect(answer(stock, "第十一件呢？", winter).text).toContain("2 条");
    expect(answer(stock, "其中衣服", []).items).toEqual([]);
    expect(answer([coat], "第一件呢", winter).items).toEqual([]);
  });
});
