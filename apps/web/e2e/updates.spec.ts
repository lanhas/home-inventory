import { expect, test, type Page } from "@playwright/test";
import { calls, mount } from "./harness";

const button = (page: Page, name: string) =>
  page.getByRole("button", { name, exact: true });
const installed = async (page: Page) =>
  (await calls(page)).filter((method) => method === "install").length;

test("首次检查直接匿名获取公开版本，无授权输入", async ({ page }) => {
  await mount(page, { empty: true });
  await button(page, "检查更新").click();
  const dialog = page.getByRole("dialog");
  await expect(dialog.getByText("发现新版本 0.5.1")).toBeVisible();
  await expect(dialog.getByText("匿名访问 GitHub 公开版本")).toBeVisible();
  await expect(dialog.locator("input")).toHaveCount(0);
  expect(await calls(page)).toEqual(["snapshot", "checkUpdate"]);
  await button(page, "旧版更新授权").click();
  await expect(page.getByRole("dialog").getByRole("status")).toContainText(
    "没有保存",
  );
  await expect(button(page, "移除旧授权")).toHaveCount(0);
  await button(page, "返回").click();
  await button(page, "关闭").click();
  expect(await calls(page)).not.toContain("saveAccess");
  expect(await installed(page)).toBe(0);
});

test("匿名检查不读写旧版授权，用户主动移除后仍可安装已校验的包", async ({
  page,
}) => {
  await mount(page, { empty: true, legacyAccess: true, windows: true });
  await button(page, "检查更新").click();
  await button(page, "下载更新").click();
  await expect(button(page, "安装并重启")).toBeVisible();
  expect(await calls(page)).toEqual(["snapshot", "checkUpdate", "download"]);
  await button(page, "旧版更新授权").click();
  await expect(page.getByRole("dialog").locator("input")).toHaveCount(0);
  await expect(button(page, "移除旧授权")).toBeVisible();
  await button(page, "返回").click();
  expect(await calls(page)).not.toContain("saveAccess");
  await button(page, "旧版更新授权").click();
  await button(page, "移除旧授权").click();
  await expect(button(page, "移除旧授权")).toHaveCount(0);
  await button(page, "返回").click();
  await button(page, "安装并重启").click();
  expect(await installed(page)).toBe(1);
  expect((await calls(page)).filter((m) => m === "saveAccess")).toHaveLength(1);
});

for (const windows of [false, true]) {
  test(
    (windows ? "Windows" : "Mac") + " 下载校验和安装必须分开确认",
    async ({ page }) => {
      await mount(page, { windows, offer: "available", paired: true });
      await button(page, "检查更新").click();
      await expect(page.getByText("改善物品查找与照片预览")).toBeVisible();
      await expect(page.getByText(/新版本 0.5.1 · 12.0 MB/)).toBeVisible();
      expect(await calls(page)).not.toContain("download");
      await button(page, "下载更新").click();
      await expect(
        page.getByRole("progressbar", { name: "下载进度" }),
      ).toBeVisible();
      await expect(button(page, "安装并重启")).toBeVisible();
      expect(await installed(page)).toBe(0);
      await button(page, "安装并重启").click();
      await expect(page.getByRole("dialog")).toHaveCount(0);
      expect(await installed(page)).toBe(1);
      expect((await calls(page)).slice(-3)).toEqual([
        "checkUpdate",
        "download",
        "install",
      ]);
    },
  );
}

test("取消和稍后再说均释放下载，重开后重新检查", async ({ page }) => {
  await mount(page, { offer: "available", windows: true });
  await button(page, "检查更新").click();
  await button(page, "下载更新").click();
  await button(page, "取消下载").click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await button(page, "检查更新").click();
  await button(page, "下载更新").click();
  await expect(button(page, "安装并重启")).toBeVisible();
  await button(page, "稍后再说").click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  expect((await calls(page)).filter((m) => m === "cancelUpdate")).toHaveLength(
    2,
  );
  expect(await installed(page)).toBe(0);
});

test("签名失败后不可下载，允许重试", async ({ page }) => {
  await mount(page, { offer: "failed" });
  await button(page, "检查更新").click();
  await expect(page.getByRole("alert")).toContainText("更新签名验证失败");
  await expect(button(page, "下载更新")).toHaveCount(0);
  await button(page, "重新检查").click();
  await expect(page.getByRole("alert")).toBeVisible();
  expect((await calls(page)).filter((m) => m === "checkUpdate")).toHaveLength(
    2,
  );
  expect(await calls(page)).not.toContain("download");
  expect(await installed(page)).toBe(0);
});

