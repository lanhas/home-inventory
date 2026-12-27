import { expect, test, type Locator, type Page } from "@playwright/test";
import { calls, mount } from "./harness";

function button(context: Page | Locator, name: string) {
  return context.getByRole("button", { name, exact: true });
}

function dialog(page: Page, name: string) {
  return page.getByRole("dialog", { name, exact: true });
}

async function expectFits(page: Page) {
  // Include inner scroll containers. A clipped document can otherwise hide a
  // dialog that is wider than the phone, or an overflowing bottom bar.
  const overflow = await page.evaluate(() => {
    return Array.from(
      document.querySelectorAll<HTMLElement>(
        "html, main, .content, .mobile-nav, [role=dialog], .dialog-content",
      ),
    )
      .filter((node) => {
        if (!node.clientWidth) return false;
        const box = node.getBoundingClientRect();
        return (
          node.scrollWidth > node.clientWidth + 1 ||
          box.left < -1 ||
          box.right > window.innerWidth + 1
        );
      })
      .map((node) => node.className || node.tagName);
  });
  expect(overflow).toEqual([]);
}

test("桌面离线问答可以追问上一轮、查看物品和回到初始页", async ({ page }) => {
  await mount(page);
  const main = page.getByRole("main");
  await expect(
    main.getByRole("heading", { name: "想找家里的什么？" }),
  ).toBeVisible();
  await expect(main.getByText("最近新增")).toBeVisible();
  await expect(button(main, "格纹羊毛围巾").getByRole("img")).toHaveJSProperty(
    "naturalWidth",
    80,
  );
  await button(main, "有哪些衣服？").click();
  await expect(main.getByRole("status")).toContainText("3 条相关记录");
  await expect(button(main, "鲜牛奶")).toHaveCount(0);
  await button(main, "第二件在哪？").click();
  await expect(main.getByRole("status")).toContainText(
    "蓝色牛仔裤在主卧 / 衣柜 / 下层",
  );
  await button(main, "什么时候买的？").click();
  await expect(main.getByRole("status")).toContainText("2025-11-08");
  await button(main, "上一问").click();
  await expect(main.getByRole("status")).toContainText("衣柜 / 下层");
  await button(main, "下一问").click();
  await button(main, "蓝色牛仔裤").click();
  const detail = dialog(page, "物品详情");
  await expect(detail.getByText("衣橱 / 裤子")).toBeVisible();
  await expect(detail.getByText("主卧 / 衣柜 / 下层")).toBeVisible();
  await expect(detail.getByText("通勤")).toBeVisible();
  await expect(
    detail.getByRole("img", { name: "蓝色牛仔裤" }),
  ).toHaveJSProperty("naturalWidth", 256);
  await page.keyboard.press("Escape");
  await expect(detail).toHaveCount(0);
  const ask = main.getByRole("textbox", { name: "问一问" });
  await ask.fill("冰箱里有哪些食物？");
  await ask.press("Enter");
  await expect(button(main, "鲜牛奶")).toBeVisible();
  await ask.fill("衣柜里的牛奶");
  await button(main, "查找").click();
  await expect(main.getByRole("status")).toContainText("没有找到");
  await expect(button(main, "鲜牛奶")).toHaveCount(0);
  await button(main, "重新查找").click();
  await expect(main.getByText("最近新增")).toBeVisible();
  await expect(button(main, "上一问")).toHaveCount(0);
  await expectFits(page);
  expect(
    (await calls(page)).filter(
      (method) => method !== "snapshot" && method !== "photo",
    ),
  ).toEqual([]);
});

test("Windows 桥接下按名称、标签、位置、购买日期和同步状态交叉筛选", async ({
  page,
}) => {
  await mount(page, { windows: true });
  const main = page.getByRole("main");
  await button(main, "查看全部").click();
  await expect(main.getByRole("heading", { name: "全部物品" })).toBeVisible();
  const search = main.getByRole("searchbox", { name: "查找物品" });
  await search.fill("主卧 通勤");
  await expect(main.getByText("2 条", { exact: true })).toBeVisible();
  await button(main, "筛选").click();
  await main.getByRole("combobox", { name: "排序" }).selectOption("purchased");
  await expect(main.locator(".item-grid button b")).toHaveText([
    "格纹羊毛围巾",
    "蓝色牛仔裤",
  ]);
  await main
    .getByRole("combobox", { name: "标签" })
    .selectOption({ label: "通勤" });
  await main.getByLabel("购买起始日").fill("2025-11-08");
  await main.getByLabel("购买截止日").fill("2025-11-08");
  await expect(button(main, "蓝色牛仔裤")).toBeVisible();
  await expect(button(main, "格纹羊毛围巾")).toHaveCount(0);
  await main
    .getByRole("combobox", { name: "位置" })
    .selectOption({ label: "主卧 / 衣柜 / 下层" });
  await main
    .getByRole("combobox", { name: "同步状态" })
    .selectOption({ label: "已同步" });
  await expect(main.getByText("没有符合条件的物品")).toBeVisible();
  await button(main, "重置条件").click();
  await expect(main.getByText("4 条", { exact: true })).toBeVisible();
  await expect(search).toHaveValue("");
  await expectFits(page);
});

