# 家有 · 应用内更新

## 已安装用户

[下载公开正式版](https://github.com/lanhas/home-inventory/releases/latest)。0.3.0 是第一个带更新器的版本。使用 0.2.0 或更早版本时，请先保存当前输入、退出旧客户端，手动换到完整发行包一次。

- **Apple Silicon Mac**　需要 macOS 14 或更高版本。解压 `jiayou-macos-arm64.zip`，将「家有.app」放在自己可写的应用目录。独立版采用本地临时签名，尚未使用 Developer ID 签名或公证。如果系统阻止运行，请先确认来源，不要关闭系统保护。
- **Windows x64**　0.4.0 起需要 [WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。将 `jiayou-windows-x64.zip` 完整解压到空的个人应用目录，建议 `%LOCALAPPDATA%\Programs\Jiayou`。不要放入主机服务目录、项目源码目录或混有其他文件的文件夹。用 `home_inventory.exe` 启动，可以给它创建快捷方式。保留同目录的 `jiayou-update.exe`、`jiayou-install.json`、DLL、数据和许可文件。Windows 应用尚无 Authenticode 签名。
- **iPhone**　个人安装只需解锁手机并接入签名用的 Mac，双击 [安装或更新家有.command](../packaging/ios/安装或更新家有.command)。免费个人团队描述文件有效期 7 天，请核对每次安装显示的到期时间。无需上架，也无需在手机上输入 GitHub 令牌。见 [首次签名及更新](ios-handoff.md)。

从 0.5.0 起，在「设置 → 检查更新」或桌面侧栏的下载图标打开更新界面。Mac 也可以从菜单栏「家有 → 检查更新…」进入。窄屏保留顶部的更新按钮。个人签名版 iPhone 显示更新说明，用户可主动查版本，安装与续签由 Mac 完成。

1. 0.5.0 从 GitHub 公开正式版匿名查找和下载，不读取旧更新令牌。若此前曾经配置，可以在检查结果中的「旧版更新授权」主动移除。更新仍会核验签名、版本、大小及 SHA-256。
2. 已装 0.3.0 或 0.4.0 的客户端仍保留原来强制授权的逻辑。有可用旧授权时可以在应用内升级。若提示授权或授权失效，直接下载新版完整发行包，退出旧程序，在新建的用户可写目录中解压启动。保留系统应用数据及原程序副本。无需新建令牌或删除数据库。
3. 有新版时查看说明和安装包大小，点「下载更新」。校验成功后点「安装并重启」。如正在同步，请等本次同步完成。选择「稍后再说」会放弃本次临时下载。更新时只处理应用安装目录，不清空系统凭据、本机 SQLite、照片或待传队列。

只在用户主动检查时访问 GitHub。查询使用 [GitHub latest release](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) 和[发行附件接口](https://docs.github.com/en/rest/releases/assets#get-a-release-asset)，跳转下载时不会把 GitHub 授权传到 CDN。普通 main 提交、草稿和预发布不会推送给客户端。家庭主机配对和软件更新授权彼此独立。更新需要网络，离线库存功能不依赖 GitHub。

## 发布下一版

桌面客户端和 Windows 家庭主机各自打包，使用同一份签名清单。桌面更新器只安装客户端。主机更新见 [原地升级](windows-handoff.md)。请使用同一台签名 Mac 和仓库根目录执行以下步骤。

1. 使用 Node.js 22.19 和 [TypeScript 构建工具](typescript.md)。同时递增 `apps/client/pubspec.yaml` 的版本和构建号，例如 `0.5.1+6`。创建 `release/v0.5.1.md`，内容为展示给用户的新版说明，最多 4000 个 UTF-16 单元。用 `node --experimental-strip-types scripts/release_client.ts config` 同步客户端配置。如主机有变更，更新 `apps/hub/cmd/homehub/VERSION.txt` 并用 `python3 -B scripts/package_hub.py` 重打包，核对版本和散列，一并提交并推送 main。
2. 使用匹配版本的 Go、Flutter、Python 3、GitHub CLI 和 Apple CLT。以下命令先在 Windows 运行器生成独立客户端包，同时在本地检查客户端、构建 Mac 包并验证真正的安装交接。

```sh
gh workflow run client-windows.yml --ref main
node --experimental-strip-types scripts/verify.ts
python3 -B scripts/build_macos.py
python3 -B scripts/build_macos.py --smoke
python3 -B scripts/verify_mac_release.py
python3 -B scripts/sparkle_smoke.py
gh run list --workflow client-windows.yml --limit 3
```

3. 获取成功的 Windows 运行编号。务必确认分支和对应提交。`prepare` 不会对外发布。`publish` 会签名、上传至未发布的草稿、下载验证，再转为正式最新版并再次回读。执行 `publish` 前确认本次发布已获授权。个人安装无需 `--ios-url`。`publish` 将已核对的公开 main 提交写入签名清单的 `source_commit` 字段，供 Mac 校验后构建 iPhone 版。仅当另行构建并分发了 `--dart-define=JIAYOU_IOS_PERSONAL=false` 的版本时，才使用 `--ios-url` 指定 Apple 官方链接。

```sh
node --experimental-strip-types scripts/release_client.ts prepare --windows-run "$RUN_ID"
node --experimental-strip-types scripts/release_client.ts publish --windows-run "$RUN_ID"
node --experimental-strip-types scripts/release_client.ts verify
```

仓库工作流只读源码，安装包在签名 Mac 上完成签名。Windows 运行器不可用时，可在受信任的 Windows 机器按 `scripts/verify-windows.ps1` 构建同一提交，再运行 `python -B scripts/package_windows_client.py`。将生成的 `dist/jiayou-windows-x64.zip` 放到签名 Mac 的同一路径，核对版本和散列后省略 `--windows-run`。普通 Flutter 构建目录和标准 macOS Xcode 工程不包含完整安装器。

### 保护签名和处理失败

- 仓库只跟踪 `release/public-key.txt`。签名私钥在首次发布所用 Mac 的 `.local/release/ed25519.key`，权限 0600。请单独做加密离线备份，切勿提交或上传。已装应用固定信任此公钥，丢失私钥后不能直接换钥继续给这些客户端更新。
- 客户端先验证清单的 Ed25519 签名和版本号，再按签名清单核对平台、大小与 SHA-256。安装器对包本身再次验签。Mac 通过 [Sparkle 的沙盒安装服务](https://sparkle-project.org/documentation/sandboxing/) 安装，使用只在更新时短暂开启的本机回环连接。Windows 在同一磁盘临时解包，检查文件清单并等待旧进程退出，替换后重启。新版启动失败会尝试恢复原目录。
- 如 Windows 检测到额外文件或不匹配的目录，请保留原目录，先查明差异。不要删除任何库存文件。若发布检查失败，保留失败现场，确认草稿和附件状态，避免覆盖已发版的包。
- 自动回读检查 GitHub 附件和正式客户端使用的版本选择、签名及散列校验。Mac 原生替换与 Windows 进程交接使用隔离样例，无法覆盖每台真实设备的系统策略、证书提示和账户权限。
