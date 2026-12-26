# 家有 · Windows 建库与验证交接

目标是在家庭 Windows x64 台式机上建立并核对 SQLite 主库，再验证 Windows 客户端。首步只建库和验库，无须安装服务或开放端口。后续需要给其他设备提供同步时再启用服务。

## 1. 拉取代码

使用有权访问私有仓库的 GitHub 账号。新目录运行以下命令。已有工作副本先检查本地改动，再使用 `git pull --ff-only` 更新 main，保留本机修改。

```powershell
git clone https://github.com/lanhas/home-inventory.git
Set-Location .\home-inventory
git status -sb
git rev-parse HEAD
```

## 2. 建立家庭主库

使用 64 位管理员 PowerShell，从仓库根目录运行。此步骤只依赖仓库内的 Windows 主机包，不需要另装 SQLite、Flutter、Python 或 Go。包由 macOS 交叉编译，尚未签名。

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
if (-not (Test-Path -LiteralPath $db)) {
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
