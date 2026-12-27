import { expect, test, type Locator, type Page } from "@playwright/test";
import { calls, mount } from "./harness";
import type { Item } from "../src/inventory";

const scarf = "格纹羊毛围巾";
const shelf = "主卧 / 衣柜 / 上层收纳盒";
function button(parent: Page | Locator, name: string) {
  return parent.getByRole("button", { name, exact: true });
}

function dialog(page: Page, name: string) {
  return page.getByRole("dialog", { name, exact: true });
}

async function update(page: Page, change: Partial<Item>, conflict = false) {
  await page.evaluate(
    ({ change, conflict }) =>
      window.__testRemoteUpdate("scarf", change, conflict),
    { change, conflict },
  );
}

async function writes(page: Page) {
  return (await calls(page)).filter((method) =>
    ["edit", "add", "resolveConflict"].includes(method),
  );
}

async function fits(page: Page) {
  expect(
    await page.evaluate(() =>
      Array.from(
        document.querySelectorAll<HTMLElement>(
          "[role=dialog], .dialog-content, .dialog footer, .toast",
        ),
      ).every((element) => {
        const box = element.getBoundingClientRect();
        return (
          box.left >= -1 &&
          box.right <= window.innerWidth + 1 &&
          element.scrollWidth <= element.clientWidth + 1
        );
      }),
    ),
  ).toBe(true);
}

test("Windows · 从衣橱编辑，切换分类需确认子类，保存后仍显示同一件物品", async ({
  page,
}) => {
  await mount(page, { windows: true });
  await button(page, "衣橱").click();
  await button(page, "围巾").click();
  await button(page, scarf).click();
  const detail = dialog(page, "物品详情");
  const before = await detail.getByRole("img").getAttribute("src");
  const created = await detail
    .getByText("入库时间")
    .locator("+ dd")
    .textContent();
  await button(detail, "编辑").click();
  const form = dialog(page, "编辑物品");
  const save = button(form, "保存修改");
  const name = form.getByLabel("物品名称");
  const category = form.getByRole("combobox", { name: "分类", exact: true });
  const sub = form.getByLabel("子类");
  await expect(save).toBeDisabled();
  await expect(name).toHaveValue(scarf);
  await expect(category).toHaveValue("衣橱");
  await expect(sub).toHaveValue("围巾");
  await expect(form.getByLabel("存放位置")).toHaveValue(shelf);
  await expect(form.getByLabel("购买日期")).toHaveValue("2025-11-18");
  await expect(form.getByLabel("标签")).toHaveValue("冬季，通勤");
  await expect(form.getByRole("img")).toBeVisible();
  await category.selectOption("家具家纺");
  await expect(sub).toHaveValue("");
  await expect(form.getByText(/原子类/)).toBeVisible();
  await expect(save).toBeDisabled();
  await category.selectOption("衣橱");
  await expect(sub).toHaveValue("围巾");
  await expect(save).toBeDisabled();
  await category.selectOption("家具家纺");
  await sub.selectOption("床品");
  await name.fill("  羊毛盖毯  ");
  await form.getByLabel("存放位置").fill("客厅 / 沙发");
  await form.getByLabel("购买日期").fill("2024-02-29");
  await form.getByLabel("标签").fill("羊毛、冬季 羊毛");
  await save.click();
  await expect(detail.getByRole("heading", { name: "羊毛盖毯" })).toBeVisible();
  await expect(detail.getByText("家具家纺 / 床品")).toBeVisible();
  await expect(detail.getByText("客厅 / 沙发")).toBeVisible();
  await expect(detail.getByText("2024-02-29")).toBeVisible();
  await expect(detail.getByText(created!, { exact: true })).toBeVisible();
  await expect(detail.getByRole("img")).toHaveAttribute("src", before!);
  await expect(detail.locator(".tags span")).toHaveText(["羊毛", "冬季"]);
  await expect(detail.getByText("待同步")).toBeVisible();
  await button(detail, "关闭").click();
  await expect(page.getByText("没有符合条件的物品")).toBeVisible();
  await button(page, "全部物品").click();
  await expect(page.getByText("4 条", { exact: true })).toBeVisible();
  await expect(button(page, "羊毛盖毯")).toHaveCount(1);
  expect(await writes(page)).toEqual(["edit"]);
});

