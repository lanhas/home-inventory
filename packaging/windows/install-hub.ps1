#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExePath,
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

# Do not follow a pre-existing junction or reuse a user-owned ProgramData tree.
foreach ($path in @($bin, $data)) {
    $folder = [IO.Directory]::CreateDirectory($path)
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected redirect at $path" }
    $owner = (Get-Acl -LiteralPath $path).GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($owner -notin @('S-1-5-18', 'S-1-5-32-544', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)) {
        throw "Unexpected directory owner at $path"
    }
}

$copied = $registered = $opened = $false
try {
    [IO.File]::Copy($source.FullName, $exe, $false)
    $copied = $true
    # Pass the complete quoted command as a single CIM string, including spaced paths.
    $config = @{
        Name = $name; DisplayName = 'Home Inventory Hub'
        PathName = '"{0}" serve -data "{1}" -listen :{2}' -f $exe, $data, $Port
        StartName = 'NT AUTHORITY\LocalService'; StartMode = 'Manual'
        ServiceType = [byte]16; ErrorControl = [byte]1; DesktopInteract = $false
    }
    $result = Invoke-CimMethod -ClassName Win32_Service -MethodName Create -Arguments $config
    if ($result.ReturnValue -ne 0) { throw "Service creation failed: $($result.ReturnValue)" }
    $registered = $true

    # Add this specific service SID to LocalService's token before the first start.
    & $sc sidtype $name unrestricted | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not enable the service SID.' }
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

    $firewall = @{
        Name = $rule; DisplayName = 'Home Inventory Hub (private LAN)'
        Profile = 'Private'; RemoteAddress = 'LocalSubnet'; Direction = 'Inbound'
        Protocol = 'TCP'; LocalPort = $Port; Program = $exe; Service = $name
        Action = 'Allow'; EdgeTraversalPolicy = 'Block'; Enabled = 'True'
    }
    New-NetFirewallRule @firewall | Out-Null
    $opened = $true
    Start-Service -Name $name
    (Get-Service -Name $name).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    Set-Service -Name $name -StartupType Automatic
    Write-Output "HomeInventoryHub is running on TCP $Port. Data: $data"
} catch {
    $failure = $_
    # Roll back only resources created here. Preserve all household data.
    if ($opened) { Remove-NetFirewallRule -Name $rule -ErrorAction Continue }
    if ($registered) {
        Stop-Service -Name $name -ErrorAction Continue
        & $sc delete $name | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Warning 'Check service removal in services.msc.' }
    }
    if ($copied) { Remove-Item -LiteralPath $exe -ErrorAction Continue }
    throw $failure
}
