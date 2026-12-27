#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param([string]$ExePath = "$env:ProgramFiles\HomeInventoryHub\homehub.exe")
$ErrorActionPreference = 'Stop'
$data = Join-Path $env:ProgramData 'HomeInventoryHub'
$db = Join-Path $data 'inventory.sqlite'
$base = Join-Path $env:ProgramData 'HomeInventoryHub-Backups'
$service = Get-Service -Name 'HomeInventoryHub' -ErrorAction SilentlyContinue
if ($service -and $service.Status -ne 'Stopped') { throw 'Stop HomeInventoryHub before copying the household.' }
if (-not (Test-Path -LiteralPath $db -PathType Leaf) -or
    -not (Test-Path -LiteralPath (Join-Path $data 'media') -PathType Container)) {
    throw 'Expected an existing database and media directory.'
}

function Assert-HubPath([string]$Path) {
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Refusing to follow a redirect at $Path"
    }
}
function Copy-HubTree([string]$From, [string]$To) {
    foreach ($item in Get-ChildItem -LiteralPath $From -Force) {
        Assert-HubPath $item.FullName
        $dest = Join-Path $To $item.Name
        if ($item.PSIsContainer) {
            [IO.Directory]::CreateDirectory($dest) | Out-Null
            Copy-HubTree $item.FullName $dest
        } else {
            [IO.File]::Copy($item.FullName, $dest, $false)
            if ((Get-FileHash -LiteralPath $item.FullName).Hash -ne (Get-FileHash -LiteralPath $dest).Hash) {
                throw 'Backup file verification failed.'
            }
        }
    }
}

Assert-HubPath $data
Assert-HubPath $db
Assert-HubPath (Join-Path $data 'media')
& $ExePath check-db -data $data | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Existing database failed validation.' }
[IO.Directory]::CreateDirectory($base) | Out-Null
Assert-HubPath $base
$owner = (Get-Acl -LiteralPath $base).GetOwner([Security.Principal.SecurityIdentifier]).Value
if ($owner -notin @('S-1-5-18', 'S-1-5-32-544', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)) {
    throw 'Unexpected backup directory owner.'
}
$backup = Join-Path $base (Get-Date -Format 'yyyyMMdd-HHmmss-fff')
$acl = [Security.AccessControl.DirectorySecurity]::new()
$acl.SetAccessRuleProtection($true, $false)
foreach ($id in 'S-1-5-18','S-1-5-32-544') {
    $principal = [Security.Principal.SecurityIdentifier]::new($id)
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $principal, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
}
New-Item -Path $backup -ItemType Directory | Out-Null
Set-Acl -LiteralPath $backup -AclObject $acl
# The stopped hub uses DELETE journaling. Refuse an active writer or hot journal.
$guard = [IO.File]::Open($db, 'Open', 'Read', 'Read')
try {
    foreach ($suffix in '-journal','-wal','-shm') {
        if (Test-Path -LiteralPath "$db$suffix") { throw 'Unexpected SQLite sidecar. Inspect before deployment.' }
    }
    Copy-HubTree $data $backup
} finally {
    $guard.Dispose()
}
& $ExePath check-db -data $backup | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Backup did not pass validation.' }
Write-Output $backup