test("待同步物品可编辑，取消、关闭和 Esc 都保护草稿，失败后能重试照片替换并撤回移除", async ({
  page,
}) => {
  await mount(page, { failFirstEdit: true });
  await button(page, "家庭主机").click();
  const host = dialog(page, "家庭主机");
  await host.getByRole("button", { name: /格纹羊毛围巾/ }).click();
  const detail = dialog(page, "物品详情");
  const form = dialog(page, "编辑物品");
  const discard = dialog(page, "放弃未保存的修改？");
  const old = await detail.getByRole("img").getAttribute("src");
  await button(detail, "编辑").click();
  await button(form, "更换照片").click();
  await button(form, "取消").click();
  await expect(discard).toBeVisible();
  await button(discard, "继续编辑").click();
  await expect(form.getByRole("img", { name: "照片预览" })).toBeVisible();
  await button(form, "关闭").click();
  await expect(discard).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(form).toBeVisible();
  await page.keyboard.press("Escape");
  await button(discard, "放弃修改").click();
  await expect(detail.getByRole("img")).toHaveAttribute("src", old!);
  expect(await calls(page)).toContain("discardPhoto");
  expect(await writes(page)).toEqual([]);
  await button(detail, "编辑").click();
  await button(form, "更换照片").click();
  await form.getByLabel("物品名称").fill(" ");
  await button(form, "保存修改").click();
  await expect(form.getByRole("alert")).toContainText("物品名称");
  expect(await writes(page)).toEqual([]);
  await form.getByLabel("物品名称").fill("格纹长围巾");
  await button(form, "保存修改").click();
  await expect(form.getByRole("alert")).toContainText("重试");
  await expect(form.getByRole("img", { name: "照片预览" })).toBeVisible();
  await button(form, "保存修改").click();
  await expect(detail.getByRole("img")).toBeVisible();
  await expect(detail.getByRole("img")).not.toHaveAttribute("src", old!);
  await button(detail, "编辑").click();
  await button(form, "移除照片").click();
  await expect(form.getByRole("img")).toHaveCount(0);
  await button(form, "恢复原图").click();
  await expect(form.getByRole("img")).toBeVisible();
  await expect(button(form, "保存修改")).toBeDisabled();
  await button(form, "移除照片").click();
  await form.getByLabel("购买日期").fill("");
  await form.getByLabel("标签").fill("");
  await button(form, "保存修改").click();
  await expect(detail.getByText("未知")).toBeVisible();
  await expect(detail.locator(".tags span")).toHaveCount(0);
  await expect(detail.getByRole("img")).toHaveCount(0);
  await button(detail, "关闭").click();
  await expect(host.getByText("格纹长围巾")).toBeVisible();
  expect(await writes(page)).toEqual(["edit", "edit", "edit"]);
});

test("编辑过程中同步更新，核对后带入对方修改，保留自己的字段和新照片，仍需手动保存", async ({
  page,
}) => {
  await mount(page, { paired: true });
  await button(page, scarf).click();
  const detail = dialog(page, "物品详情");
  await button(detail, "编辑").click();
  const form = dialog(page, "编辑物品");
  await form.getByLabel("存放位置").fill("书房");
  await form.getByLabel("子类").selectOption("上衣");
  await button(form, "更换照片").click();
  await update(page, {
    name: "红围巾",
    location: "门厅",
    tags: ["新标签"],
    purchased_on: "2025-10-11",
  });
  await expect(form.getByRole("alert")).toContainText("草稿已保留");
  await expect(button(form, "保存修改")).toBeDisabled();
  await expect(form.getByLabel("存放位置")).toHaveValue("书房");
  await button(form, "核对新版本").click();
  const review = dialog(page, "核对新版本");
  await expect(review.getByRole("alert")).toContainText("双方都修改了存放位置");
  await expect(review.getByText("门厅")).toBeVisible();
  await button(review, "返回草稿").click();
  await expect(form.getByLabel("物品名称")).toHaveValue(scarf);
  await button(form, "核对新版本").click();
  await button(review, "保留草稿继续编辑").click();
  await expect(form.getByLabel("物品名称")).toHaveValue("红围巾");
  await expect(form.getByLabel("存放位置")).toHaveValue("书房");
  await expect(form.getByLabel("购买日期")).toHaveValue("2025-10-11");
  await expect(form.getByLabel("标签")).toHaveValue("新标签");
  await expect(form.getByLabel("子类")).toHaveValue("上衣");
  await expect(form.getByRole("img", { name: "照片预览" })).toBeVisible();
  expect(await writes(page)).toEqual([]);
  await button(form, "保存修改").click();
  await expect(detail.getByText("红围巾")).toBeVisible();
  await expect(detail.getByText("书房")).toBeVisible();
  expect(await writes(page)).toEqual(["edit"]);
});

