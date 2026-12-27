import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "./e2e",
  outputDir: "./test-results",
  use: {
    browserName: "chromium",
    viewport: { width: 1160, height: 780 },
    locale: "zh-CN",
  },
  workers: 2,
  timeout: 15000,
  expect: { timeout: 4000 },
});
