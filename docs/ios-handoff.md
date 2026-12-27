# 家有 · iPhone 构建与真机验收

0.4.0 共用 TypeScript 界面。构建前先在仓库根目录执行 `node --experimental-strip-types scripts/verify.ts --build-web`。当前未发布 iOS 包。

## 当前状态

2026-12-27 在本机检查了 `aa2c53a` 对应的 iOS 工程和已解析的 Flutter 插件。Runner 的 Debug、Profile、Release 配置都选择 iOS 15.0。三项权限说明与 Keychain 配置存在。当前 Mac 只装有命令行工具，`xcrun` 找不到 `xcodebuild` 和 `iphoneos` SDK，预检结果为 **BLOCKED**。尚未编译 iPhone App、签名、安装、拍照或用 iPhone 连接家庭主机。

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

## 签名与安装

1. 在 Xcode 打开 `apps/client/ios/Runner.xcworkspace`，选择 Runner target → Signing & Capabilities，选择自己的 Team 和唯一 Bundle Identifier，启用自动签名。参考 [Flutter iOS 发布设置](https://docs.flutter.dev/deployment/ios#review-xcode-project-settings)。保留 `Runner/Runner.entitlements`，不要把个人签名材料提交到 Git。
2. 联调使用独立测试 Bundle ID，正式版本保持自己的稳定 ID。当前版本按家庭同步已有物品，暂不支持换家庭、删除物品和撤销设备。不要用同一份本机库在测试家庭与正式家庭之间切换。
3. 用数据线连接 iPhone，解锁并信任这台 Mac，按系统提示开启开发者模式。Xcode 选择可用的 iPhone 运行。也可从 `apps/client` 执行 `flutter devices`，再用 `flutter run --release -d <设备ID>` 安装签名版。验收重开时使用可独立启动的 Release 版本，并核对设备上的图标和名称。

## 实机验收顺序

先准备与正式家庭完全隔离的临时主机及干净的测试客户端，使用无个人信息的实物。不要为了测试关停正式服务或把测试物品写入正式库。

1. **首次配对**　iPhone 和另一台客户端接入与临时主机互通的家庭网络。点右上角同步状态，允许本地网络。为每台设备分别生成一次性测试配对码并在设备上私下粘贴。重开确认仍能同步，无需重新配对。拒绝权限时本机新增应继续可用，恢复权限后再试。
2. **离线拍照**　停临时主机。在衣橱 → 围巾 → 新增，先拒绝或取消相机操作，检查草稿保留。允许相机后拍照，填名称、位置、标签和购买日。保存后应立即出现照片和待同步标记。退出并重开，核对原图、位置和本地查询。再用「从相册选」测试一张 HEIC，记录实际格式与方向。模拟器不能替代这一步，详见 [image_picker 的 iOS 限制](https://pub.dev/packages/image_picker#ios)。
3. **恢复联机**　重启同一临时主机，保持 iPhone 在前台，等自动重试，最长退避约 60 秒。另做一次切后台、主机恢复、应用回前台的验证。先观察自动补传，再重复点「立即同步」。不要求 iOS 在挂起时被主机唤醒。
4. **核对数据**　在 Mac 和 Windows 上分别查到相同记录，核对照片方向、清晰度、购买日期、标签和位置。临时主机按每个物品 ID 核对只产生一条物品、回执和变更，媒体文件的 SHA-256 应匹配记录里的照片摘要。HEIC 可能在 iPhone 上转换，以入库后的字节为比较基准。
5. **正式接入**　切回干净的正式 Bundle ID，确认没有待上传的测试物品。按照 [Windows 联调交接](windows-handoff.md#6-mac-和-iphone-联调) 在目标设备就绪后生成新配对码。记录各项通过、失败和未执行的结果，禁止在日志、截图或版本库中保存配对码、私钥、设备令牌和家庭原图。
