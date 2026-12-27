import { expect, test, type Page } from "@playwright/test";
import { calls, mount } from "./harness";

function button(page: Page, name: string) {
  return page.getByRole("button", { name, exact: true });
}
function select(page: Page, name: string) {
  return page.getByRole("combobox", { name, exact: true });
}
function toggle(page: Page, name: string) {
  return page.getByRole("switch", { name, exact: true });
}

test("设置应用到本机首页和物品视图，返回保留原搜索，不改变库存", async ({
  page,
}) => {
  await mount(page, { windows: true, paired: true });
  const search = page.getByRole("textbox", { name: "问一问" });
  await search.fill("毛衣");
  await button(page, "设置").click();
  await expect(select(page, "启动时打开")).toHaveValue("ask");
  await select(page, "启动时打开").selectOption("items");
  await toggle(page, "首页显示最近新增").click();
  await button(page, "列表").click();
  await select(page, "默认排序").selectOption("name");
  await button(page, "返回").click();
  await expect(search).toHaveValue("毛衣");
  await expect(page.getByRole("heading", { name: "最近新增" })).toHaveCount(0);
  await button(page, "全部物品").click();
  await expect(page.locator(".inventory-list .item")).toHaveCount(4);
  await button(page, "筛选").click();
  await expect(select(page, "排序")).toHaveValue("name");
  await page.getByRole("searchbox", { name: "查找物品" }).fill("围巾");
  await button(page, "设置").click();
  await expect(select(page, "启动时打开")).toHaveValue("items");
  await button(page, "网格").click();
  await page.keyboard.press("Escape");
  await expect(page.locator(".inventory-list")).toHaveCount(0);
  await expect(page.locator("main .item")).toHaveCount(1);
  expect(
    (await calls(page)).filter((c) => c === "savePreferences"),
  ).toHaveLength(5);
  expect(await calls(page)).not.toContain("edit");
});

test("新增默认值仅在未指定时生效，编辑仍使用原值", async ({ page }) => {
  await mount(page, { paired: true });
  await button(page, "设置").click();
  await select(page, "新增默认分类").selectOption("日用清洁");
  await button(page, "新增默认位置").click();
  await button(page, "厨房 / 冰箱").click();
  await button(page, "保存").click();
  await button(page, "返回").click();
  await button(page, "新增物品").click();
  await expect(select(page, "分类")).toHaveValue("日用清洁");
  await expect(
    page
      .getByLabel("存放位置", { exact: true })
      .filter({ visible: true })
      .last(),
  ).toHaveValue("厨房 / 冰箱");
  await button(page, "关闭").click();
  await button(page, "衣橱").click();
  await button(page, "新增物品").click();
  await expect(select(page, "分类")).toHaveValue("衣橱");
  await button(page, "关闭").click();
  await button(page, "格纹羊毛围巾").click();
  await button(page, "编辑").click();
  await expect(select(page, "分类")).toHaveValue("衣橱");
  await expect(page.locator("#edit-item input[list]")).toHaveValue(
    "主卧 / 衣柜 / 上层收纳盒",
  );
  await button(page, "取消").click();
  await button(page, "关闭").click();
  await button(page, "存放位置").click();
  await button(page, "主卧 / 衣柜 / 下层").click();
  await button(page, "新增物品").click();
  await expect(page.locator("#new-item input[list]")).toHaveValue(
    "主卧 / 衣柜 / 下层",
  );
});

test("管理常用分类，取消无影响，保存后侧栏和目录采用同一顺序", async ({
  page,
}) => {
  await mount(page);
  await button(page, "设置").click();
  await button(page, "常用分类").click();
  await expect(button(page, "图书文娱")).toBeDisabled();
  await button(page, "取消常用衣橱").click();
  await button(page, "图书文娱").click();
  await button(page, "取消").click();
  await expect(button(page, "衣橱")).toBeVisible();
  await button(page, "常用分类").click();
  await button(page, "上移食品饮料").click();
  await button(page, "取消常用数码办公").click();
  await button(page, "图书文娱").click();
  await button(page, "保存").click();
  await expect(button(page, "图书文娱")).toBeVisible();
  await expect(button(page, "数码办公")).toHaveCount(0);
  await button(page, "全部分类").click();
  await expect(
    page.locator("main .directory button").first(),
  ).toHaveAccessibleName("食品饮料");
  await expect(page.locator("main .directory button")).toHaveCount(17);
});

