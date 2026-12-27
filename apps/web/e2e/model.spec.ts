import { expect, test, type Locator, type Page } from "@playwright/test";
import { calls, mount } from "./harness";

const baseUrl = "https://model.example.test/v1";

function button(parent: Page | Locator, name: string) {
  return parent.getByRole("button", { name, exact: true });
}

async function openModel(page: Page) {
  await button(page, "设置").click();
  await button(page, "问答模型").click();
  return page.getByRole("dialog", { name: "问答模型" });
}

async function configure(page: Page) {
  const form = await openModel(page);
  const enabled = form.getByRole("switch", { name: "启用 AI 理解" });
  await expect(enabled).not.toBeChecked();
  await form.getByLabel("基础地址").fill(baseUrl);
  await form.getByLabel("模型名称").fill("test-model");
  await enabled.click();
  return form;
}

async function save(page: Page, form: Locator) {
  await button(form, "保存").click();
  await expect(form).toHaveCount(0);
  await button(page, "返回").click();
}

async function fits(page: Page) {
  expect(
    await page.evaluate(() =>
      Array.from(
        document.querySelectorAll<HTMLElement>(
          "[role=dialog], .dialog-content, .dialog footer, .ask-form, .ask-actions",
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

test("模型默认关闭，隐藏最近新增仍可问答，测试连接不保存配置或问题", async ({
  page,
}) => {
  await mount(page, { preferences: { showRecent: false } });
  const main = page.getByRole("main");
  await expect(main.getByText("想找家里的什么？")).toBeVisible();
  await expect(main.getByText("最近新增")).toHaveCount(0);
  await expect(button(main, "AI 理解")).toHaveCount(0);
  await button(main, "我的围巾放哪了？").click();
  await expect(main.getByRole("status")).toContainText("主卧");
  expect(await calls(page)).not.toContain("modelSettings");
  const form = await configure(page);
  await form.getByLabel("API Key").fill("fixture-value");
  await expect(form.getByLabel("API Key")).toHaveAttribute("type", "password");
  await button(form, "测试连接").click();
  await expect(form.getByRole("status")).toContainText("连接成功");
  await button(form, "关闭").click();
  await button(page, "问答模型").click();
  await expect(form.getByLabel("基础地址")).toHaveValue("");
  await expect(form.getByLabel("API Key")).toHaveValue("");
  await button(form, "关闭").click();
  await button(page, "返回").click();
  await expect(main.getByRole("status")).toContainText("主卧");
  await expect(button(main, "AI 理解")).toHaveCount(0);
  expect(
    (await calls(page)).filter((m) =>
      ["testModel", "saveModel", "interpretQuestion"].includes(m),
    ),
  ).toEqual(["testModel"]);
});

test("同一地址留空可以保留或移除密钥，换址不沿用，清除配置需再次确认", async ({
  page,
}) => {
  await mount(page, { windows: true });
  const form = await configure(page);
  const key = form.getByLabel("API Key");
  await key.fill("fixture-only-key");
  await save(page, form);
  await expect(page.getByText(/仅点「AI 理解」/)).toContainText(
    "https://model.example.test",
  );
  await openModel(page);
  await expect(form.getByText("fixture-only-key")).toHaveCount(0);
  await expect(key).toHaveValue("");
  await expect(key).toHaveAttribute("placeholder", /保留/);
  await form.getByLabel("模型名称").fill("another-model");
  await save(page, form);
  await openModel(page);
  await expect(key).toHaveAttribute("placeholder", /保留/);
  await button(form, "移除已存密钥").click();
  await expect(form.getByText(/保存后将移除/)).toBeVisible();
  await save(page, form);
  await openModel(page);
  await expect(key).toHaveAttribute("placeholder", /可选/);
  await key.fill("fixture-only-key");
  await save(page, form);
  await openModel(page);
  await key.fill("typed-only");
  await form.getByLabel("基础地址").fill("https://new.example.test/v1");
  await expect(key).toHaveValue("");
  await expect(form.getByText(/原密钥不会沿用/)).toBeVisible();
  await save(page, form);
  await expect(page.getByText(/仅点「AI 理解」/)).toContainText(
    "https://new.example.test",
  );
  await openModel(page);
  await expect(key).toHaveAttribute("placeholder", /可选/);
  await button(form, "清除配置").click();
  const confirm = page.getByRole("dialog", { name: "清除模型配置？" });
  await button(confirm, "取消").click();
  await expect(form.getByLabel("模型名称")).toHaveValue("another-model");
  expect(await calls(page)).not.toContain("clearModel");
  await button(form, "清除配置").click();
  await button(confirm, "确认清除").click();
  await button(page, "返回").click();
  await expect(button(page, "AI 理解")).toHaveCount(0);
  expect((await calls(page)).filter((m) => m === "clearModel")).toHaveLength(1);
  expect(await calls(page)).not.toContain("interpretQuestion");
});

test("地址、模型名和 API Key 在本机校验，局域网 HTTP 只接受无密钥设置", async ({
  page,
}) => {
  await mount(page);
  const form = await openModel(page);
  const url = form.getByLabel("基础地址");
  const testButton = button(form, "测试连接");
  const error = form.getByRole("alert");
  await button(form, "保存").click();
  await expect(error).toContainText("基础地址");
  await url.fill("http://model.example.test/v1");
  await testButton.click();
  await expect(error).toContainText("HTTPS");
  await url.fill("https://model.example.test/v1?test=1");
  await testButton.click();
  await expect(error).toContainText("查询参数");
  await url.fill("http://192.168.1.2:9000/v1/chat/completions/");
  await testButton.click();
  await expect(error).toContainText("模型名称");
  await form.getByLabel("模型名称").fill("fixture-model");
  await form.getByLabel("API Key").fill("test-value");
  await testButton.click();
  await expect(error).toContainText("HTTPS");
  expect(await calls(page)).not.toContain("testModel");
  await form.getByLabel("API Key").fill("");
  await testButton.click();
  await expect(form.getByRole("status")).toContainText("连接成功");
  await save(page, form);
  await expect(button(page, "AI 理解")).toHaveCount(0);
  await openModel(page);
  await expect(url).toHaveValue("http://192.168.1.2:9000/v1");
});

test("只主动发送当次问题，回答、追问和回车都使用本机记录", async ({ page }) => {
  await mount(page);
  await save(page, await configure(page));
  const main = page.getByRole("main");
  const input = main.getByRole("textbox", { name: "问一问" });
  const ai = button(main, "AI 理解");
  const status = main.getByRole("status");
  await expect(ai).toBeDisabled();
  await input.fill("牛奶");
  await input.press("Enter");
  await expect(status).toContainText("厨房 / 冰箱");
  await input.fill("衣橱");
  await button(main, "查找").click();
  await expect(status).toContainText("3 条");
  expect(await calls(page)).not.toContain("interpretQuestion");
  await page.evaluate(() => {
    const port = window.webkit!.messageHandlers!.jiayou!;
    const post = port.postMessage.bind(port);
    port.postMessage = (message) => {
      const request = JSON.parse(message);
      if (request.method === "interpretQuestion") {
        document.documentElement.dataset.modelArgs = JSON.stringify(
          request.args,
        );
      }
      post(message);
    };
  });
  await input.fill("冬天戴在脖子上的那条在哪里？");
  await ai.click();
  await expect(main.locator(".ask-bubble")).toHaveText(
    "冬天戴在脖子上的那条在哪里？",
  );
  await expect(status).toContainText("AI 理解 · 本机记录");
  await expect(status).toContainText("主卧 / 衣柜 / 上层收纳盒");
  expect(
    await page.evaluate(() =>
      JSON.parse(document.documentElement.dataset.modelArgs!),
    ),
  ).toEqual({ question: "冬天戴在脖子上的那条在哪里？" });
  await button(main, "什么时候买的？").click();
  await expect(status).toContainText("2025-11-18");
  await button(main, "上一问").click();
  await expect(status).toContainText("AI 理解 · 本机记录");
  await button(main, "下一问").click();
  await expect(status).toContainText("2025-11-18");
  expect(
    (await calls(page)).filter((m) => m === "interpretQuestion"),
  ).toHaveLength(1);
});

test("模型不可用时保留原输入并按原问题查找，连接测试失败不自动保存", async ({
  page,
}) => {
  await mount(page, { modelFail: true });
  const form = await configure(page);
  await button(form, "测试连接").click();
  await expect(form.getByRole("alert")).toContainText("无法连接");
  expect(await calls(page)).not.toContain("saveModel");
  await save(page, form);
  const main = page.getByRole("main");
  await main.getByRole("textbox").fill("鲜牛奶");
  await button(main, "AI 理解").click();
  await expect(main.locator(".ask-bubble")).toHaveText("鲜牛奶");
  await expect(main.getByRole("status")).toContainText("按原问题查找本机记录");
  await expect(main.getByRole("status")).toContainText("厨房 / 冰箱");
});

test("窄屏可配置，模型词无结果回到原问题，过期响应保留新输入", async ({
  page,
}) => {
  await page.setViewportSize({ width: 320, height: 568 });
  await mount(page, { offer: "testflight" });
  const form = await configure(page);
  await fits(page);
  await save(page, form);
  const main = page.getByRole("main");
  const input = main.getByRole("textbox", { name: "问一问" });
  await page.evaluate(() =>
    window.__testRemoteUpdate("scarf", {
      name: "羊毛方巾",
      subcategory: "首饰配件",
    }),
  );
  await input.fill("牛奶");
  await button(main, "AI 理解").click();
  await expect(main.getByRole("status")).toContainText("AI 检索词未匹配");
  await expect(main.getByRole("status")).toContainText("厨房 / 冰箱");
  await fits(page);
  await page.evaluate(() => {
    const port = window.webkit!.messageHandlers!.jiayou!;
    const post = port.postMessage.bind(port);
    port.postMessage = (message) => {
      if (JSON.parse(message).method === "interpretQuestion") {
        window.addEventListener("release-test-reply", () => post(message), {
          once: true,
        });
      } else post(message);
    };
  });
  await input.fill("蓝色牛仔裤");
  await button(main, "AI 理解").click();
  await expect(button(main, "理解中…")).toBeDisabled();
  await input.fill("新输入不应丢失");
  await page.evaluate(() =>
    window.dispatchEvent(new Event("release-test-reply")),
  );
  await expect
    .poll(
      async () =>
        (await calls(page)).filter((m) => m === "interpretQuestion").length,
    )
    .toBe(2);
  await expect(input).toHaveValue("新输入不应丢失");
  await expect(main.locator(".ask-bubble")).toHaveText("牛奶");
  await fits(page);
});

test("演示版不接受密钥或调用模型服务", async ({ page }) => {
  await mount(page);
  await expect(button(page, "设置")).toBeVisible();
  await page.evaluate(() => {
    const receive = window.__jiayouReceive!;
    window.__jiayouReceive = (message) => {
      const data = JSON.parse(message);
      if (data.type === "state") data.state.version = "演示版";
      receive(JSON.stringify(data));
    };
    window.__testRemoteUpdate("scarf", {});
  });
  const form = await openModel(page);
  await expect(
    form.getByText("离线演示不保存密钥，也不会连接模型服务。"),
  ).toBeVisible();
  await expect(form.getByLabel("API Key")).toBeDisabled();
  await expect(button(form, "测试连接")).toBeDisabled();
  await expect(button(form, "保存")).toBeDisabled();
  await button(form, "关闭").click();
  expect(
    (await calls(page)).filter((m) =>
      ["testModel", "saveModel", "interpretQuestion"].includes(m),
    ),
  ).toEqual([]);
});

test("读不到模型配置时可以重试或经确认清除", async ({ page }) => {
  await mount(page);
  await page.evaluate(() => {
    const port = window.webkit!.messageHandlers!.jiayou!;
    const post = port.postMessage.bind(port);
    port.postMessage = (message) => {
      const request = JSON.parse(message);
      if (request.method === "modelSettings") {
        window.__jiayouReceive!(
          JSON.stringify({
            type: "reply",
            id: request.id,
            error: "配置无法读取",
          }),
        );
      } else post(message);
    };
  });
  const form = await openModel(page);
  await expect(form.getByRole("alert")).toContainText("配置无法读取");
  await button(form, "重新读取").click();
  await button(form, "清除配置").click();
  const confirm = page.getByRole("dialog", { name: "清除模型配置？" });
  await button(confirm, "取消").click();
  await expect(form.getByRole("alert")).toContainText("配置无法读取");
  expect(await calls(page)).not.toContain("clearModel");
  await button(form, "清除配置").click();
  await button(confirm, "确认清除").click();
  await expect(confirm).toHaveCount(0);
  expect((await calls(page)).filter((m) => m === "clearModel")).toHaveLength(1);
});