test("从相机入口选择和撤销照片，取消不会留下库存记录", async ({ page }) => {
  await mount(page, { empty: true });
  const main = page.getByRole("main");
  await button(main, "从照片新增物品").click();
  const add = dialog(page, "新增物品");
  const preview = add.getByRole("img", { name: "照片预览" });
  await expect(preview).toBeVisible();
  await button(add, "移除照片").click();
  await expect(preview).toHaveCount(0);
  await button(add, "选择照片").click();
  await expect(preview).toBeVisible();
  await button(add, "关闭").click();
  await expect(
    main.getByText("还没有记录，从家里的第一件物品开始吧。"),
  ).toBeVisible();
  expect((await calls(page)).filter((method) => method !== "snapshot")).toEqual(
    ["selectPhoto", "discardPhoto", "selectPhoto", "discardPhoto"],
  );
});

test("已有记录的待传清单可以返回详情，配对后核对数据只读", async ({ page }) => {
  await mount(page, { windows: true });
  await button(page, "家庭主机").click();
  const host = dialog(page, "家庭主机");
  await expect(host.getByText("本机待同步 · 4 条")).toBeVisible();
  await expect(button(host, "核对数据")).toHaveCount(0);
  await host.getByRole("button", { name: /格纹羊毛围巾/ }).click();
  const detail = dialog(page, "物品详情");
  await expect(detail.getByText("待同步")).toBeVisible();
  await button(detail, "关闭").click();
  await button(host, "配对并同步").click();
  await expect(host.getByRole("alert")).toContainText("请先粘贴配对码");
  const code = host.getByLabel("配对码");
  await expect(code).toHaveAttribute("type", "password");
  await code.fill("invalid");
  await button(host, "配对并同步").click();
  await expect(host.getByRole("alert")).toContainText("完整配对码");
  expect(await calls(page)).not.toContain("pair");
  // This is consumed by the fixture's in-memory bridge only.
  await code.fill("jia1.fixture");
  await button(host, "配对并同步").click();
  await expect(host.getByText("本机待同步 · 0 条")).toBeVisible();
  await expect(host.getByText("已同步", { exact: true })).toBeVisible();
  await expect(code).toHaveCount(0);
  await button(host, "核对数据").click();
  await expect(host.getByRole("status")).toContainText(
    "4 条物品一致，4 张独立图片一致（变更序号 4）",
  );
  expect(await calls(page)).not.toContain("sync");
  await button(host, "立即同步").click();
  await expect(host.getByRole("status")).toHaveCount(0);
  await button(host, "更新同一主机的地址").click();
  await expect(code).toHaveValue("");
  await button(host, "取消更新地址").click();
  await button(host, "关闭").click();
  await button(page, "格纹羊毛围巾").click();
  await expect(detail.getByText("已同步")).toBeVisible();
  expect(
    (await calls(page)).filter((method) =>
      ["pair", "sync", "audit"].includes(method),
    ),
  ).toEqual(["pair", "audit", "sync"]);
});

