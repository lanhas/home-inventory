# 家有 · 第一阶段开发与验收

[回到产品方案](../README.md)　·　[Windows 主机安装](../packaging/windows/README.md)　·　[已实现的协议](../contracts/sync-v1.md)

本文记录早期开发版。0.4.0 起开发和运行请先阅读 [TypeScript 说明](typescript.md)。

## 本阶段可以做什么

客户端用空库启动。手机可以拍照或选图，桌面用系统文件选择器。每条记录支持一张封面、名称、分类、子类、位置、标签和购买日期。保存不依赖网络。应用退出再打开，未配对或离线记录仍可查询。配对后，同一家庭的设备会同步彼此的新增记录。主机与客户端各自在本机磁盘使用 SQLite。

**适用范围**　这是一版验证录入、离线和补传的开发版本。请先用几张测试照片试用。此版只支持新增和查阅，尚未提供修改、删除、撤销设备、自动备份、批次扣减、搭配、可配置模型或图片识别。首页提供本机关键词、标签、位置和部分问句匹配。评审原型保留在 [prototype/index.html](../prototype/index.html)，其中模拟的功能不等于正式版已交付。

## 先跑起来

### 1. 启动家庭主机

Windows x64 可直接解压 [家庭主机包](../dist/homehub-windows-x64.zip)，按其中的 README 注册服务。该包只包含主机、管理脚本和许可证。也可以使用 Go 1.24 及以上在开发机运行前台服务。

```sh
cd apps/hub
go build -o homehub ./cmd/homehub
./homehub serve -data ./family-data -listen 127.0.0.1:8443
```

在同一目录另开终端，运行以下命令获取单次配对码。

```sh
./homehub invite -data ./family-data -address https://127.0.0.1:8443
```

127.0.0.1 只供同机测试。跨设备时改用主机当前家庭网卡的 IPv4 地址，例如两个命令分别使用 `-listen 192.168.1.50:8443` 和 `-address https://192.168.1.50:8443`。Windows 服务脚本已单独限制防火墙规则。请勿将家庭端口转发到公网。

### 2. 启动客户端

安装 Flutter stable。第一次获取依赖需要网络。从仓库根目录进入客户端，按当前机器选择一个运行目标。

```sh
cd apps/client
flutter pub get
flutter devices
flutter run -d macos
```

