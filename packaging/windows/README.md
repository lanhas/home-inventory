# 家有 0.5.0 · Windows 家庭主机

在家庭主机上以管理员身份打开 **64 位 PowerShell**，切换到已校验的 Windows x64 主机包解压目录。下列命令使用同一版的 `homehub.exe` 和配套脚本，数据保存在本机 NTFS 磁盘。服务本身无需安装 Go、Flutter、Python 或独立 SQLite。`test-hub.ps1` 的 HTTPS 检查需要 Python 3。

脚本要求 PowerShell 5.1 或更高版本。Windows 11 实机部署时，Windows PowerShell 5.1 的执行策略为 `Restricted`，使用了已安装且允许执行本地脚本的 PowerShell 7，未更改执行策略。

## 已安装服务的家庭升级到 0.5.0

桌面应用的「检查更新」只更新客户端。家庭主机需单独升级一次。请先暂停配对和同步，退出所有已配对的客户端，留足整套家庭数据的备份空间。建议先升级所有客户端，再升级主机。首次编辑成功后，旧客户端的同步会收到 HTTP 426，升级后可以沿用原配对继续同步。此后不要换回只支持新增的旧主机程序。

从同一次发行下载 `homehub-windows-x64.zip` 和 `homehub-windows-x64.zip.sha256`。在下载目录的 **64 位管理员 PowerShell** 中运行以下命令。它们会在新的临时目录中展开主机包。若已校验并解压，直接进入该目录执行最后三行。

```powershell
$ErrorActionPreference = 'Stop'
$zip = '.\homehub-windows-x64.zip'
$expected = (Get-Content -LiteralPath "$zip.sha256" -Raw).Trim()
if ((Get-FileHash -LiteralPath $zip).Hash -ne $expected) { throw 'ZIP checksum mismatch' }
$folder = Join-Path $env:TEMP ('homehub-' + [guid]::NewGuid().ToString('N'))
Expand-Archive -LiteralPath $zip -DestinationPath $folder
Set-Location -LiteralPath $folder
.\homehub.exe version
.\upgrade-hub.ps1
& "$env:ProgramFiles\HomeInventoryHub\homehub.exe" version
```

两次版本输出均应为 `0.5.0`。脚本适用于原安装脚本创建的标准服务，会沿用原 IP、端口、防火墙规则、账户、身份、主库、照片及配对。升级会短暂停服，完成整目录备份并校验后，只替换服务程序，再启动并检查监听、原身份及数据库。重复执行遇到完全相同的程序时保持现状。请保存输出的备份路径，执行输出中的 `test-hub.ps1` 命令验证 HTTPS，确认通过后再打开客户端同步。

如果升级出错，请暂停写入，核对服务状态、已安装版本和备份。新程序未能启动且主库与身份未改变时，脚本会尝试恢复先前程序。脚本不会自动还原数据库或删除原图。遇到自定义安装、地址变化或身份缺失，请先核实服务和备份。升级无需执行 `init-db`、`-FirstIdentity` 或卸载服务。

## 核对主库和家庭网卡

```powershell
$ErrorActionPreference = 'Stop'
$data = Join-Path $env:ProgramData 'HomeInventoryHub'
Get-NetIPConfiguration
Get-NetConnectionProfile
$lan = '192.168.1.50'  # 换成本机家庭网卡当前的 IPv4 地址
$port = 8443
```

- 选择物理网卡上的私有 IPv4 地址，确认家庭连接的类别为 `Private`。服务仅监听所选地址。建议在路由器上为该网卡保留 DHCP 地址，避免重启或续租后地址变化导致绑定失败。
- 防火墙应启用且默认阻止入站。安装脚本不改变网络类别。若当前连接为 `Public`，脚本会警告，专用网络规则在该连接上不生效。不要对公网转发端口。
- 正式库为 `%ProgramData%\HomeInventoryHub\inventory.sqlite`，原图目录为 `media`，主机身份文件为 `identity.pem`。已有家庭直接执行下面的只读检查。**仅全新家庭且从未创建过数据目录时**，先单独执行 `.\homehub.exe init-db -data $data`。已有家庭缺库、缺文件或检查失败时停止部署，保留现场并核对备份。

```powershell
.\homehub.exe check-db -data $data
if ($LASTEXITCODE -ne 0) { throw 'Database validation failed' }
```

预期输出含 `schema=1 quick_check=ok`。不要用同一个数据目录并行启动前台主机和 Windows 服务。

## 注册服务

关闭使用该目录的前台主机。确认 TCP 端口空闲、没有旧服务和同名防火墙规则。安装程序会先调用 `backup-hub.ps1` 校验并完整备份现有目录，再复制程序、注册服务和配置防火墙。**下列安装命令二选一。**

第一次建立主机身份，确认这个家庭从未生成过证书时使用：

```powershell
.\install-hub.ps1 -ExePath .\homehub.exe -LanIP $lan -Port $port -FirstIdentity
```

已有 `identity.pem` 的家庭迁移或重装时使用：

```powershell
.\install-hub.ps1 -ExePath .\homehub.exe -LanIP $lan -Port $port
```