test.describe("窄屏 320px", () => {
  test.use({ viewport: { width: 320, height: 568 } });

  test("空家庭核对不会误报已验证照片", async ({ page }) => {
    await mount(page, { paired: true, empty: true });
    await expectFits(page);
    await button(page, "家庭主机").click();
    const host = dialog(page, "家庭主机");
    await button(host, "核对数据").click();
    await expect(host.getByRole("status")).toContainText("均为空库");
    await expect(host.getByRole("status")).toContainText(
      "尚无物品或图片可验证",
    );
    await expectFits(page);
  });

  test("分类内图文新增保留位置、子类、购买日和标签，校验失败不丢失草稿", async ({
    page,
  }) => {
    await mount(page, { empty: true, offer: "testflight" });
    const main = page.getByRole("main");
    await button(page, "全部分类").click();
    await expect(main.getByText("共 17 类")).toBeVisible();
    await main.getByRole("searchbox", { name: "搜索全部分类" }).fill("围巾");
    await button(main, "衣橱").click();
    await button(main, "围巾").click();
    await expect(button(main, "围巾")).toHaveAttribute("aria-pressed", "true");
    await expectFits(page);
    await button(page, "新增").click();
    const add = dialog(page, "新增物品");
    await expect(
      add.getByRole("combobox", { name: "分类", exact: true }),
    ).toHaveValue("衣橱");
    await expect(add.getByRole("combobox", { name: "子类" })).toHaveValue(
      "围巾",
    );
    const name = add.getByLabel("物品名称");
    await name.fill(" ");
    await add.getByLabel("存放位置").fill("主卧 / 深色抽屉");
    await add.getByLabel("购买日期").fill("2025-11-18");
    await add.getByLabel("标签").fill("羊绒、冬季， 羊绒");
    await button(add, "拍照").click();
    await expect(add.getByRole("img", { name: "照片预览" })).toBeVisible();
    await button(add, "保存物品").click();
    await expect(add.getByRole("alert")).toContainText("物品名称");
    expect(await calls(page)).not.toContain("add");
    await expect(add.getByLabel("存放位置")).toHaveValue("主卧 / 深色抽屉");
    await expectFits(page);
    await name.fill("  米色羊绒围巾  ");
    await button(add, "保存物品").click();
    await expect(add).toHaveCount(0);
    const card = button(main, "米色羊绒围巾");
    await expect(card.getByText("待同步")).toBeVisible();
    await card.click();
    const detail = dialog(page, "物品详情");
    await expect(detail.getByText("衣橱 / 围巾")).toBeVisible();
    await expect(detail.getByText("2025-11-18")).toBeVisible();
    await expect(detail.getByText("主卧 / 深色抽屉")).toBeVisible();
    await expect(detail.locator(".tags span")).toHaveText(["羊绒", "冬季"]);
    await expect(detail.getByRole("img")).toHaveJSProperty("naturalWidth", 256);
    await expectFits(page);
    await button(detail, "关闭").click();
    await button(page, "更多").click();
    await button(dialog(page, "更多"), "存放位置").click();
    await main.getByRole("searchbox", { name: "搜索存放位置" }).fill("羊绒");
    await button(main, "主卧 / 深色抽屉").click();
    await expect(card).toBeVisible();
    await button(page, "新增").click();
    await expect(add.getByLabel("存放位置")).toHaveValue("主卧 / 深色抽屉");
    await button(add, "关闭").click();
    await button(page, "问一问").click();
    await button(main, "我的围巾放哪了？").click();
    await expect(main.getByRole("status")).toContainText(
      "米色羊绒围巾在主卧 / 深色抽屉",
    );
    await button(main, "有什么标签？").click();
    await expect(main.getByRole("status")).toContainText("羊绒、冬季");
    await expectFits(page);
    expect((await calls(page)).filter((m) => m === "add")).toHaveLength(1);
  });

  test("从衣物详情创建、筛选、调序、编辑和确认删除搭配，原物品仍在", async ({
    page,
  }) => {
    await mount(page);
    const main = page.getByRole("main");
    const detail = dialog(page, "物品详情");
    await button(main, "格纹羊毛围巾").click();
    await button(detail, "用它搭配").click();
    const editor = dialog(page, "新建搭配");
    await expect(editor.getByText(/已选 1 件/)).toBeVisible();
    await expect(button(editor, "鲜牛奶")).toHaveCount(0);
    await button(editor, "保存搭配").click();
    await expect(editor.getByRole("alert")).toContainText("至少选择两件");
    await editor.getByRole("searchbox", { name: "筛选衣物" }).fill("蓝色");
    await button(editor, "蓝色牛仔裤").click();
    await button(editor, "保存搭配").click();
    await expect(editor.getByRole("alert")).toContainText("搭配名称");
    await editor.getByLabel("搭配名称").fill("周末郊游");
    await button(editor, "前移蓝色牛仔裤").click();
    await expect(editor.locator(".piece b")).toHaveText([
      "蓝色牛仔裤",
      "格纹羊毛围巾",
    ]);
    await expectFits(page);
    await button(editor, "保存搭配").click();
    await expect(main.getByText(/搭配仅保存在本机/)).toBeVisible();
    await expect(main.locator(".item-grid button b")).toHaveText([
      "蓝色牛仔裤",
      "格纹羊毛围巾",
    ]);
    await button(main, "蓝色牛仔裤").click();
    await button(detail, "周末郊游").click();
    const edit = dialog(page, "编辑搭配");
    await edit.getByLabel("搭配名称").fill("轻松通勤");
    await button(edit, "移除格纹羊毛围巾").click();
    await button(edit, "白色针织衫").click();
    await button(edit, "保存搭配").click();
    await expect(main.getByRole("heading", { name: /轻松通勤/ })).toBeVisible();
    await expect(main.locator(".item-grid button b")).toHaveText([
      "蓝色牛仔裤",
      "白色针织衫",
    ]);
    await expectFits(page);
    const confirmation = dialog(page, "删除这套搭配？");
    await button(main, "删除搭配").click();
    await button(confirmation, "取消").click();
    await expect(button(main, "编辑搭配")).toBeVisible();
    await button(main, "删除搭配").click();
    await button(confirmation, "删除搭配").click();
    await expect(main.getByText("从一件喜欢的衣物开始")).toBeVisible();
    await button(page, "全部物品").click();
    await expect(main.getByText("4 条", { exact: true })).toBeVisible();
    expect(
      (await calls(page)).filter((m) =>
        ["saveOutfit", "deleteOutfit"].includes(m),
      ),
    ).toEqual(["saveOutfit", "saveOutfit", "deleteOutfit"]);
  });
});
