#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ipaddress]$LanIP,
    [ValidateRange(1,65535)][int]$Port = 8443,
    [switch]$ExerciseRestart,
    [string]$Python = 'python.exe'
)
$ErrorActionPreference = 'Stop'
$name = 'HomeInventoryHub'
$addr = $LanIP.IPAddressToString
$data = Join-Path $env:ProgramData $name
$exe = Join-Path $env:ProgramFiles 'HomeInventoryHub\homehub.exe'
$db = Join-Path $data 'inventory.sqlite'
$identity = Join-Path $data 'identity.pem'
$command = '"{0}" serve -data "{1}" -listen {2}:{3} -require-existing -require-identity' -f $exe, $data, $addr, $Port
$certificateHash = (Get-FileHash -LiteralPath $identity).Hash
function Get-HubDatabaseHash {
    # The live service has a writable SQLite handle. Do not deny its share mode.
    $stream = [IO.File]::Open($db, 'Open', 'Read', 'ReadWrite, Delete')
    try { (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
    finally { $stream.Dispose() }
}

function Test-RunningHub {
    (Get-Service -Name $name).WaitForStatus('Running', [TimeSpan]::FromSeconds(35))
    $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
    if ($svc.StartMode -ne 'Auto' -or $svc.StartName -ne 'NT AUTHORITY\LocalService' -or
        $svc.PathName -ne $command -or $svc.DesktopInteract) {
        throw 'Unexpected service configuration.'
    }
    $socket = @(Get-NetTCPConnection -OwningProcess $svc.ProcessId -State Listen)
    if ($socket.Count -ne 1 -or $socket[0].LocalPort -ne $Port -or $socket[0].LocalAddress -ne $addr) {
        throw 'Unexpected listener for HomeInventoryHub.'
    }
    Write-Output "Running automatic LocalService, PID=$($svc.ProcessId), $($addr):$Port"
    & $exe check-db -data $data
    if ($LASTEXITCODE -ne 0) { throw 'Database validation failed.' }
    if ($certificateHash -ne (Get-FileHash -LiteralPath $identity).Hash) { throw 'Host identity changed.' }
    & $Python -I (Join-Path $PSScriptRoot 'check-health.py') --data $data --host $addr --port $Port
    if ($LASTEXITCODE -ne 0) { throw 'TLS health check failed.' }
}

Test-RunningHub
if ($ExerciseRestart) {
    # Use during a maintenance window. No new devices or uploads during this check.
    $before = Get-HubDatabaseHash
    try {
        Stop-Service -Name $name
        (Get-Service -Name $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(35))
        Write-Output 'Stopped. Verifying a backup including the host identity.'
        $backup = & (Join-Path $PSScriptRoot 'backup-hub.ps1') -ExePath $exe
        Write-Output "Verified identity backup: $backup"
        if ($certificateHash -ne (Get-FileHash -LiteralPath (Join-Path $backup 'identity.pem')).Hash) {
            throw 'Identity backup mismatch.'
        }
    } finally {
        Start-Service -Name $name
    }
    Test-RunningHub
    Restart-Service -Name $name
    Test-RunningHub
    if ($before -ne (Get-HubDatabaseHash)) { throw 'Database changed during the maintenance window.' }
    Write-Output 'PASS stop/start/restart: database bytes and host identity unchanged.'
}

$rule = Get-NetFirewallRule -PolicyStore ActiveStore -Name 'HomeInventoryHub-TCP'
$net = $rule | Get-NetFirewallAddressFilter
$ports = $rule | Get-NetFirewallPortFilter
$adapter = $rule | Get-NetFirewallInterfaceFilter
$ip = Get-NetIPAddress -IPAddress $addr -AddressFamily IPv4 -AddressState Preferred
$profile = Get-NetConnectionProfile -InterfaceIndex $ip.InterfaceIndex
$bytes = $LanIP.GetAddressBytes()
$mask = @(0,0,0,0)
for ($i = 0; $i -lt 4; $i++) {
    $bits = [Math]::Min(8, [Math]::Max(0, [int]$ip.PrefixLength - 8 * $i))
    $mask[$i] = 255 -band (255 -shl (8 - $bits))
    $bytes[$i] = $bytes[$i] -band $mask[$i]
}
$network = $bytes -join '.'
$allowed = @("$network/$($ip.PrefixLength)", "$network/$($mask -join '.')")
if ($rule.Profile -ne 'Private' -or $rule.Enabled -ne 'True' -or $rule.Direction -ne 'Inbound' -or
    $rule.Action -ne 'Allow' -or $rule.EdgeTraversalPolicy -ne 'Block' -or
    $ports.Protocol -ne 'TCP' -or $ports.LocalPort -ne "$Port" -or
    $net.LocalAddress -ne $addr -or $adapter.InterfaceAlias -ne $ip.InterfaceAlias -or
    @($net.RemoteAddress).Count -ne 1 -or @($net.RemoteAddress)[0] -notin $allowed -or
    ($rule | Get-NetFirewallServiceFilter).Service -ne $name -or
    ($rule | Get-NetFirewallApplicationFilter).Program -ne $exe) {
    throw 'Check effective firewall policy.'
}
Write-Output "Firewall Private TCP $Port, interface=$($ip.InterfaceAlias), source=$($net.RemoteAddress), current profile=$($profile.NetworkCategory)"
if ($profile.NetworkCategory -ne 'Private') { Write-Warning 'This connection does not activate the Private firewall rule.' }
& "$env:SystemRoot\System32\sc.exe" qfailure $name
if ($LASTEXITCODE -ne 0) { throw 'Cannot query recovery actions.' }
& "$env:SystemRoot\System32\sc.exe" qfailureflag $name
if ($LASTEXITCODE -ne 0) { throw 'Cannot query failure flag.' }
