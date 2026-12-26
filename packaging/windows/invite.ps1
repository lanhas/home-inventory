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
$prefix = [regex]::Escape(('"{0}" serve -data "{1}" -listen :' -f $exe, $data))
if ($service.PathName -notmatch ('^' + $prefix + '([0-9]+)$')) { throw 'Unexpected service command.' }
$port = $Matches[1]

$addr = $LanIP.IPAddressToString
$ip = Get-NetIPAddress -AddressFamily IPv4 -IPAddress $addr -AddressState Preferred -ErrorAction SilentlyContinue
$private = (Get-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue).InterfaceIndex
if (-not $ip -or $private -notcontains $ip.InterfaceIndex -or [ipaddress]::IsLoopback($LanIP)) {
    throw 'Use the IPv4 address of this computer on its private home network.'
}
# Emit only the single-use invitation, never persist it to a file.
& $exe invite -data $data -address ("https://{0}:{1}" -f $addr, $port)
if ($LASTEXITCODE -ne 0) { throw 'Could not issue an invitation.' }
