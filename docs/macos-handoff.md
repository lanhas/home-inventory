# 家有 · Mac 原生客户端

0.4.0 开始，先安装 Node.js 22.19，并在仓库根目录执行 `npm --prefix apps/web ci`。独立构建脚本会编译 TypeScript 主应用，加载到系统 WKWebView。原有系统插件继续处理本机数据。

0.3.0 开始，独立发行包使用 Sparkle 2。首次构建需要下载固定版本的 Sparkle 发行档案，脚本会核对 SHA-256。CLT 构建会额外配置 Sparkle 的沙盒安装服务和仅在本机短暂使用的通信权限。详见[更新与发布](updates.md)。

2026-12-27 基于 Windows 主机部署提交 `aa2c53a` 联调。Mac 可通过家庭网络访问 Windows，已验证 Mac 的原生窗口和独立家庭的数据流程。0.2.0 增加[正式家庭的同步核对和本机搭配](phase-2.md)。

## 使用本机应用

在本次构建机器上，已从本地压缩包解出 `dist/家有.app`。首次打开显示空库和「尚未配对」。本地版面向 Apple Silicon，构建目标为 macOS 14.0 及以上，本次仅在当前开发 Mac 实测。使用本地临时签名，未以 Developer ID 签名或公证。Git 只跟踪 Mac 构建源文件，在其他 Mac 上建议从源代码重新构建。

1. 在 Mac 打开「家庭主机」，核对待传条数。首次配对会同步已有本机物品和照片，同一家庭的其他设备也能看到。当前版本没有换家庭、删除和撤销配对入口，不要用正式客户端配对临时主机。
2. 在已经部署主机的 Windows 电脑，用管理员 PowerShell 7 从仓库根目录运行下方命令。先核对家庭网卡地址，若 DHCP 地址变动，按 [Windows 运维说明](../packaging/windows/README.md) 处理。
3. 将本次一次性码私下转移到 Mac，粘贴在「家庭主机」面板并点「配对并同步」。每个码仅可使用一次，十分钟失效。不要将它写到 Git、聊天、截图或验收日志中。若 macOS 提示访问本地网络，需要用户允许。
4. Mac 显示已同步后退出重开，确认无需再次配对。Windows 客户端要查看共享物品也需独立配对，不能复用 Mac 的邀请码。在正式库录入确实要保留的物品，核对位置和照片。测试断线、重复写入或回滚应另用独立测试库。

```powershell
$lan = '192.168.1.140'
.\packaging\windows\test-hub.ps1 -LanIP $lan
.\packaging\windows\invite.ps1 -LanIP $lan
```

## Apple Silicon 本机构建

本机没有完整 Xcode。保留原 Flutter 的 Xcode 工程，增加一条基于 Apple Command Line Tools 的本地构建路径。需要 Python 3、Apple Silicon Mac、macOS SDK、Swift 编译器、iconutil、codesign 和匹配的 Flutter SDK。运行测试还需要 Go 和可用的 Mac 登录钥匙串。

实测使用 Flutter 3.50.4、Dart 3.14.4。先让 flutter 位于 PATH 上，再从仓库根目录执行。

```sh
(cd apps/client && flutter pub get --enforce-lockfile)
python3 -B scripts/build_macos.py
codesign --verify --deep --strict .build/macos/家有.app
open .build/macos/家有.app
```

桌面入口位于 [main.swift](../packaging/macos/main.swift)，由 AppKit 创建窗口、菜单并注册 Flutter 插件。应用主体仍是 `apps/client/lib/main.dart`。脚本调用 Flutter 官方 ARM64 Release 目标，打包 App、FlutterMacOS 与 objective_c 三个 framework，链接文件选择、钥匙串、SQLite 插件和系统 SQLite。正式入口保留 Runner 的沙盒、网络客户端、用户选择文件只读权限。与标准 Xcode 构建相比，CLT 路径使用系统 SQLite，未单独下载 CSQLite。产物为 `.build/macos/家有.app`、`dist/jiayou-macos-arm64.zip` 和对应 SHA-256 文件。应用数据保存在独立的应用支持目录，不在安装包内。

## 隔离验证

```sh
mkdir -p .build
(cd apps/hub && go build -trimpath -o ../../.build/homehub ./cmd/homehub)
python3 -B scripts/build_macos.py --smoke
python3 -B scripts/verify_mac_release.py
python3 -B scripts/verify.py
```

联调程序与正式程序使用相同的 Release 沙盒权限。联调程序使用单独的 Bundle ID、隐藏窗口、沙盒内的临时 SQLite 目录和随机命名的钥匙串服务。测试程序通过管道输入临时配对码和样图，完成后清理本次的测试凭据及临时目录。正式家庭重开仍需实际配对确认。

如要单独复测局域网，使用提前核对过的公开 PEM 证书，禁止复制 Windows 的 `identity.pem` 或其中的私钥。下方步骤只调用 `GET /v1/health`，不使用设备凭据或写入库存。公开证书应通过可信方式核对，初次从网络得到的指纹只能用于判断后续连接是否仍为同一证书。

```sh
python3 -B scripts/verify_mac_release.py --health-only \
    --public-cert /path/to/windows-public.crt --lan-ip 192.168.1.140 --lan-port 8443
```

## 这次的验收结果

| 范围 | 结果 |
| --- | --- |
| 本机正式客户端 | ARM64 Release 编译、归档解压、深度签名校验通过。修正内容控制器导致的初始窄窗口后重新启动，确认 1160 × 780 逻辑像素内容区、空库首页、新增表单、家庭主机面板及待传 0 条 |
| Mac 到 Windows | Mac 从指定地址读取公开证书，再检查证书名称和 TLS 1.3、HTTP 200、健康响应。原生 Release 联调程序复用生产证书指纹通道访问同一地址成功。此次指纹来自首次连接，未通过第二渠道确认正式主机身份 |
| 独立家庭 | 真实临时 Go 服务和 Mac Release 联调应用完成配对、钥匙串跨进程恢复、主机离线时带图新增、临时原件删除、强退重开、自动补传与丢失回执后重放。错误指纹被拒绝，照片逐字节一致，主机仅一条物品、一份媒体、一条回执和一条变更。临时钥匙串条目已清理 |
| 0.2.0 项目回归 | 14 项 Go 测试及 vet、Flutter 分析、31 项 Flutter 测试、6 项只读统计测试、三个独立副本的回环同步与 101 条跨页核对通过 |
| 尚未验证 | 正式 Mac 和 Windows 配对后的双向实物同步、Mac 系统选图面板实际导入、iPhone 相机和三台设备联测。详见 [iPhone 预检与真机验收](ios-handoff.md) |

本轮没有向正式主机请求邀请码或写入测试物品。未关停 Windows 服务、修改防火墙或改变系统的证书信任设置。