test("换位置时出现同步冲突，核对两个已保存版本后能继续原草稿", async ({
  page,
}) => {
  await mount(page, { paired: true });
  await button(page, scarf).click();
  const detail = dialog(page, "物品详情");
  const move = dialog(page, "换位置");
  await button(detail, "换位置").click();
  await move.getByLabel("新位置").fill("玄关 / 挂架");
  await update(
    page,
    { name: "新名称", tags: ["羊毛 围巾"], photo_hash: "" },
    true,
  );
  await expect(button(move, "保存位置")).toBeDisabled();
  await button(move, "核对修改").click();
  const compare = dialog(page, "核对修改");
  await button(compare, "使用主机版").click();
  await button(compare, "确认选择").click();
  await expect(move.getByLabel("新位置")).toHaveValue("玄关 / 挂架");
  await button(move, "核对新版本").click();
  const review = dialog(page, "核对新版本");
  await update(page, { purchased_on: "2026-03-02" });
  await expect(button(review, "保留草稿继续编辑")).toBeDisabled();
  await button(review, "返回草稿").click();
  await button(move, "核对新版本").click();
  await button(review, "保留草稿继续编辑").click();
  await expect(move.getByText("新名称")).toBeVisible();
  await button(move, "保存位置").click();
  await expect(detail.getByText("玄关 / 挂架")).toBeVisible();
  await expect(detail.getByText("2026-03-02")).toBeVisible();
  await expect(detail.locator(".tags span")).toHaveText(["羊毛 围巾"]);
  await expect(detail.getByRole("img")).toHaveCount(0);
  expect(await writes(page)).toEqual(["resolveConflict", "edit"]);
});

test("搭配中的衣物不可直接改出衣橱，主机版已移出时提供替换指引", async ({
  page,
}) => {
  await mount(page, { paired: true });
  await button(page, scarf).click();
  await button(page, "用它搭配").click();
  await button(dialog(page, "新建搭配"), "蓝色牛仔裤").click();
  await page.getByLabel("搭配名称").fill("上班");
  await button(page, "保存搭配").click();
  await button(page, scarf).click();
  const detail = dialog(page, "物品详情");
  await button(detail, "编辑").click();
  const form = dialog(page, "编辑物品");
  await form
    .getByRole("combobox", { name: "分类", exact: true })
    .selectOption("家具家纺");
  await form.getByLabel("子类").selectOption("床品");
  await expect(form.getByRole("alert")).toContainText("上班");
  await expect(button(form, "保存修改")).toBeDisabled();
  await button(form, "取消").click();
  await button(page, "放弃修改").click();
  await update(page, { category: "家具家纺", subcategory: "床品" }, true);
  await button(detail, "核对修改").click();
  const compare = dialog(page, "核对修改");
  await expect(compare.getByText(/移出衣橱/)).toBeVisible();
  await button(compare, "使用主机版").click();
  await button(compare, "确认选择").click();
  await expect(detail.getByText(/已移出衣橱/)).toBeVisible();
  await button(detail, "上班").click();
  await expect(dialog(page, "编辑搭配")).toBeVisible();
  expect(await writes(page)).toEqual(["resolveConflict"]);
});

