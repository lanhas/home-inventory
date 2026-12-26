# Windows 家庭主机

在家里的 Windows 台式机上以管理员身份打开 **64 位 Windows PowerShell 5.1**，切换到这三个脚本所在目录。使用本机 NTFS 磁盘。脚本面向 Windows 10/11，已做语法静态检查，尚未在 Windows 真机安装验证。

## 只建数据库

在解压目录下执行以下命令即可建立 Windows 家庭主库，无需单独安装 SQLite、Go 或 Flutter。此步骤不启动服务，不开端口。使用已有主机时先执行只读的 `check-db`，发现异常应保留原目录并核对备份。

```powershell
$data = Join-Path $env:ProgramData 'HomeInventoryHub'
.\homehub.exe init-db -data $data
if ($LASTEXITCODE -ne 0) { throw 'Database initialization failed' }
.\homehub.exe check-db -data $data
if ($LASTEXITCODE -ne 0) { throw 'Database validation failed' }
```

成功会显示 `schema=1 quick_check=ok`。首次初始化产生 `inventory.sqlite` 和 `media` 目录。将来服务启动时沿用这份库并创建主机证书。安装服务后再开始存放真实物品，以便由安装脚本限制数据目录权限。

## 安装和配对

先确认家庭网络标记为专用网络，Windows 防火墙已启用。将以下示例中的 EXE 路径换成实际的 Windows 主机程序路径，将 IP 换成这台电脑家庭网卡的 IPv4 地址。建议给主机设置路由器 DHCP 地址保留。

```powershell
Get-NetConnectionProfile
Get-NetIPConfiguration
.\install-hub.ps1 -ExePath .\homehub.exe -Port 8443
Get-Service -Name HomeInventoryHub
.\invite.ps1 -LanIP 192.168.1.50
```

服务状态应为 `Running`。复制完整的 `jia1.` 开头的配对码，在同一子网的客户端粘贴。**每个码只能用一次，十分钟过期。** 新设备再运行一次 `invite.ps1`。配对码包含主机地址和证书指纹，持码者能加入家庭并查看全部共享记录，请私下传递。

主机程序复制到 `%ProgramFiles%\HomeInventoryHub\homehub.exe`，开机自动启动。服务使用 [LocalService](https://learn.microsoft.com/en-us/windows/win32/services/localservice-account) 账户，借助[独立服务 SID](https://learn.microsoft.com/en-us/windows/win32/api/winsvc/ns-winsvc-service_sid_info) 获得数据目录修改权。管理员与 SYSTEM 保留完全控制权限。

安装脚本只为该程序和服务添加一条[入站防火墙规则](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule)，限定专用网络、`LocalSubnet` 和指定 TCP 端口。脚本不修改现有网络类别或其他规则。连接失败时检查实际 IP、网络类别、访客 Wi-Fi 隔离和端口占用。请勿对公网转发端口。

## 卸载或更新

```powershell
.\uninstall-hub.ps1
```

卸载停止并移除服务、专用规则和安装目录内的程序。**完整保留** `%ProgramData%\HomeInventoryHub` 中的数据库 `inventory.sqlite`、原图目录 `media` 和主机身份 `identity.pem`。配对授权也会保留。升级时先卸载，在服务停止期间备份整个数据目录，再用新版 EXE 和原端口安装。备份包含主机私钥，请限制访问权限。
