# 家有 0.4.0 · TypeScript 客户端

[主应用入口](../apps/web/src/main.tsx) · [版本发布](updates.md) · [同步协议](../contracts/sync-v1.md)

## 代码位置

| 开发内容 | 从这里开始 |
| --- | --- |
| 三端页面、导航、状态、弹窗 | [main.tsx](../apps/web/src/main.tsx)、[common.tsx](../apps/web/src/common.tsx) |
| 分类定义、日期和标签、物品校验、位置分组、本地问答 | [inventory](../apps/web/src/inventory) |
| 问答和追问、筛选、详情、新增 | [Ask](../apps/web/src/Ask.tsx)、[Browse](../apps/web/src/Browse.tsx)、[Items](../apps/web/src/Items.tsx) |
| 搭配与排列、家庭主机、升级交互 | [Outfits](../apps/web/src/Outfits.tsx)、[Connection](../apps/web/src/Connection.tsx)、[Updates](../apps/web/src/Updates.tsx) |
| 客户端与本机服务之间的请求、消息和状态 | [TypeScript 定义](../apps/web/src/bridge.ts)、[本机分发](../apps/client/lib/bridge.dart) |
| SQLite、图片、同步、操作队列、凭据和安装 | [Dart 本机服务](../apps/client/lib)、[Windows 更新器](../apps/updater)、[Mac 安装器](../packaging/macos) |
| WebKit 和 WebView2 原生视图 | [Apple](../apps/client/apple/InventoryWebView.swift)、[Windows](../apps/client/windows/runner/web_host.cpp) |
| Windows 家庭服务器 | [原有的 Go 服务](../apps/hub) |
| 编译、测试、签名发布 | [构建](../apps/web/build.ts)、[验证](../scripts/verify.ts)、[发布](../scripts/release_client.ts) |

主应用采用 TypeScript 严格模式和 React。安装包包含一份编译好的离线文档。WebKit 和 WebView2 直接在内存中载入，没有前端监听端口，也不需要从网络读取页面、字体或脚本。应用启动后向本机服务请求库存快照。收到快照并完成首次渲染后，才发送就绪通知。原图通过摘要按需读取，照片选择返回预览和本次选择的临时编号。用户通过界面录入的配对码和授权信息只用于发起对应操作，界面不能取回已保存的凭据。0.4.0 的问答使用本地匹配规则。0.5.0 提供[设备设置和可选问题理解](settings.md)，本机服务按需调用用户选择的模型，库存匹配和结果渲染仍在本机完成。

0.4.0 继续使用旧版应用标识、家庭绑定、系统凭据和 `household-v1` 数据目录。无需导出或转换库存。位置、标签、购买日期、照片、待同步队列和本机搭配沿用原表。搭配仍仅存本机。不同设备的库存通过原来的 v1 服务同步。无需重装主机或新建数据库。

## 调试和构建

开发需要 Node.js 22.19 或同系列更新版本。安装发行包的用户不需要 Node、Flutter、Git 或 Go。以下命令从仓库根目录执行。

```sh
npm --prefix apps/web ci
npm --prefix apps/web run build
npm --prefix apps/web test
node --experimental-strip-types scripts/verify.ts --web-only
```

如需跑带界面的回归，先安装 Playwright 对应的 Chromium，再加 `--e2e`。

```sh
(cd apps/web && npx playwright install chromium)
node --experimental-strip-types scripts/verify.ts --web-only --e2e
```

编译输出 `apps/client/assets/jiayou.html`，只供原生宿主加载。请不要把该文件提交到 Git。独立浏览器没有原生桥。Playwright 的模拟宿主只存于 [e2e](../apps/web/e2e)，通过两个平台的消息协议运行编译后的页面，测试数据不会打入发行包。

完整验收还要配置 Python 3、Go 1.24 或以上、Flutter 3.50.4。执行 `node --experimental-strip-types scripts/verify.ts --e2e` 或等效的 `python3 -B scripts/verify.py --e2e`。安装包构建见 [Mac](macos-handoff.md) 和 [Windows](windows-handoff.md)。直接运行 `flutter` 或打开 Xcode 前应先执行上述前端构建命令。iPhone 使用同一应用入口，需完整 Xcode 和签名，0.4.0 仅发布桌面版。

## 旧版升级验收

从正式 Release 下载 v0.4.0 和 v0.5.0 两个版本的附件，分开放在 `dist/v0.4.0`、`dist/v0.5.0`。保留本地 v0.4.0 标签。以下命令只对测试副本运行。可另加 `--from=v0.3.0` 检查更早版本。

```sh
node --experimental-strip-types scripts/check_mac_upgrade.ts
node --experimental-strip-types scripts/check_windows_upgrade.ts
```

- Mac 先用旧版公钥检查发行签名，再为独立沙盒重新签署测试副本。测试使用旧 Sparkle 安装逻辑更新至 0.5.0，原路径重启后通过真实 Flutter 引擎和 WKWebView 确认新版能显示旧库里的待上传物品及位置。测试框架使用隔离标识，不读取家庭钥匙串。
- Windows 兼容性测试提取旧版 Go 安装器源码，在临时目录用两份真实发行包复验签名、重复安装拦截、更新、启动失败回滚及重启回调。另由 Windows CI 实际启动打包后的应用，要求 WebView2 载入 TypeScript 主界面并读到原生库存快照。
- 设计原型保留在 [prototype](../prototype)。可直接打开 [index.html](../prototype/index.html)，或运行 `node prototype/build.mjs` 重新生成与旧版相同的离线 `家有.html`。