- Windows 端在 Windows 上安装 Visual Studio 的桌面 C++ 构建工具，然后执行 `flutter run -d windows` 或 `flutter build windows --release`。分发整个 Release 目录，需包含插件和 SQLite 动态库。
- iPhone 端在 Mac 安装完整 Xcode，选择拟用开发团队和唯一 Bundle ID，按插件需要准备 CocoaPods。连接 iPhone 后用 `flutter run -d <设备ID>`。首次使用需允许相机、所选照片和本地网络。无账号签名时可先用 `flutter build ios --no-codesign` 检查编译。真机拍照与后台恢复需单独验收。
- macOS 的标准 Flutter 构建需要完整 Xcode。Apple Silicon 另有一条已验证的 [命令行工具本地构建路径](macos-handoff.md)。平台安装说明见 [Flutter iOS](https://docs.flutter.dev/platform-integration/ios/setup)、[macOS](https://docs.flutter.dev/platform-integration/macos/setup) 和 [Windows](https://docs.flutter.dev/platform-integration/windows/setup)。

### 3. 配对和离线验收

1. 各端打开「家庭主机」面板，手机点顶部状态，桌面点侧栏主机。每台设备使用一个新生成的 `jia1.` 配对码。十分钟内有效，勿公开。初次配对会将之前录入的全部内容上传至该家庭。所有配对端可见共享数据。
2. 主机正常时等客户端同步一轮。接着停止家庭主机，让 iPhone 离线。进入衣橱、围巾，拍照添加「格纹围巾」，位置填「主卧 / 衣柜 / 上层收纳盒」。保存后看待同步标记，强制退出应用并重新打开。
3. 查找「我的围巾放哪了」，确认名称、图片、位置、待同步状态仍在。恢复主机，保持手机应用在前台，等待自动同步。失败后重试间隔依次约 5、10、20、30、60 秒，之后约每分钟一次。运行正常时约每 25 秒拉取，回前台和保存时主动触发。iPhone 挂起时不承诺后台立即补传。
4. 在 Mac 和 Windows 上查找同一条围巾，逐项对照照片与位置。每端再点两次「立即同步」，各端只显示一条。确认没有重复入库后再开始更长的试用。
5. 更换路由器导致 IP 变化时，在原主机为新地址生成配对码，在已配对设备用「更新同一主机的地址」。客户端核对旧证书指纹与家庭身份后沿用设备凭证。此操作不会消费新设备邀请，十分钟有效期内仍需保密。

## 工程入口和数据边界

| 目录 | 用途 |
| --- | --- |
| [旧版 Flutter 界面](https://github.com/lanhas/home-inventory/tree/v0.3.0/apps/client/lib/ui) | 真实 Flutter 首页、列表、位置、详情、新增、家庭主机面板 |
| [controller.dart](../apps/client/lib/controller.dart) | 应用启动、凭证保存、iOS 生命周期、HEIC 兼容处理 |
| [store.dart](../apps/client/lib/data/store.dart) | 客户端建表、事务、文件和待传队列 |
| [sync.dart](../apps/client/lib/sync.dart) 与 [sync_loop.dart](../apps/client/lib/sync_loop.dart) | 证书指纹、上传回执、分页下载和自动重试 |
| [apps/hub/cmd/homehub](../apps/hub/cmd/homehub) | 命令行、Windows Service 和 HTTPS 监听 |
| [apps/hub/internal/hub](../apps/hub/internal/hub) | SQLite 权威库、凭证、附件、操作去重与变更日志 |
| [scripts](../scripts) | 从源码打包主机、自动运行测试 |

**数据文件。** Windows 服务使用 `%ProgramData%\HomeInventoryHub`，前台主机使用 `-data` 对应目录。请在停服后备份整个目录，包括主库、媒体和 `identity.pem`。主机证书和配对身份随目录保留。丢失身份文件后旧设备不能自动信任新证书。客户端将 `inventory.sqlite` 和 `media` 放在应用支持目录下的 `household-v1`，模型及平台原型不参与同步。设备凭证交给系统凭证存储。不要在有待传记录时卸载客户端或清理其应用数据。

**与完整蓝图的差别。** 本版采用 sqlite3 直接访问客户端 SQLite，保存不可变物品快照、outbox 和游标。主机保留结构化索引、操作回执、快照和日志。首阶段用固定分类、文本位置、单张图片、一次性手动配对和完整媒体副本。没有 Bonjour、扫码、缩略图淘汰或断点续传。每张图片最大 20 MiB，断线从该文件开头重传。旧版评审材料里的 [schema.sql](schema.sql) 是未来数据模型参考，切勿将它导入实际主库。

**本机验证。** 在具备 Flutter、Go 和 Python 3 的机器从项目根目录运行 `python3 scripts/verify.py`。它会执行 Go 测试、静态检查、编译、Flutter 测试和真实回环同步。`python3 scripts/package_hub.py` 单独生成 Windows x64 服务压缩包。回环测试使用独立临时目录、三个真实 SQLite 副本、Go 子进程和原型的 PNG 样图，测试期间不会读取家庭数据。

## 第一阶段初始验证记录

下表是最初交付时的状态。后续已完成 [Windows 服务部署](windows-handoff.md#5-正式家庭服务器) 和 [Mac 原生客户端验收](macos-handoff.md)，[iPhone 端仍需完整 Xcode](ios-handoff.md)。

执行环境为 macOS ARM64、Go 1.24.13、Flutter 3.50.4、Dart 3.14.4。Flutter SDK 和 pub 缓存放在本机临时目录，没有修改用户的全局 PATH。以下截图由 Flutter 测试引擎在 390 × 844 逻辑像素下生成，使用本机中文字体，展示空库和重新打开后的本机检索。图片由正式客户端控件绘制，未连接 iPhone。

| 首次打开 | 在衣橱新增后重开并查询 |
| --- | --- |
| ![开发版首次启动](phase-1/first-launch.png) | ![本地查询待上传的围巾](phase-1/offline-query.png) |

| 检查项 | 结果 |
| --- | --- |
| Go 主机 | 12 项通过。含建库保护、只读验库、 HTTPS 监听、主机重启、并发提交、配对码仅用一次、图片校验、事务回滚和分页。`go test -race` 和 `go vet` 通过 |
| Flutter | 21 项通过。含 9 个存储测试、3 个同步和配对测试、8 个界面和检索测试、1 个正式表单到真实 SQLite 再打开的测试。`flutter analyze` 无问题 |
| 进程间验收 | 通过。用三个独立凭证、三个 SQLite 副本和一个 Go 进程，实际走 127.0.0.1 上的 HTTPS。主机关闭时另启 Dart 进程录入，删除模拟相机临时文件，未显式关库直接退出。重开后离线同步失败不丢队列，主机恢复后由正式重试定时器自动补传 |
| 重复请求 | 通过。重建原待传操作模拟丢失确认，主机再次重启后重发。同一条记录只有一份主库物品、一条回执、一条变更和一份媒体。三个客户端的 ID、照片摘要、位置、标签和日期一致 |
| Windows 主机 | 已交叉编译 x64 EXE，校验压缩包完整性。PowerShell 脚本已静态检查。未进行 Windows 服务安装、权限及防火墙实测。开发版未签名 |
| Apple 客户端 | macOS Flutter Debug 内核和资源包已编译，macOS 与 iOS 工程和权限文件通过 plist 语法检查。机器只有 Apple 命令行工具，`xcrun xcodebuild -version` 返回 72。缺少完整 Xcode、iOS SDK 和签名环境，未生成 .app 或 .ipa，iOS 的资源构建也因缺少 SdkRoot 停止 |
| Windows 客户端 | 生成了原生工程。当前是 macOS，Windows 原生构建缺少 Windows 与 Visual Studio 工具链。资源构建在需要 PROGRAMFILES(X86) 时停止，未生成桌面客户端 EXE |

[一键验收输出](phase-1/verification.log)　·　[跨进程测试源码](../apps/client/tool/replication_smoke.dart)　·　[真实表单测试](../apps/client/test/local_ui_test.dart)

**还需要实机确认的部分**包括 iPhone 相机权限与 HEIC 转换、Keychain 和 Windows 凭据持久化、主机开机自启、真实局域网的访问权限、电脑休眠与唤醒、iOS 挂起后回前台补传，以及三个原生客户端实际显示同一张图。回环测试的 iPhone、Mac、Windows 是同一台 Mac 上的三个独立客户端数据目录，不能代表三个系统的原生插件已经通过验收。
