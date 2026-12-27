#Requires -Version 7.2
#Requires -RunAsAdministrator
# Manual CI only. Never install over a real service or access a household.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or [Environment]::OSVersion.Version.Build -ne 20348 -or
    -not [Environment]::Is64BitProcess -or $env:GITHUB_ACTIONS -cne 'true' -or
    $env:JIAYOU_RUNNER -cne 'github-hosted' -or $env:RUNNER_OS -cne 'Windows' -or
    $env:GITHUB_REPOSITORY -cne 'lanhas/home-inventory' -or $env:GITHUB_REF -cne 'refs/heads/main' -or
    $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or $env:GH_TOKEN -or $env:GITHUB_TOKEN -or
    -not [IO.Path]::IsPathFullyQualified($env:RUNNER_TEMP)) {
    throw 'Only the GitHub-hosted windows-2022 dispatch job may run this test.'
}

$name = 'HomeInventoryHub'
$systemBin = $env:ProgramFiles
$systemData = $env:ProgramData
if ((Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'") -or
    (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$name") -or
    (Test-Path -LiteralPath (Join-Path $systemBin $name)) -or
    (Test-Path -LiteralPath (Join-Path $systemData $name)) -or
    (Test-Path -LiteralPath (Join-Path $systemData "$name-Backups"))) {
    throw 'Existing installation or household. Refusing to continue.'
}
$root = Split-Path -Parent $PSScriptRoot
$old = Join-Path $root 'baseline'
$commit = git -C $old rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $commit -cne 'c2362349614f9c8540a3327294d69e50d468e40c') {
    throw 'Unexpected v0.4.0 tag.'
}
$work = Join-Path $env:RUNNER_TEMP ('hub-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$python = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
$sc = Join-Path $env:SystemRoot 'System32\sc.exe'

function Expand-HubPackage([string]$Checkout, [string]$Label) {
    $zip = Join-Path $Checkout 'dist\homehub-windows-x64.zip'
    $hash = (Get-FileHash -LiteralPath $zip).Hash
    if ($hash -ne (Get-Content -LiteralPath "$zip.sha256" -Raw).Trim() -or
        ($Label -eq 'old' -and $hash -ne '140296187c0ba1b7b7886b39ba878c315d3cae60d051ae28fd7eb2d3ecc5d2b8')) {
        throw "Unexpected $Label package checksum."
    }
    Write-Host "Verified $Label ZIP SHA256 $hash"
    $folder = Join-Path $work $Label
    Expand-Archive -LiteralPath $zip -DestinationPath $folder
    return $folder
}
$before = Expand-HubPackage $old 'old'
$after = Expand-HubPackage $root 'new'
$upgrade = Join-Path $after 'upgrade-hub.ps1'
$newExe = Join-Path $after 'homehub.exe'
if ((& $newExe version) -ne '0.5.0' -or $LASTEXITCODE -ne 0) { throw 'Expected homehub 0.5.0.' }

function Get-FileDigest([string]$File) {
    # Permit the live SQLite writer to keep its existing handle.
    $stream = [IO.File]::Open($File, 'Open', 'Read', 'ReadWrite, Delete')
    try { (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
    finally { $stream.Dispose() }
}

function Test-HubHealth([string]$Package) {
    & $python -I -B (Join-Path $Package 'check-health.py') --data $data --host 127.0.0.1 --port $port
    if ($LASTEXITCODE -ne 0) { throw 'Pinned loopback health check failed.' }
}

function Assert-HouseholdCopy([string]$Folder) {
    $photos = @(Get-ChildItem -LiteralPath (Join-Path $Folder 'media') -File)
    if ((Get-FileDigest (Join-Path $Folder 'inventory.sqlite')) -ne $dbHash -or
        (Get-FileDigest (Join-Path $Folder 'identity.pem')) -ne $identityHash -or
        $photos.Count -ne 1 -or $photos[0].Name -ne $photoHash -or
        (Get-FileDigest $photos[0].FullName) -ne $photoHash) {
        throw 'Changed household, identity or photo.'
    }
}

# The real installer needs a physical LAN adapter and creates firewall rules.
# Register its LocalService command on loopback only, with isolated roots.
$created = $false
try {
    $env:ProgramFiles = Join-Path $work 'Program Files'
    $env:ProgramData = Join-Path $work 'ProgramData'
    $bin = Join-Path $env:ProgramFiles $name
    $data = Join-Path $env:ProgramData $name
    $backups = Join-Path $env:ProgramData "$name-Backups"
    $exe = Join-Path $bin 'homehub.exe'
    New-Item -ItemType Directory -Path $bin, $data | Out-Null
    [IO.File]::Copy((Join-Path $before 'homehub.exe'), $exe, $false)
    $oldHash = Get-FileDigest $exe
    & $exe init-db -data $data
    if ($LASTEXITCODE -ne 0) { throw 'Cannot initialize the temporary v0.4.0 household.' }

    $socket = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $socket.Start()
    try { $port = $socket.LocalEndpoint.Port } finally { $socket.Stop() }
    $command = '"{0}" serve -data "{1}" -listen 127.0.0.1:{2} -require-existing' -f $exe, $data, $port
    $locked = $command + ' -require-identity'
    $config = @{
        Name = $name; DisplayName = 'Jiayou disposable CI hub'; PathName = $command
        StartName = 'NT AUTHORITY\LocalService'; StartMode = 'Automatic'
        ServiceType = [byte]16; ErrorControl = [byte]1; DesktopInteract = $false
    }
    $result = Invoke-CimMethod -ClassName Win32_Service -MethodName Create -Arguments $config
    if ($result.ReturnValue -ne 0) { throw "Service registration failed: $($result.ReturnValue)" }
    $created = $true
    & $sc sidtype $name unrestricted
    if ($LASTEXITCODE -ne 0) { throw 'Cannot enable the temporary service SID.' }
    $account = [Security.Principal.NTAccount]::new('NT SERVICE', $name)
    $sid = $account.Translate([Security.Principal.SecurityIdentifier])
    foreach ($path in @($bin, $data)) {
        $rights = if ($path -eq $bin) { 'ReadAndExecute' } else { 'Modify' }
        $acl = Get-Acl -LiteralPath $path
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid, $rights, 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        Set-Acl -LiteralPath $path -AclObject $acl
    }
    Start-Service -Name $name
    (Get-Service -Name $name).WaitForStatus('Running', [TimeSpan]::FromSeconds(35))
    $legacy = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
    $result = Invoke-CimMethod -InputObject $legacy -MethodName Change -Arguments @{ PathName = $locked }
    if ($result.ReturnValue -ne 0) { throw 'Cannot preserve the original identity.' }
    Test-HubHealth $before

    # Pair and commit one photo-backed item via the old service. Synthetic
    # credentials exist only in the Python process and never enter CI output.
    @'
import base64, hashlib, http.client, json, pathlib, socket, ssl, subprocess, sys, uuid
exe, data, port = sys.argv[1:]
address = "https://127.0.0.1:" + port
raw = subprocess.check_output([exe, "invite", "-data", data, "-address", address]).strip()
assert raw.startswith(b"jia1.")
pair = json.loads(base64.urlsafe_b64decode(raw[5:] + b"==="))
pem = pathlib.Path(data, "identity.pem").read_text().split("-----END CERTIFICATE-----")[0] + "-----END CERTIFICATE-----\n"
assert hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest() == pair["pin"]
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.load_verify_locations(cadata=pem)
headers = {}
def request(method, path, body=None):
    with socket.create_connection(("127.0.0.1", int(port)), timeout=10) as sock:
        with ctx.wrap_socket(sock, server_hostname="homehub.local") as tls:
            client = http.client.HTTPSConnection("homehub.local", context=ctx)
            client.sock = tls
            binary = isinstance(body, bytes)
            if body is not None and not binary:
                body = json.dumps(body).encode()
            client.request(method, path, body, {**headers, "Content-Type": "image/png" if binary else "application/json"})
            reply = client.getresponse()
            assert reply.status in (200, 204), reply.status
            return json.loads(reply.read() or b"{}")
device = request("POST", "/v1/pair", {"invite": pair["invite"], "device_name": "windows"})
headers["Authorization"] = "Bearer " + device["token"]
status = request("GET", "/v1/sync/status")
assert status["latest_seq"] == 0 and not status.get("supports_edits")
photo = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
digest = hashlib.sha256(photo).hexdigest()
request("PUT", "/v1/media/" + digest, photo)
item = dict(id=str(uuid.uuid4()), name="Test scarf", category="CI", subcategory="Test", location="Drawer", tags=[],
            purchased_on="", photo_hash=digest, created_at="2026-12-20T03:00:00.000Z")
ack = request("POST", "/v1/sync/operations", dict(family_id=status["family_id"], epoch=status["epoch"],
              op_id=str(uuid.uuid4()), base_rev=0, item=item))
assert ack["seq"] == ack["revision"] == 1
print("PASS old service: temporary pairing, one item, location and photo")
'@ | & $python -I -B - $exe $data $port
    if ($LASTEXITCODE -ne 0) { throw 'Cannot seed the old household.' }

    $dbHash = Get-FileDigest (Join-Path $data 'inventory.sqlite')
    $identityHash = Get-FileDigest (Join-Path $data 'identity.pem')
    $photoHash = (Get-ChildItem -LiteralPath (Join-Path $data 'media') -File).Name
    Assert-HouseholdCopy $data
    foreach ($attempt in 1, 2) {
        & $upgrade
        $running = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
        if ($running.State -ne 'Running' -or $running.PathName -ne $locked -or
            $running.StartMode -ne 'Auto' -or $running.StartName -ne $config.StartName -or
            (Get-FileDigest $exe) -ne (Get-FileDigest $newExe) -or (& $exe version) -ne '0.5.0') {
            throw 'Unexpected upgraded service or executable.'
        }
        $copies = @(Get-ChildItem -LiteralPath $backups -Directory)
        $previous = @(Get-ChildItem -LiteralPath $bin -Filter 'homehub-*.bak' -File)
        if ($copies.Count -ne 1 -or $previous.Count -ne 1 -or
            (Get-FileDigest $previous[0].FullName) -ne $oldHash) {
            throw 'Expected exactly one offline backup and one original executable.'
        }
        Assert-HouseholdCopy $copies[0].FullName
        Assert-HouseholdCopy $data
        Test-HubHealth $after
        if ($attempt -eq 1) {
            if ($legacy.ProcessId -eq $running.ProcessId) { throw 'Old process not replaced.' }
            $newProcess = $running.ProcessId
            $backupPath = $copies[0].FullName
            Write-Output 'PASS upgraded LocalService, verified original database, media, TLS identity and backup.'
        } elseif ($newProcess -ne $running.ProcessId -or $backupPath -ne $copies[0].FullName) {
            throw 'Repeated upgrade restarted the service or replaced the backup.'
        }
    }
    Write-Output 'PASS repeat upgrade: same PID, same backup, unchanged data.'
} finally {
    $env:ProgramFiles = $systemBin
    $env:ProgramData = $systemData
    if ($created) {
        $owned = Get-CimInstance -ClassName Win32_Service -Filter "Name='$name'"
        if ($owned.PathName -notin @($command, $locked)) { throw 'Unexpected service owner. Refusing cleanup.' }
        Stop-Service -Name $name
        (Get-Service -Name $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(35))
        & $sc delete $name
        if ($LASTEXITCODE -ne 0) { throw 'Cannot remove temporary service.' }
    }
    # The hosted runner removes its private RUNNER_TEMP after the job.
}