`-FirstIdentity` 仅允许首次启动时创建缺失的证书和私钥。已有身份丢失时应恢复原备份，重新生成会使已配对设备无法验证主机。服务始终带 `-require-existing`，首次身份创建成功后在后续启动命令中锁定 `-require-identity`。缺少有效主库或原有身份时启动失败，避免意外创建空家庭。

| 项目 | 部署结果 |
| --- | --- |
| 服务 | `HomeInventoryHub` 开机自动启动，使用 [LocalService](https://learn.microsoft.com/en-us/windows/win32/services/localservice-account)，独立于桌面登录和客户端窗口 |
| 程序与权限 | `%ProgramFiles%\HomeInventoryHub\homehub.exe`。通过[服务 SID](https://learn.microsoft.com/en-us/windows/win32/api/winsvc/ns-winsvc-service_sid_info)给本服务授予数据目录修改权限，管理员与 SYSTEM 保留完全控制权限 |
| 异常恢复 | 进程异常退出或报告失败时，依次等待 5 秒、15 秒、60 秒重启服务，此后按最后一档重试。连续 24 小时无失败后计数归零。正常手动停服后需手动启动 |
| 入站规则 | `HomeInventoryHub-TCP` 仅允许专用网络上的指定物理网卡、目标 IPv4、程序、服务和 TCP 端口，阻止边缘遍历。来源限该网卡前缀计算出的子网，例如 `192.168.1.50/24` 对应 `192.168.1.0/24` |

## 检查运行和恢复

```powershell
Get-Service -Name HomeInventoryHub
.\test-hub.ps1 -LanIP $lan -Port $port
```

应看到 `Running`、自动启动、指定地址和端口、数据库校验成功，以及 `pin=verified health=ok`。脚本还核对防火墙规则，并显示当前网络类别和服务恢复策略。确认实际连接为 `Private`，本机检查通过仍需另用同一子网的设备确认可达性。若 Python 不在 PATH 中，给 `test-hub.ps1` 传入 `-Python` 和解释器的完整路径。

单独检查 HTTPS 时运行：

```powershell
python.exe -I .\check-health.py --data $data --host $lan --port $port
```

检查工具直连指定 IP，按证书名称 `homehub.local` 验证 TLS，核对本地主机证书指纹并请求 `GET /v1/health`。它只在当前进程信任该证书，无需导入系统信任库或关闭证书验证。

首次部署后安排一次维护窗口，暂停配对和上传，再执行：

```powershell
.\test-hub.ps1 -LanIP $lan -Port $port -ExerciseRestart
```

此操作会短暂中断同步。它先停服、备份并核对身份，再启动和重启服务，复验健康状态、主库文件和身份一致性。**首次安装之前的备份不含新生成的身份文件，需保存这次含证书的备份。** 脚本不会重启电脑或触发睡眠。睡眠期间无法提供同步，唤醒后重新检查地址并运行常规 `test-hub.ps1`。

## 配对 Mac 和 iPhone

确保设备与主机位于同一家庭子网，避开隔离的访客 Wi-Fi。示例服务地址为 `https://192.168.1.50:8443`。等目标设备打开「家有」的「家庭主机」面板后再运行：

```powershell
.\invite.ps1 -LanIP $lan
```

脚本从运行中的服务读取端口，核对专用网卡、监听进程、身份文件和数据库。将完整的 `jia1.` 开头的配对码私下传给目标设备，在面板中粘贴并确认。每个码十分钟有效，仅用一次。下一台设备到场后再生成新码。配对后设备能查看家庭共享记录，客户端既有记录也会上传。勿将配对码、设备凭据、私钥、数据库和原图写入日志或提交到 Git。

## 离线备份、卸载与恢复

已安装的服务可在维护窗口独立备份。先停止同步和其他写入进程，确认程序已停服再复制数据。

```powershell
Stop-Service -Name HomeInventoryHub
.\backup-hub.ps1
Start-Service -Name HomeInventoryHub
```

`backup-hub.ps1` 默认调用已安装的主机程序。未安装服务时可指定 `-ExePath .\homehub.exe`。备份保存在 `%ProgramData%\HomeInventoryHub-Backups\<时间戳>`，仅管理员和 SYSTEM 有完全控制权限。脚本检查原库和副本、逐文件核对 SHA-256，拒绝重解析点和意外的 SQLite 日志文件。出现错误时查明原因，不要删除日志文件或使用未通过校验的副本。另行保存受保护的异盘备份，防止主盘故障。

- **卸载**　确认有包含原身份的可用备份，再运行 `.\uninstall-hub.ps1`。脚本停止并移除服务、专用防火墙规则和安装程序文件，保留完整数据目录及配对授权。仅升级主机程序时使用上方的 `upgrade-hub.ps1`。
- **网卡、IP、子网或端口变化**　优先恢复原有地址。确需迁移时，备份后卸载并按新参数重装，重新检查监听和防火墙。已配对设备使用新地址生成的配对码选择「更新同一主机的地址」，保留原证书和家庭身份。
- **恢复数据**　当前脚本不自动还原。保持停服，先保留现有目录，核对备份中的主库、原图和 `identity.pem` 属于同一次备份。用 `check-db -data` 检查备份，确认回退影响后再整套恢复并复核访问权限。不要将旧库和新身份拼接使用，或覆盖尚未核实的家庭数据。恢复后执行健康检查，核对设备游标和待同步记录。
