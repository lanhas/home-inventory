# 家有 · Windows 家庭服务器部署与交接

**0.5.0 首次安装**　直接安装此版本即可，电脑需具备 [WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。无需自行编译。仅开发人员需安装 Node.js 22.19 并预先执行 `npm --prefix apps/web ci`。

**安装桌面应用**　请使用[正式发行包](https://github.com/lanhas/home-inventory/releases/latest)中的 `jiayou-windows-x64.zip`。解压到独立的用户可写目录，运行 `home_inventory.exe`。后续直接使用「检查更新」。开发目录里的裸 Flutter 可执行文件不含安装器。详情见[更新与发布](updates.md)。

## 已有家庭升级到 0.5.0

先在原配对的每台设备同步已有记录，记下物品数、独立图片数、待传数量和变更序号。更新所有客户端并确认能读到原库存。升级客户端不会替换 Windows 服务。开始下面步骤前，请暂时停止录入，退出各端客户端。不要运行新家庭安装、卸载或初始化命令。

1. 从 [0.5.0 正式版](https://github.com/lanhas/home-inventory/releases/tag/v0.5.0) 下载 `homehub-windows-x64.zip` 和 `.zip.sha256`。核对文件 SHA-256，与签名清单中的主机 ZIP 摘要一致，再解压到新的空目录。
2. 在该目录用 **64 位管理员 PowerShell** 执行 `.\upgrade-hub.ps1`。标准安装使用原有 `HomeInventoryHub` 服务。脚本会检查主机程序，停服，备份数据和身份，确认备份可用后在原路径替换程序。记录脚本输出的备份位置。若有错误，先查明当前服务、数据和备份状态，不要清空原目录或反复重装。
3. 运行 `& "$env:ProgramFiles\HomeInventoryHub\homehub.exe" version`，应为 `0.5.0`。照升级脚本最后给出的原地址与端口执行 `.\test-hub.ps1 -LanIP <原地址> -Port <原端口>`，验证 Windows 服务、HTTPS 和数据库。用 [只读核对指引](phase-2.md) 检查配对、物品和图片数量。
4. 打开桌面端，检查版本、原家庭和照片，点「立即同步」「核对数据」。在每台设备都升级前不要改动共享库存。涉及断网、冲突或测试记录的验证应使用独立测试家庭。新版主机一旦收到编辑，旧客户端同步会被拒绝。请勿降级服务或恢复旧库覆盖新数据。

## 1. 拉取代码

仓库公开可读。新目录运行以下命令。已有工作副本先检查本地改动，再使用 `git pull --ff-only` 更新 main，保留本机修改。

```powershell
git clone https://github.com/lanhas/home-inventory.git
Set-Location .\home-inventory
git status -sb
git rev-parse HEAD
```

## 2. 新家庭首次建库

仅用于尚未部署的全新家庭。使用 64 位管理员 PowerShell，从仓库根目录运行。此步骤只依赖仓库内的 Windows x64 主机包，不需要另装 SQLite、Flutter、Python 或 Go。开发包尚未签名。

```powershell
$ErrorActionPreference = 'Stop'
$zip = '.\dist\homehub-windows-x64.zip'
$expected = (Get-Content -Raw "$zip.sha256").Trim()
if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne $expected) { throw 'Package checksum mismatch' }
$bin = Join-Path $PWD ".build\win-$expected"
Expand-Archive -LiteralPath $zip -DestinationPath $bin -Force
$hub = Join-Path $bin 'homehub.exe'
$data = Join-Path $env:ProgramData 'HomeInventoryHub'
$db = Join-Path $data 'inventory.sqlite'
if (Get-Service -Name HomeInventoryHub -ErrorAction SilentlyContinue) { throw 'Already installed. Use test-hub.ps1.' }
if (-not (Test-Path -LiteralPath $db)) {
    if (Test-Path -LiteralPath $data) { throw 'Existing directory without database. Inspect backups first.' }
    & $hub init-db -data $data
    if ($LASTEXITCODE -ne 0) { throw 'Initialization failed' }
}
& $hub check-db -data $data
if ($LASTEXITCODE -ne 0) { throw 'Existing database failed validation. Preserve it for inspection.' }
Get-Item -LiteralPath $db | Select-Object FullName, Length, LastWriteTime
```

**验收**　输出含 `schema=1 quick_check=ok`。主库应位于 `%ProgramData%\HomeInventoryHub\inventory.sqlite`。检查程序用只读连接验证 SQLite 完整性、版本、外键、唯一家庭状态和七张运行时表。再次执行上述步骤只检查已有数据库。出现异常时先保留文件并报告原因，禁止删除或覆盖家庭数据。

主机的实际建表逻辑在 [hub.go](../apps/hub/internal/hub/hub.go) 和 [schema.sql](../apps/hub/internal/hub/schema.sql)。不要执行 `docs/schema.sql`，那是未来数据模型草案。客户端会在首次启动时自动创建自己的 SQLite 副本。不要把客户端指向主机数据库，也不要复制 Mac 上的验证库。数据库、媒体和密钥不进入 Git。

## 3. 验证 Windows 端

- **主机验证**　如果已安装 Go 1.24 或以上，可在 `apps/hub` 运行 `go test -count=1 ./...` 和 `go vet ./...`。没有 Flutter 也能独立完成主机建库与检查。
- **客户端验证**　装好 Flutter、Visual Studio 的桌面 C++ 工具和 Windows SDK，确认插件所需的符号链接可用。运行 `flutter doctor -v`。如已安装 Python 3、Go 和 Flutter，可在仓库根目录执行 `py -3 scripts/verify.py`。它使用临时副本进行离线新增、重启、重传和三副本测试，不会替代第 2 步的正式建库。
- **原生构建**　在 `apps/client` 依次运行 `flutter pub get`、`flutter build windows --release` 和 `flutter run -d windows`。打开应用，用一张普通样图和位置新增，退出重开并确认可查、照片还在、待同步标记正确。验证用临时数据，避免把测试记录同步到正式家庭库。
- **局域网部署**　如需上线，按 [服务安装说明](../packaging/windows/README.md) 注册 Windows 服务。安装会更改系统服务和专用网络防火墙。服务首次启动会使用第 2 步的同一个目录、生成主机证书并保留已有记录。不要在服务运行时再用同一目录开第二个前台主机。真实跨设备验收步骤见 [第一阶段说明](phase-1.md)。

交接结果记录提交号、Windows 版本、数据库路径及检查结果、测试输出、原生构建与启动结果。把实际失败或未执行的步骤单列。不要贴出邀请配对码、密钥或含家庭信息的原图。

## 4. 备份与服务运维

请参照 [服务运维说明](../packaging/windows/README.md)。为家庭设备保留固定局域网地址，避免端口外露。离线备份中包含主机身份，请保管在受保护的位置，不要提交到 Git 或公开分享。下文地址均为示例，需使用本机实际地址。

## 5. Mac 和 iPhone 联调

1. 将 Mac 和 iPhone 连到与有线主机互通的家庭网络，确认同一家庭子网，不要使用访客隔离网络。允许应用访问本地网络。主机地址为 **`https://192.168.1.50:8443`**，使用 HTTPS，端口已包含在配对码中。
2. 用[第一阶段说明](phase-1.md)中的 Flutter 工程准备两端。先确认客户端没有不应上传的本地记录。配对后既有本地物品和照片会上传，所有已配对设备都可查看家庭记录。
3. 先在 Mac 侧栏打开「家庭主机」。等界面就绪后，在 Windows 主机的管理员 PowerShell 7 中从仓库根目录执行一次下方命令。只把完整的 `jia1.` 开头内容私下交给该设备，粘贴并点「配对并同步」。**每个码只能用一次，十分钟有效。**

   ```powershell
   .\packaging\windows\invite.ps1 -LanIP 192.168.1.50
   ```

4. Mac 显示已同步后，打开 iPhone 顶部同步状态，重新执行命令生成另一个码。两台设备分别重开应用，确认无需再次配对。不要将配对码、设备令牌或私钥写入日志、截图或 Git。
5. 真实跨设备联调仍待执行。试用临时物品时单独使用测试家庭和干净的客户端副本。正式家庭只录入要长期保留的物品。核对照片、位置、待传状态和重试去重，首版尚无删除或撤销配对功能。

### 仅有 Windows PowerShell 5.1 时生成配对码

若执行策略不允许运行本地脚本，无需更改策略。等设备准备好后，在管理员 PowerShell 里直接执行下列命令。它核对本机当前的服务、监听端口和专用网卡，然后调用已安装的主机程序。与上方脚本二选一，每个设备只执行一次。

```powershell
$lan = '192.168.1.50'
$service = Get-CimInstance Win32_Service -Filter "Name='HomeInventoryHub'"
if ($service.State -ne 'Running') { throw 'Start HomeInventoryHub first.' }
$nic = Get-NetIPAddress -IPAddress $lan -AddressState Preferred -ErrorAction Stop
if ((Get-NetConnectionProfile -InterfaceIndex $nic.InterfaceIndex).NetworkCategory -ne 'Private') { throw 'Check home network.' }
Get-NetTCPConnection -State Listen -LocalAddress $lan -LocalPort 8443 -OwningProcess $service.ProcessId -ErrorAction Stop | Out-Null
& "$env:ProgramFiles\HomeInventoryHub\homehub.exe" invite -data "$env:ProgramData\HomeInventoryHub" -address "https://${lan}:8443"
```
