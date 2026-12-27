#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use a 64-bit administrator PowerShell window.' }

$name = 'HomeInventoryHub'
$rule = 'HomeInventoryHub-TCP'
$bin = Join-Path $env:ProgramFiles $name
$exe = Join-Path $bin 'homehub.exe'
$data = Join-Path $env:ProgramData $name
$service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
$prefix = [regex]::Escape(('"{0}" serve -data "{1}" -listen ' -f $exe, $data))
$listener = '(?:(?:[0-9]{1,3}\.){3}[0-9]{1,3})?:[0-9]+(?: -require-existing)?(?: -require-identity)?$'
if ($service -and $service.PathName -notmatch ('^' + $prefix + $listener)) { throw 'Unexpected service command. No changes made.' }
if ($service) {
    Stop-Service -Name $name
    (Get-Service -Name $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
}
if (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue) {
    Remove-NetFirewallRule -Name $rule
}
if ($service) {
    & (Join-Path $env:SystemRoot 'System32\sc.exe') delete $name | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not unregister HomeInventoryHub.' }
}
if (Test-Path -LiteralPath $exe -PathType Leaf) { Remove-Item -LiteralPath $exe }
if ((Test-Path -LiteralPath $bin -PathType Container) -and -not (Get-ChildItem -LiteralPath $bin -Force)) {
    [IO.Directory]::Delete($bin)
}
Write-Output "HomeInventoryHub removed. Household data and device bindings preserved at $data"
