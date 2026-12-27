# 家有 · iPhone 个人安装与更新

家庭版从 Mac 直接安装到自己的 iPhone。苹果账户只在 Xcode 中登录，App 的物品、照片和待同步队列仍在 iPhone 本机，与已配对的 Windows 家庭主机同步。不会上传 App 到 App Store 或 TestFlight，GitHub 正式版也不携带个人证书或通用 IPA。

## 首次设置

1. 在 Mac 上安装 [Xcode](https://apps.apple.com/app/xcode/id497799835)。首次打开阅读许可并完成组件安装。使用 iPhoneOS SDK，真机安装无需下载模拟器运行时。
2. 在 Xcode → Settings → Apple Accounts 登录自己的 Apple 账户，选择 Personal Team。若还没有 Apple Development 证书，点 Manage Certificates → ＋ → Apple Development。不要把账户密码、验证码或签名私钥放到聊天或 Git。
3. 用数据线连接 iPhone，解锁并信任这台 Mac。打开 Xcode → Window → Devices and Simulators 检查手机状态。按 [Apple 真机开发模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) 在 iPhone「设置 → 隐私与安全性 → 开发者模式」开启、重启并确认。首次入口可能要在配对后出现。
4. 双击 Mac 上的 [安装或更新家有.command](../packaging/ios/安装或更新家有.command)。首次只自动选择唯一可用的 iPhone 和唯一有效的 Apple Development 团队。签名时 Xcode 可注册设备和申请描述文件。若 iPhone 显示开发者未受信任，请在「设置 → 通用 → VPN 与设备管理」核对并信任自己的开发者身份。
5. 打开「家有」，接入家庭网络。请在 Windows 主机为手机单独生成一个新配对码，10 分钟内在手机的「家庭主机」中粘贴，并允许本地网络。旧设备的配对码不能复用。关闭重开后，确认照片、位置和同步状态正常。

## 以后更新和续签

- [Apple 免费个人团队](https://developer.apple.com/help/account/basics/about-your-developer-account) 的描述文件有效期为 **7 天**。手机能打开时，先同步未上传的物品。用同一台 Mac 连接手机并双击同一入口。安装后核对输出的实际到期时间，若 Xcode 复用了有效描述文件，到期时间可能没有延长。过期后也可以覆盖安装。
- **请勿删除手机上的 App**。保留 Mac 仓库里的 `.local/iphone.json`，它只记录签名团队、应用标识和设备选择。相同团队与 Bundle ID 用于延续 App 数据和钥匙串访问。自动安装遇到标识变化会停止。不要把测试库与正式家庭混用。
- Mac 使用现有的 GitHub CLI 登录检查私有仓库正式版。首次使用当前本地源码。发现新版后先验证发布清单签名、版本、构建号及源码提交，在临时目录构建，不切换当前分支或覆盖工作区。成功后保存签名清单以便下次复用。仓库暂时不可达时可用上次的源码重装，苹果签名、首次拉取依赖等操作仍可能需要联网。
- iPhone「检查更新」默认展示版本与操作说明。可选「在本机检查版本」使用独立的 GitHub 只读授权，核验同一签名清单。实际安装和续签始终在 Mac 进行。

## 命令行与构建环境

需要 Node.js 22.18+、Flutter 3.50.4、Git 和 Xcode。快捷入口识别系统 PATH、NVM 和 `~/Developer/jiayou-tools/{flutter,pub-cache}`。GitHub CLI 只用于查询和获取私有正式版。可将仓库中的 .command 文件创建为桌面符号链接。以下命令均从项目根目录执行。

```sh
# 查询版本，不安装
./packaging/ios/安装或更新家有.command --check
# 检查工具、参数和真机，不安装
node --experimental-strip-types scripts/install_iphone.ts --check
# 多个团队或设备时，用本机实际值替换占位符。首次手动指定后即可使用快捷入口
node --experimental-strip-types scripts/install_iphone.ts --install --team TEAMID --device UDID
# 无需检查新版本，直接重装当前版本
./packaging/ios/安装或更新家有.command --renew
```

默认 Bundle ID 为 `app.jiayou.homeInventory.<小写团队ID>`。已有手动安装记录时请在首次运行 CLI 时传入原始 `--bundle`。安装工具使用 Xcode 的 devicectl，要求 Xcode 当前能识别并支持该设备。App 部署目标与 devicectl 支持的设备范围需分别确认。

## 插件和最低系统要求

| 锁定的 iOS 插件 | 本机静态检查结果 |
| --- | --- |
| image_picker_ios 0.8.13+16 | Swift Package 和 podspec 声明最低 iOS 15.0 |
| flutter_secure_storage_darwin 0.3.2 | 两者声明最低 iOS 12.0。需真机重开验证凭据恢复 |
| sqlite3_flutter_libs 0.5.42 | 两者声明最低 iOS 12.0。需实际编译并验证原生库加载 |
| path_provider_foundation 2.6.1 | Dart 插件，不依赖独立的 iOS 原生注册类。需验证应用支持目录 |

以上只说明已检查的声明与工程目标相容。目标设备至少要运行 iOS 15。锁文件要求 Dart 3.14 及以上的 3.x 和 Flutter 3.47 及以上，建议复用本项目的 Flutter 3.50.4 与 Dart 3.14.4。

## 预检和无签名构建

在 Mac 上让 `flutter` 和 `python3` 可用。从仓库根目录执行。新拉取的副本需要先解析锁定依赖。

```sh
(cd apps/client && flutter pub get --enforce-lockfile)
python3 scripts/verify_ios.py
```

默认预检只读工程、插件缓存和 Apple 工具状态。返回 0 表示本次检查通过，2 表示缺环境或缓存，1 表示检查或构建失败。若装了多个 Xcode，可在当前终端设置 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` 并导出，再按 [Flutter iOS 环境设置](https://docs.flutter.dev/platform-integration/ios/setup) 完成 Xcode 初次启动、许可和 iOS 平台组件安装。

```sh
xcrun xcodebuild -version
xcrun --sdk iphoneos --show-sdk-path
flutter doctor -v
python3 scripts/verify_ios.py --build
```

`--build` 在工具就绪后执行锁定依赖解析和 `flutter build ios --release --no-codesign --no-pub`，检查产物中权限说明和 arm64 架构。首次解析和编译可能要下载依赖，按本机诊断准备 Swift Package Manager 或 CocoaPods。产物位于 `apps/client/build/ios/iphoneos/Runner.app`。无签名产物不能直接安装在 iPhone 上。

## 独立验证

私有仓库的 `client-ios.yml` 只按需执行，`simulator=true` 会额外在模拟器中启动应用、检查 SQLite 初始化和 WebKit 页面恢复，再向有专用标记的空库写入测试物品，覆盖安装后重开检查位置和待同步队列。流程不使用个人签名，不发布产物。桌面安装器的命令、证书选择、版本校验和回执测试使用模拟输入，不代替真机验收。

### 已验证的范围

- [2bb0e9c 的私有 CI 运行](https://github.com/lanhas/home-inventory/actions/runs/52086158371) 通过。Xcode 26.6 与 iPhoneOS 26.5 SDK 完成无签名 arm64 构建。模拟器中的真实页面通过启动、恢复、离线新增、同标识覆盖安装和重开测试。测试使用无照片物品「CI围巾」和位置「CI衣柜」，只有一条待同步操作。
- 在本机用 Xcode 27.3、iPhoneOS 27.3 SDK 完成 0.4.0+4 的无签名 arm64 构建，包内页面与本地离线构建逐字节一致。
- 在 iOS 27.2.1 真机上通过 Mac 快捷入口完成个人团队签名、设备注册和安装。确认签名、应用标识、版本及安装回执，手机端读回「家有」0.4.0（构建 4）。首次信任个人开发者后，用户确认看到首页，设备端核对进程路径和应用容器中的 `inventory.sqlite` 文件。签名配置与设备信息只保存在本机。
- 本次未验证真机拍照、iPhone 与正式家庭配对同步、真机覆盖更新或实际延长描述文件有效期。

## 实机验收顺序

先准备与正式家庭完全隔离的临时主机及干净的测试客户端，使用无个人信息的实物。不要为了测试关停正式服务或把测试物品写入正式库。

1. **首次配对**　iPhone 和另一台客户端接入与临时主机互通的家庭网络。点右上角同步状态，允许本地网络。为每台设备分别生成一次性测试配对码并在设备上私下粘贴。重开确认仍能同步，无需重新配对。拒绝权限时本机新增应继续可用，恢复权限后再试。
2. **离线拍照**　停临时主机。在衣橱 → 围巾 → 新增，先拒绝或取消相机操作，检查草稿保留。允许相机后拍照，填名称、位置、标签和购买日。保存后应立即出现照片和待同步标记。退出并重开，核对原图、位置和本地查询。再用「从相册选」测试一张 HEIC，记录实际格式与方向。模拟器不能替代这一步，详见 [image_picker 的 iOS 限制](https://pub.dev/packages/image_picker#ios)。
3. **恢复联机**　重启同一临时主机，保持 iPhone 在前台，等自动重试，最长退避约 60 秒。另做一次切后台、主机恢复、应用回前台的验证。先观察自动补传，再重复点「立即同步」。不要求 iOS 在挂起时被主机唤醒。
4. **核对数据**　在 Mac 和 Windows 上分别查到相同记录，核对照片方向、清晰度、购买日期、标签和位置。临时主机按每个物品 ID 核对只产生一条物品、回执和变更，媒体文件的 SHA-256 应匹配记录里的照片摘要。HEIC 可能在 iPhone 上转换，以入库后的字节为比较基准。
5. **正式接入**　切回干净的正式 Bundle ID，确认没有待上传的测试物品。按照 [Windows 联调交接](windows-handoff.md#6-mac-和-iphone-联调) 在目标设备就绪后生成新配对码。记录各项通过、失败和未执行的结果，禁止在日志、截图或版本库中保存配对码、私钥、设备令牌和家庭原图。
