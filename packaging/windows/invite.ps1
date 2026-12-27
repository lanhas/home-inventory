#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param([Parameter(Mandatory)][ipaddress]$LanIP)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use a 64-bit administrator PowerShell window.' }

$name = 'HomeInventoryHub'
$exe = Join-Path $env:ProgramFiles 'HomeInventoryHub\homehub.exe'
$data = Join-Path $env:ProgramData $name
$service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
if ($service.State -ne 'Running') { throw 'Start HomeInventoryHub before inviting a device.' }
$prefix = [regex]::Escape(('"{0}" serve -data "{1}" -listen ' -f $exe, $data))
$listener = '((?:[0-9]{1,3}\.){3}[0-9]{1,3})?:([0-9]+)(?: -require-existing)?(?: -require-identity)?$'
if ($service.PathName -notmatch ('^' + $prefix + $listener)) { throw 'Unexpected service command.' }
$bind = $Matches[1]
$port = [int]$Matches[2]

$addr = $LanIP.IPAddressToString
if ($bind -and $bind -ne '0.0.0.0' -and $bind -ne $addr) {
    throw 'The service is not configured to listen on the selected LAN address.'
}
$ip = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $addr -AddressState Preferred -ErrorAction SilentlyContinue)
$private = (Get-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue).InterfaceIndex
if ($ip.Count -ne 1 -or $private -notcontains $ip[0].InterfaceIndex -or [ipaddress]::IsLoopback($LanIP)) {
    throw 'Use the IPv4 address of this computer on its private home network.'
}
$listening = Get-NetTCPConnection -State Listen -LocalPort $port -OwningProcess $service.ProcessId |
    Where-Object { $_.LocalAddress -in @('0.0.0.0', '::', $addr) }
if (-not $listening) { throw 'The service is not listening on the selected LAN address.' }
if (-not (Test-Path -LiteralPath (Join-Path $data 'identity.pem') -PathType Leaf)) {
    throw 'The existing host identity is missing.'
}
& $exe check-db -data $data | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Existing database failed validation.' }
# Emit only the single-use invitation, never persist it to a file.
& $exe invite -data $data -address ("https://{0}:{1}" -f $addr, $port)
if ($LASTEXITCODE -ne 0) { throw 'Could not issue an invitation.' }
