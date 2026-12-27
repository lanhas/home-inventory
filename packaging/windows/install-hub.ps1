#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExePath,
    [Parameter(Mandatory)][ipaddress]$LanIP,
    [switch]$FirstIdentity,
    [ValidateRange(1, 65535)][int]$Port = 8443
)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use a 64-bit administrator PowerShell window.' }

$name = 'HomeInventoryHub'
$rule = 'HomeInventoryHub-TCP'
$bin = Join-Path $env:ProgramFiles $name
$exe = Join-Path $bin 'homehub.exe'
$data = Join-Path $env:ProgramData $name
$sc = Join-Path $env:SystemRoot 'System32\sc.exe'
$source = Get-Item -LiteralPath $ExePath
if ($source.PSIsContainer -or $source.Extension -ne '.exe') { throw 'Specify the Windows homehub.exe build.' }
if ((Get-Service -Name $name -ErrorAction SilentlyContinue) -or
    (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $exe)) {
    throw 'An installation already exists. Check it and run uninstall-hub.ps1 before reinstalling.'
}

$addr = $LanIP.IPAddressToString
if ($addr -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') {
    throw 'Choose the RFC1918 IPv4 address of the physical home adapter.'
}
$ips = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $addr -AddressState Preferred)
if ($ips.Count -ne 1 -or -not (Get-NetAdapter -InterfaceIndex $ips[0].InterfaceIndex).HardwareInterface) {
    throw 'Expected one physical home adapter.'
}
$ip = $ips[0]
# LocalSubnet alone can include networks on other adapters, including VPNs.
$bytes = $LanIP.GetAddressBytes()
for ($i = 0; $i -lt 4; $i++) {
    $bits = [Math]::Min(8, [Math]::Max(0, [int]$ip.PrefixLength - 8 * $i))
    $bytes[$i] = $bytes[$i] -band (255 -shl (8 - $bits))
}
$subnet = ($bytes -join '.') + '/' + $ip.PrefixLength
if ((Get-NetConnectionProfile -InterfaceIndex $ip.InterfaceIndex).NetworkCategory -ne 'Private') {
    Write-Warning 'Home adapter is not Private. The inbound rule will remain inactive on this network.'
}
if (Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { $_.Enabled -ne 'True' -or $_.DefaultInboundAction -eq 'Allow' }) {
    throw 'Expected an enabled firewall with default inbound blocking.'
}
if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) {
    throw "TCP $Port is already in use."
}
$identityFile = Join-Path $data 'identity.pem'
if (-not $FirstIdentity -and -not (Test-Path -LiteralPath $identityFile -PathType Leaf)) {
    throw 'Missing identity. Restore the backup, or use -FirstIdentity only for the very first install.'
}
if (-not (Test-Path -LiteralPath $data -PathType Container)) { throw 'Existing household required.' }
# Do not follow a pre-existing junction or reuse an unrelated ProgramData tree.
foreach ($path in @($bin, $data)) {
    $folder = [IO.Directory]::CreateDirectory($path)
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected redirect at $path" }
    $owner = (Get-Acl -LiteralPath $path).GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($owner -notin @('S-1-5-18', 'S-1-5-32-544', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)) {
        throw "Unexpected directory owner at $path"
    }
}

$backup = & (Join-Path $PSScriptRoot 'backup-hub.ps1') -ExePath $source.FullName
Write-Output "Verified offline backup: $backup"
$priorAcl = Get-Acl -LiteralPath $data
$existingIdentity = Test-Path -LiteralPath $identityFile -PathType Leaf
$command = '"{0}" serve -data "{1}" -listen {2}:{3} -require-existing' -f $exe, $data, $addr, $Port
if ($existingIdentity) { $command += ' -require-identity' }
$copied = $registered = $opened = $false
try {
    [IO.File]::Copy($source.FullName, $exe, $false)
    $copied = $true
    # Pass the complete quoted command as a single CIM string, including spaced paths.
    $config = @{
        Name = $name; DisplayName = 'Home Inventory Hub'
        PathName = $command
        StartName = 'NT AUTHORITY\LocalService'; StartMode = 'Manual'
        ServiceType = [byte]16; ErrorControl = [byte]1; DesktopInteract = $false
    }
    $result = Invoke-CimMethod -ClassName Win32_Service -MethodName Create -Arguments $config
    if ($result.ReturnValue -ne 0) { throw "Service creation failed: $($result.ReturnValue)" }
    $registered = $true

    # Add this specific service SID to LocalService's token before the first start.
    & $sc sidtype $name unrestricted | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not enable the service SID.' }
    & $sc failure $name reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not configure crash recovery.' }
    & $sc failureflag $name 1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not configure error recovery.' }
    $identity = [Security.Principal.NTAccount]::new('NT SERVICE', $name)
    $sid = $identity.Translate([Security.Principal.SecurityIdentifier])
    $acl = Get-Acl -LiteralPath $data
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($old in $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        $acl.RemoveAccessRuleSpecific($old)
    }
    $rights = @{ 'S-1-5-18' = 'FullControl'; 'S-1-5-32-544' = 'FullControl' }
    $rights[$sid.Value] = 'Modify'
    foreach ($id in $rights.Keys) {
        $principal = [Security.Principal.SecurityIdentifier]::new($id)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $principal, $rights[$id], 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    Set-Acl -LiteralPath $data -AclObject $acl

    Start-Service -Name $name
    (Get-Service -Name $name).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    if (-not (Test-Path -LiteralPath $identityFile -PathType Leaf)) { throw 'No host identity.' }
    if (-not $existingIdentity) {
        # Permit identity creation once. All subsequent launches must preserve it.
        $command += ' -require-identity'
        $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
        $result = Invoke-CimMethod -InputObject $service -MethodName Change -Arguments @{ PathName = $command }
        if ($result.ReturnValue -ne 0) { throw 'Could not lock the host identity.' }
    }
    $firewall = @{
        Name = $rule; DisplayName = 'Home Inventory Hub (private LAN)'
        Profile = 'Private'; RemoteAddress = $subnet; Direction = 'Inbound'
        InterfaceAlias = $ip.InterfaceAlias; LocalAddress = $addr
        Protocol = 'TCP'; LocalPort = $Port; Program = $exe; Service = $name
        Action = 'Allow'; EdgeTraversalPolicy = 'Block'; Enabled = 'True'
    }
    New-NetFirewallRule @firewall | Out-Null
    $opened = $true
    Set-Service -Name $name -StartupType Automatic
    Write-Output "HomeInventoryHub is running at https://$($addr):$Port. Data: $data"
} catch {
    $failure = $_
    # Roll back only resources created here. Preserve all household data.
    if ($opened) { Remove-NetFirewallRule -Name $rule -ErrorAction Continue }
    if ($registered) {
        Stop-Service -Name $name -ErrorAction Continue
        & $sc delete $name | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Warning 'Check service removal in services.msc.' }
        # Do not restore a permissive inherited ACL over a newly generated private key.
        if ($existingIdentity -or -not (Test-Path -LiteralPath $identityFile)) {
            Set-Acl -LiteralPath $data -AclObject $priorAcl -ErrorAction Continue
        }
    }
    if ($copied) { Remove-Item -LiteralPath $exe -ErrorAction Continue }
    throw $failure
}
