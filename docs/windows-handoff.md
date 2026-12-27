# 家有 · Windows 家庭服务器部署与交接

**0.4.0 首次安装**　直接安装此版本即可，电脑需具备 [WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。无需自行编译。仅开发人员需安装 Node.js 22.19 并预先执行 `npm --prefix apps/web ci`。

**安装桌面应用**　请使用[正式发行包](https://github.com/lanhas/home-inventory/releases/latest)中的 `jiayou-windows-x64.zip`。解压到独立的用户可写目录，运行 `home_inventory.exe`。后续直接使用「检查更新」。开发目录里的裸 Flutter 可执行文件不含安装器。详情见[更新与发布](updates.md)。

**已有家庭更新到客户端 0.2.0**　按[两端核对步骤](phase-2.md)检查登记数和收件数，再验证客户端的照片和位置。本次主机和主库结构保持不变。

**2026-12-27 已部署。** 当前家庭主机为 `https://192.168.1.140:8443`。已有主机直接查看[部署记录](#5-正式家庭服务器)和[跨设备联调](#6-mac-和-iphone-联调)。无需再建库、安装服务或在同一目录启动第二个进程。

## 1. 拉取代码

使用有权访问私有仓库的 GitHub 账号。新目录运行以下命令。已有工作副本先检查本地改动，再使用 `git pull --ff-only` 更新 main，保留本机修改。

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

## 4. 第一阶段 Windows 复验与验收记录

从仓库根目录运行以下命令，构建 Windows Release 并执行 [自动验收](../scripts/verify.py)。已配置好工具链时可省略 `-ToolsRoot ..\tools`。

```powershell
.\scripts\verify-windows.ps1 -ToolsRoot ..\tools
```

便携工具目录 `tools` 与仓库同级，包含 `go`、`flutter`、`pub`、`gopath` 和 `gocache`。若编译安全存储插件时提示缺少 `atlstr.h`，可在 `tools\atl\Contents\VC\Tools\MSVC\<版本>\atlmfc` 放置匹配的 ATL 头文件和 x64 库。本次使用 NTFS 目录联接加载 Flutter 插件，未更改开发者模式。

**2026-12-27 实测**　应用提交 `554a15a`，Windows 11 26H2 x64（26300.10251），Go 1.27.5，Flutter 3.50.4，Dart 3.14.4，Visual Studio Build Tools 2026 18.7.1，Windows SDK 10.0.26100.0。

- **正式库**　第 2 步建库后，打包版与本机编译版均返回 `schema=1 quick_check=ok`。完整性和外键检查通过，测试前后主库 SHA-256 一致。
- **自动验收**　12 项 Go 测试、`go vet`、21 项 Flutter 测试和静态分析通过。三个独立 SQLite 副本经本机 HTTPS 验证离线带图新增、强退重开、自动补传和丢失确认后的重传。主机仅有一条物品、一份媒体、一条回执和一条变更。
- **另行桌面实测**　Debug 和 Release 构建成功，Release 首次启动显示空库。使用隔离的 Debug 数据目录选图保存围巾，重开后可查到位置、缩略图和待同步状态。配对上传后队列清空，重启客户端和测试主机后仍能沿用原有配对。
- **未覆盖**　未注册 Windows 服务、开放防火墙端口或进行 iPhone、Mac 与 Windows 真机局域网联测。

## 5. 正式家庭服务器

2026-12-27 从 `main` 的 `178fe61` 开始部署，在 Windows 11 26H2 x64 上验证了本次修改。已安装的 EXE 与本次 [Windows x64 发布包](../dist/homehub-windows-x64.zip) 内的 EXE 逐字节一致。首次部署、更新和停服备份请看[服务运维说明](../packaging/windows/README.md)。

| 检查项 | 实际结果 |
| --- | --- |
| 主库 | 沿用 `C:\ProgramData\HomeInventoryHub\inventory.sqlite`，未运行初始化。完整性、外键和 schema 1 校验通过。测试前后文件 SHA-256 一致 |
| 停服备份 | `C:\ProgramData\HomeInventoryHub-Backups\20261227-125940-221` 是部署前副本。当时还没有证书。**`20261227-130042-272` 是同一父目录下含主机身份的整套副本**。两次均核对文件散列和副本数据库。备份在同一磁盘，仍需另行保存受保护的异盘副本 |
| 服务 | `HomeInventoryHub`，程序为 `C:\Program Files\HomeInventoryHub\homehub.exe`。自动启动，账户为 `NT AUTHORITY\LocalService`，运行于会话 0。关闭正常启动的 Windows Release 客户端后，服务 PID 不变，健康检查继续通过 |
| 文件权限 | 独立服务 SID 可修改主库目录、主库、`media` 和 `identity.pem`，管理员与 SYSTEM 完全控制。启动时通过无匹配行的写事务与回滚检查数据库写权限，临时文件写入和清理验证主库与照片目录。缺库或缺身份时拒绝启动 |
| 恢复 | 系统已记录异常退出后等待 5、15、60 秒重启服务，失败计数重置周期 24 小时。已检查异常恢复配置，未强杀正式进程。正常停服、启动、重启均通过，主库和证书私钥文件的散列保持不变 |
| 网络 | 物理「以太网」从公用改为专用，Mihomo 保持公用。仅监听 `192.168.1.140:8443`。入站规则 `HomeInventoryHub-TCP` 为 `Enforced`，只允许该程序、服务、物理网卡、目标 IP 和专用配置文件，来源为 `192.168.1.0/24`，TCP 8443。未开放公网或做端口映射 |
| HTTPS | 本机经家庭网卡地址访问 `GET /v1/health` 返回成功，TLS 1.3，按 `homehub.local` 校验证书名称并核对指纹。未向系统导入证书，未关闭 TLS 验证 |
| 自动验收 | 14 项 Go 测试、`go vet`、Flutter 静态分析、21 项 Flutter 测试和独立三副本回环测试通过 |

**客户端测试边界。** 正式客户端保持未配对。用 Release 程序和原生插件副本构建独立 AOT 测试入口，仅用受信任的公开证书请求正式主机健康接口。三个独立进程在临时家庭中完成配对、重开恢复 Windows 凭据、断网带图新增和自动补传。服务端设备、物品、照片、回执和变更各一条，图片字节一致，正式应用的 `app.so` 不变。未生成正式邀请码、未写入正式测试物品。

**日常检查和唤醒复验。** 从仓库根目录使用 64 位管理员 PowerShell 7。实机 Windows PowerShell 5.1 为 `Restricted`，沿用已安装的 PowerShell 7，未修改执行策略。常规命令不停止服务。

```powershell
$lan = '192.168.1.140'
Get-NetConnectionProfile
Get-NetIPAddress -IPAddress $lan
.\packaging\windows\test-hub.ps1 -LanIP $lan
```

本机支持 S3 睡眠及休眠，平衡计划下接通交流电的自动睡眠超时为 0（从不）。本轮未让电脑睡眠、休眠或重启，也未修改电源策略。之后在可中断时段手动睡眠并唤醒，等网卡恢复后重跑上述检查。确认仍为专用网络、服务 Running、地址不变、`health=ok`，再从已配对的另一台设备点「立即同步」。开机自启仍需在下一次正常重启后确认。

**地址由 DHCP 分配。** 建议在家庭路由器为这块有线网卡保留现有地址。若地址变化，优先恢复原地址。确需更换时按运维说明停服备份、保留原身份、更新服务绑定和防火墙规则，再在每台已配对设备选择「更新同一主机的地址」。

开发机可在构建 Release 和主机后单独复跑隔离测试。下列命令只创建临时家庭，不连接正式主机。

```powershell
python scripts/verify_windows_release.py --tools-root ..\tools --hub .build\homehub.exe
```

## 6. Mac 和 iPhone 联调

1. 将 Mac 和 iPhone 连到与有线主机互通的家庭网络，确认在 `192.168.1.0/24`，不要使用访客隔离网络。允许应用访问本地网络。主机地址为 **`https://192.168.1.140:8443`**，使用 HTTPS，端口已包含在配对码中。
2. 用[第一阶段说明](phase-1.md)中的 Flutter 工程准备两端。先确认客户端没有不应上传的本地记录。配对后既有本地物品和照片会上传，所有已配对设备都可查看家庭记录。
3. 先在 Mac 侧栏打开「家庭主机」。等界面就绪后，在 Windows 主机的管理员 PowerShell 7 中从仓库根目录执行一次下方命令。只把完整的 `jia1.` 开头内容私下交给该设备，粘贴并点「配对并同步」。**每个码只能用一次，十分钟有效。**

   ```powershell
   .\packaging\windows\invite.ps1 -LanIP 192.168.1.140
   ```

4. Mac 显示已同步后，打开 iPhone 顶部同步状态，重新执行命令生成另一个码。两台设备分别重开应用，确认无需再次配对。不要将配对码、设备令牌或私钥写入日志、截图或 Git。
5. 真实跨设备联调仍待执行。试用临时物品时单独使用测试家庭和干净的客户端副本。正式家庭只录入要长期保留的物品。核对照片、位置、待传状态和重试去重，首版尚无删除或撤销配对功能。

### 仅有 Windows PowerShell 5.1 时生成配对码

若执行策略不允许运行本地脚本，无需更改策略。等设备准备好后，在管理员 PowerShell 里直接执行下列命令。它核对本机当前的服务、监听端口和专用网卡，然后调用已安装的主机程序。与上方脚本二选一，每个设备只执行一次。

```powershell
$lan = '192.168.1.140'
$service = Get-CimInstance Win32_Service -Filter "Name='HomeInventoryHub'"
if ($service.State -ne 'Running') { throw 'Start HomeInventoryHub first.' }
$nic = Get-NetIPAddress -IPAddress $lan -AddressState Preferred -ErrorAction Stop
if ((Get-NetConnectionProfile -InterfaceIndex $nic.InterfaceIndex).NetworkCategory -ne 'Private') { throw 'Check home network.' }
Get-NetTCPConnection -State Listen -LocalAddress $lan -LocalPort 8443 -OwningProcess $service.ProcessId -ErrorAction Stop | Out-Null
& "$env:ProgramFiles\HomeInventoryHub\homehub.exe" invite -data "$env:ProgramData\HomeInventoryHub" -address "https://${lan}:8443"
```