test("macOS 原生菜单事件可检查当前版本，不替换正在输入的草稿", async ({
  page,
}) => {
  await mount(page, { offer: "current" });
  const menu = () =>
    page.evaluate(() =>
      window.__jiayouReceive?.(JSON.stringify({ type: "updates" })),
    );
  await button(page, "新增物品").first().click();
  const field = page.getByLabel("物品名称");
  await field.fill("要保存的内容");
  await menu();
  await expect(field).toHaveValue("要保存的内容");
  await button(page, "关闭").click();
  await menu();
  await expect(page.getByText("已是最新版本")).toBeVisible();
  expect(await calls(page)).not.toContain("download");
});

test("个人安装打开和关闭只显示本机版本与 Mac 续签步骤，无需授权或联网", async ({
  page,
}) => {
  await page.setViewportSize({ width: 320, height: 568 });
  await mount(page, { empty: true, personalInstall: true });
  await button(page, "检查更新").click();
  const dialog = page.getByRole("dialog", { name: "更新与续签" });
  await expect(dialog).toContainText("当前版本 0.5.0 · 构建 5");
  await expect(dialog).toContainText("先同步");
  await expect(dialog).toContainText("解锁 iPhone");
  await expect(dialog).toContainText("安装或更新家有.command");
  await expect(dialog).toContainText("7 天到期");
  await expect(dialog).toContainText("请勿卸载");
  await expect(dialog.getByRole("listitem")).toHaveCount(3);
  await expect(dialog.locator("input")).toHaveCount(0);
  await expect(button(page, "在本机检查版本")).toBeInViewport();
  expect(await dialog.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(
    true,
  );
  await button(page, "关闭").click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  expect(await calls(page)).toEqual(["snapshot"]);
});

test("个人安装可主动查版本，未提供商店链接时显示 Mac 更新说明", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await mount(page, {
    empty: true,
    personalInstall: true,
    offer: "available",
    legacyAccess: true,
  });
  await button(page, "检查更新").click();
  await button(page, "在本机检查版本").click();
  await expect(page.getByRole("dialog").locator("input")).toHaveCount(0);
  await expect(page.getByText("发现新版本 0.5.1")).toBeVisible();
  await expect(page.getByText("改善物品查找与照片预览")).toBeVisible();
  await expect(page.getByText("通过 Mac 更新或续签")).toBeVisible();
  await expect(button(page, "下载更新")).toHaveCount(0);
  await expect(button(page, "安装并重启")).toHaveCount(0);
  await expect(page.getByRole("button", { name: /前往.*更新/ })).toHaveCount(0);
  expect(await calls(page)).toEqual(["snapshot", "checkUpdate"]);
  await button(page, "关闭").click();
  const before = await calls(page);
  await button(page, "检查更新").click();
  await expect(page.getByText("更新与续签", { exact: true })).toBeVisible();
  expect(await calls(page)).toEqual(before);
  expect(before.filter((method) => method === "checkUpdate")).toHaveLength(1);
  expect(before).not.toContain("download");
  expect(before).not.toContain("install");
});

test("个人安装即使收到商店渠道也只在 Mac 更新", async ({ page }) => {
  await mount(page, {
    empty: true,
    personalInstall: true,
    offer: "testflight",
  });
  await button(page, "检查更新").click();
  expect(await calls(page)).toEqual(["snapshot"]);
  await button(page, "在本机检查版本").click();
  await expect(page.getByText("发现新版本 0.5.1")).toBeVisible();
  await expect(page.getByText("通过 Mac 更新或续签")).toBeVisible();
  await expect(button(page, "前往 TestFlight 更新")).toHaveCount(0);
  await expect(button(page, "下载更新")).toHaveCount(0);
  expect(await installed(page)).toBe(0);
  expect(await calls(page)).not.toContain("download");
});

for (const [offer, name] of [
  ["testflight", "TestFlight"],
  ["appstore", "App Store"],
] as const) {
  test(`商店版 iPhone 仅跳 ${name}，不下载桌面安装包`, async ({ page }) => {
    await page.setViewportSize({ width: 320, height: 568 });
    await mount(page, { offer });
    await button(page, "检查更新").click();
    await button(page, `前往 ${name} 更新`).click();
    await expect(page.getByRole("dialog")).toHaveCount(0);
    expect(await installed(page)).toBe(1);
    expect(await calls(page)).not.toContain("download");
  });
}
