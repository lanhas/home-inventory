import { expect, test, type Page } from "@playwright/test";
import { calls, mount } from "./harness";

const button = (page: Page, name: string) =>
  page.getByRole("button", { name, exact: true });
const installed = async (page: Page) =>
  (await calls(page)).filter((method) => method === "install").length;

test("首次访问只读授权、替换和清除，授权内容不回显", async ({ page }) => {
  await mount(page, { empty: true });
  await button(page, "检查更新").click();
  const input = page.getByLabel("GitHub 只读令牌");
  await expect(input).toHaveAttribute("type", "password");
  await expect(button(page, "保存并检查更新")).toBeDisabled();
  await input.fill("local-test-only");
  await button(page, "保存并检查更新").click();
  await expect(page.getByText("发现新版本 0.4.1")).toBeVisible();
  await expect(page.locator("body")).not.toContainText("local-test-only");
  await button(page, "管理更新授权").click();
  await expect(input).toHaveValue("");
  await button(page, "移除本机更新授权").click();
  await expect(button(page, "移除本机更新授权")).toHaveCount(0);
  await button(page, "关闭").click();
  await button(page, "检查更新").click();
  await expect(input).toBeVisible();
  expect(await installed(page)).toBe(0);
});

for (const windows of [false, true]) {
  test(
    (windows ? "Windows" : "Mac") + " 下载校验和安装必须分开确认",
    async ({ page }) => {
      await mount(page, { windows, offer: "available", paired: true });
      await button(page, "检查更新").click();
      await expect(page.getByText("改善物品查找与照片预览")).toBeVisible();
      await expect(page.getByText(/新版本 0.4.1 · 12.0 MB/)).toBeVisible();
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

test("窄屏 iPhone 仅跳 TestFlight，不下载桌面安装包", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 568 });
  await mount(page, { offer: "testflight" });
  await button(page, "检查更新").click();
  await button(page, "前往 TestFlight 更新").click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  expect(await installed(page)).toBe(1);
  expect(await calls(page)).not.toContain("download");
});
