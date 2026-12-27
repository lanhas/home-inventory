#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use a 64-bit administrator PowerShell window.' }

$name = 'HomeInventoryHub'
$bin = Join-Path $env:ProgramFiles $name
$exe = Join-Path $bin 'homehub.exe'
$data = Join-Path $env:ProgramData $name
$db = Join-Path $data 'inventory.sqlite'
$identity = Join-Path $data 'identity.pem'
$source = Join-Path $PSScriptRoot 'homehub.exe'
$backupScript = Join-Path $PSScriptRoot 'backup-hub.ps1'
foreach ($path in @($bin, $exe, $data, $db, $identity, $source, $backupScript)) {
    if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Unexpected redirect at $path"
    }
}
if ($source -eq $exe) { throw 'Extract the complete package to a separate directory.' }
$version = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION.txt') -Raw).Trim()
$manifest = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'SHA256SUMS.txt') -Raw).Trim()
if ($version -notmatch '^\d+\.\d+\.\d+$' -or $manifest -notmatch '^([a-f0-9]{64})  homehub\.exe$') {
    throw 'Invalid homehub package metadata.'
}
$expected = $Matches[1]

function Assert-HubBuild([string]$Path) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $expected) {
        throw 'Unexpected homehub.exe checksum.'
    }
    $actual = & $Path version
    if ($LASTEXITCODE -ne 0 -or $actual -ne $version) { throw 'Unexpected homehub.exe version.' }
}

function Get-InstalledHubVersion {
    # Creation-only builds did not have a version command.
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $actual = & $exe version 2>$null
    if ($LASTEXITCODE -eq 0) { return [version]$actual }
}

$stamp = [guid]::NewGuid().ToString('N')
$stage = Join-Path $bin "upgrade-$stamp.exe"
$previous = Join-Path $bin "homehub-$stamp.bak"
$lock = [IO.FileStream]::new((Join-Path $bin 'upgrade.lock'), [IO.FileMode]::CreateNew,
    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose)
$stopped = $swapped = $started = $false
try {
    $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
    $prefix = [regex]::Escape(('"{0}" serve -data "{1}" -listen ' -f $exe, $data))
    $binding = '((?:[0-9]{1,3}\.){3}[0-9]{1,3}):([0-9]+) -require-existing -require-identity$'
    if (-not $svc -or $svc.StartName -ne 'NT AUTHORITY\LocalService' -or
        $svc.StartMode -ne 'Auto' -or $svc.State -notin @('Running', 'Stopped') -or
        $svc.PathName -notmatch ('^' + $prefix + $binding)) {
        throw 'Expected an existing standard HomeInventoryHub service with a fixed database and identity.'
    }
    $addr = $Matches[1]
    $port = [int]$Matches[2]
    $wasRunning = $svc.State -eq 'Running'
    [IO.File]::Copy($source, $stage, $false)
    Assert-HubBuild $stage
    $oldHash = (Get-FileHash -LiteralPath $exe).Hash
    if ($oldHash -eq $expected) {
        Write-Output "HomeInventoryHub $version already installed. Service state unchanged."
        return
    }
    if ((Get-InstalledHubVersion) -gt [version]$version) { throw 'Refusing to downgrade HomeInventoryHub.' }

    if ($wasRunning) {
        Stop-Service -Name $name
        (Get-Service -Name $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(35))
    }
    $stopped = $true
    $backup = & $backupScript -ExePath $stage
    $originalIdentity = (Get-FileHash -LiteralPath (Join-Path $backup 'identity.pem')).Hash
    $originalDB = (Get-FileHash -LiteralPath (Join-Path $backup 'inventory.sqlite')).Hash
    Write-Output "Verified offline backup: $backup"
    if ($originalIdentity -ne (Get-FileHash -LiteralPath $identity).Hash -or
        $originalDB -ne (Get-FileHash -LiteralPath $db).Hash) {
        throw 'Data changed during backup. Pause all writers before retrying.'
    }

    # Atomic replacement on the same NTFS volume. Keep the service, ACLs,
    # listener, recovery settings, firewall and the whole data tree in place.
    [IO.File]::Replace($stage, $exe, $previous)
    $swapped = $true
    Assert-HubBuild $exe
    Start-Service -Name $name
    (Get-Service -Name $name).WaitForStatus('Running', [TimeSpan]::FromSeconds(35))
    $started = $true
    $running = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
    $listener = @(Get-NetTCPConnection -OwningProcess $running.ProcessId -State Listen)
    if ($running.PathName -ne $svc.PathName -or $listener.Count -ne 1 -or
        $listener[0].LocalAddress -ne $addr -or $listener[0].LocalPort -ne $port -or
        $originalIdentity -ne (Get-FileHash -LiteralPath $identity).Hash) {
        throw 'Check the service listener and original identity before resuming sync.'
    }
    & $exe check-db -data $data
    if ($LASTEXITCODE -ne 0) { throw 'Database validation failed.' }
    Write-Output "HomeInventoryHub $version running. Previous executable: $previous"
    Write-Output "Verify HTTPS with: .\test-hub.ps1 -LanIP $addr -Port $port"
} catch {
    $failure = $_
    # Never revert data. Only restore the previous executable before a
    # successful start and if the offline database and identity are unchanged.
    if ($stopped -and -not $started -and (Get-Service -Name $name).Status -eq 'Stopped') {
        if ($swapped -and -not (Test-Path -LiteralPath "$db-journal") -and
            -not (Test-Path -LiteralPath "$db-wal") -and -not (Test-Path -LiteralPath "$db-shm") -and
            $originalDB -eq (Get-FileHash -LiteralPath $db).Hash -and
            $originalIdentity -eq (Get-FileHash -LiteralPath $identity).Hash -and
            $oldHash -eq (Get-FileHash -LiteralPath $previous).Hash) {
            [IO.File]::Replace($previous, $exe, $stage)
        }
        if ($wasRunning -and $oldHash -eq (Get-FileHash -LiteralPath $exe).Hash) {
            Start-Service -Name $name
        }
    }
    throw $failure
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -ErrorAction Continue }
    $lock.Dispose()
}