test.describe("窄屏 320px", () => {
  test.use({ viewport: { width: 320, height: 568 } });

  test("新增可继续编辑同一条，拍照后换到已有位置，再清空位置", async ({
    page,
  }) => {
    await mount(page, { offer: "testflight" });
    await button(page, "新增").click();
    const add = dialog(page, "新增物品");
    // Keep the form contract used by the isolated iOS RunnerTests.
    await expect(add.locator("#new-item input[required]")).toBeVisible();
    await expect(
      add.locator("#new-item input[list=known-places]"),
    ).toBeVisible();
    await expect(button(add, "保存物品")).toHaveAttribute("form", "new-item");
    await add.getByLabel("物品名称").fill("帽子");
    await add
      .getByRole("combobox", { name: "分类", exact: true })
      .selectOption("衣橱");
    await add.getByLabel("子类").selectOption("帽子");
    await add.getByLabel("存放位置").fill("主卧 / 衣柜 / 挂衣区 / 右侧");
    await button(add, "保存物品").click();
    await fits(page);
    await button(page, "继续编辑").click();
    const form = dialog(page, "编辑物品");
    await expect(form.getByLabel("物品名称")).toHaveValue("帽子");
    await button(form, "拍照").click();
    await fits(page);
    await button(form, "保存修改").click();
    const detail = dialog(page, "物品详情");
    await expect(detail.getByRole("img")).toBeVisible();
    await button(detail, "换位置").click();
    const move = dialog(page, "换位置");
    await expect(move.getByText(/原位置 · 主卧/)).toBeVisible();
    await expect(button(move, "保存位置")).toBeDisabled();
    await expect(move.locator(".move-choices button").first()).toHaveText(
      "主卧 / 衣柜 / 挂衣区",
    );
    await fits(page);
    await button(move, shelf).click();
    await button(move, "保存位置").click();
    await expect(detail.getByText(shelf)).toBeVisible();
    await button(detail, "换位置").click();
    await button(move, "清空位置").click();
    await button(move, "保存位置").click();
    await expect(detail.getByText("未设位置")).toBeVisible();
    await expect(detail.getByText("衣橱 / 帽子")).toBeVisible();
    await expect(detail.getByRole("img")).toBeVisible();
    await fits(page);
    expect(await writes(page)).toEqual(["add", "edit", "edit", "edit"]);
  });

  test("冲突项不会误报已同步，能对照两张照片，主机再变需重选，再保留本机版", async ({
    page,
  }) => {
    await mount(page, { paired: true });
    await update(
      page,
      { location: "书房 / 收纳箱", photo_hash: "e".repeat(64) },
      true,
    );
    await expect(button(page, scarf).getByText("需核对")).toBeVisible();
    await button(page, "全部物品").click();
    await button(page, "筛选").click();
    const status = page.getByLabel("同步状态");
    await status.selectOption({ label: "已同步" });
    await expect(button(page, scarf)).toHaveCount(0);
    await status.selectOption({ label: "需核对" });
    await expect(button(page, scarf)).toBeVisible();
    await expect(button(page, "鲜牛奶")).toHaveCount(0);
    await button(page, "家庭主机").click();
    const host = dialog(page, "家庭主机");
    await expect(host.getByText("需核对 · 1 条")).toBeVisible();
    await host.getByRole("button", { name: /格纹羊毛围巾/ }).click();
    const detail = dialog(page, "物品详情");
    await expect(button(detail, "编辑")).toBeDisabled();
    await expect(button(detail, "换位置")).toBeDisabled();
    await button(detail, "核对修改").click();
    const compare = dialog(page, "核对修改");
    await expect(compare.getByText(shelf)).toBeVisible();
    await expect(compare.getByText("书房 / 收纳箱")).toBeVisible();
    const images = compare.getByRole("img");
    await expect(images).toHaveCount(2);
    expect(await images.first().getAttribute("src")).not.toBe(
      await images.last().getAttribute("src"),
    );
    await expect(button(compare, "确认选择")).toBeDisabled();
    await fits(page);
    await button(compare, "使用主机版").click();
    await update(page, { location: "新柜子", photo_hash: "" }, true);
    await expect(compare.getByRole("alert")).toContainText("重新核对");
    await expect(button(compare, "确认选择")).toBeDisabled();
    await expect(compare.getByText("无照片")).toBeVisible();
    await button(compare, "保留本机版").click();
    await button(compare, "确认选择").click();
    await expect(detail.getByText(shelf)).toBeVisible();
    await expect(detail.getByText("待同步")).toBeVisible();
    await expect(button(detail, "编辑")).toBeEnabled();
    expect(await writes(page)).toEqual(["resolveConflict"]);
  });
});