test("启动偏好从首帧生效，家庭主机、手动同步、更新入口和恢复偏好", async ({
  page,
}) => {
  await mount(page, {
    paired: true,
    offer: "current",
    preferences: { startPage: "outfits", view: "list" },
  });
  await expect(page.getByRole("heading", { name: "我的搭配" })).toBeVisible();
  await button(page, "设置").click();
  await toggle(page, "自动同步").click();
  await expect(toggle(page, "自动同步")).not.toBeChecked();
  await button(page, "返回").click();
  await button(page, "新增物品").click();
  await expect(page.getByRole("dialog")).toContainText("需手动同步");
  await button(page, "关闭").click();
  await button(page, "设置").click();
  await button(page, "家庭主机").click();
  await button(page, "立即同步").click();
  await button(page, "关闭").click();
  await expect(toggle(page, "自动同步")).not.toBeChecked();
  await button(page, "本机数据").click();
  await expect(page.locator(".local-counts dd")).toHaveText([
    "4",
    "4",
    "0",
    "0",
    "0",
  ]);
  await button(page, "关闭").click();
  await button(page, "检查更新").click();
  await expect(page.getByRole("dialog")).toContainText("已是最新版本");
  await button(page, "关闭").click();
  await button(page, "恢复默认偏好").click();
  await expect(page.getByRole("dialog")).toContainText("开始上传");
  await button(page, "取消").click();
  await expect(toggle(page, "自动同步")).not.toBeChecked();
  await button(page, "恢复默认偏好").click();
  await button(page, "确认恢复").click();
  await expect(toggle(page, "自动同步")).toBeChecked();
  await expect(select(page, "启动时打开")).toHaveValue("ask");
  await expect(button(page, "网格")).toHaveAttribute("aria-pressed", "true");
  expect(await calls(page)).toContain("sync");
});

test("偏好保存出错时不切换显示状态，位置草稿可重试", async ({ page }) => {
  await mount(page, { preferencesFail: true });
  await button(page, "设置").click();
  await button(page, "列表").click();
  await expect(button(page, "网格")).toHaveAttribute("aria-pressed", "true");
  await expect(page.getByRole("alert")).toContainText("本机设置保存失败");
  await button(page, "新增默认位置").click();
  await page.getByRole("dialog").locator("input").fill("外厅");
  await button(page, "保存").click();
  await expect(page.getByRole("dialog").getByRole("alert")).toContainText(
    "本机设置保存失败",
  );
  await expect(page.getByRole("dialog").locator("input")).toHaveValue("外厅");
});

test("窄屏从设置或更多打开，保留个人安装说明，长位置不撑破页面", async ({
  page,
}) => {
  await page.setViewportSize({ width: 320, height: 568 });
  await mount(page, {
    personalInstall: true,
    preferences: { defaultLocation: "抽屉".repeat(240) },
  });
  await button(page, "更多").click();
  await page
    .getByRole("dialog", { name: "更多" })
    .getByRole("button", { name: "设置", exact: true })
    .click();
  await expect(page.getByRole("heading", { name: "设置" })).toBeVisible();
  expect(
    await page
      .locator(".pref-row")
      .evaluateAll((els) =>
        els.every((el) => el.scrollWidth <= el.clientWidth + 1),
      ),
  ).toBeTruthy();
  await button(page, "更新与续签").click();
  await expect(page.getByRole("dialog")).toContainText("通过 Mac 更新或续签");
  await button(page, "关闭").click();
  await button(page, "返回").click();
  await button(page, "设置").click();
  await button(page, "关于家有").click();
  await expect(page.getByRole("dialog")).toContainText("iPhone");
});
