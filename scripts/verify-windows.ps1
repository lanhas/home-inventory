# Rebuild the Windows client and run the repository's isolated sync tests.
[CmdletBinding()]
param([string]$ToolsRoot)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$client = Join-Path $repo 'apps\client'
$release = Join-Path $client 'build\windows\x64\runner\Release'

# Flutter writes plugin metadata before it tries to create symbolic links.
# Reuse that metadata on machines where only NTFS junctions are available.
function New-WindowsPluginJunctions {
    $metadata = Get-Content -LiteralPath '.flutter-plugins-dependencies' -Raw -Encoding UTF8 | ConvertFrom-Json
    $cache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path $env:LOCALAPPDATA 'Pub\Cache' }
    $hosted = (Resolve-Path -LiteralPath (Join-Path $cache 'hosted\pub.dev')).Path
    $links = Join-Path $client 'windows\flutter\ephemeral\.plugin_symlinks'
    if (-not (Test-Path -LiteralPath $links)) {
        New-Item -ItemType Directory -Path $links | Out-Null
    }
    foreach ($plugin in $metadata.plugins.windows) {
        $name = $plugin.name
        $target = (Resolve-Path -LiteralPath $plugin.path).Path.TrimEnd('\')
        if ($name -notmatch '^[a-z0-9_]+$' -or (Split-Path $target -Parent) -ne $hosted -or
            (Split-Path $target -Leaf) -notlike "$name-*") {
            throw "Unexpected plugin path for $name"
        }
        $link = Join-Path $links $name
        if (-not (Test-Path -LiteralPath $link)) {
            New-Item -ItemType Junction -Path $link -Target $target | Out-Null
        }
        if ((Get-Item -LiteralPath $link -Force).Target -ne $target) {
            throw "Check existing plugin link for $name"
        }
    }
}

$scoped = @{
    Path = "$release;$env:Path"
    PYTHONUTF8 = '1'
    CMAKE_TLS_VERIFY = 'ON'
    FLUTTER_SUPPRESS_ANALYTICS = 'true'
    DART_SUPPRESS_ANALYTICS = 'true'
}
if ($ToolsRoot) {
    $tools = (Resolve-Path -LiteralPath $ToolsRoot).Path
    $scoped.Path = "$tools\go\bin;$tools\flutter\bin;$($scoped.Path)"
    $scoped.FLUTTER_ROOT = Join-Path $tools 'flutter'
    $scoped.PUB_CACHE = Join-Path $tools 'pub'
    $scoped.GOPATH = Join-Path $tools 'gopath'
    $scoped.GOCACHE = Join-Path $tools 'gocache'

    $msvc = Join-Path $tools 'atl\Contents\VC\Tools\MSVC'
    if (Test-Path -LiteralPath $msvc) {
        $versions = @(Get-ChildItem -LiteralPath $msvc -Directory)
        if ($versions.Count -ne 1) { throw 'Provide a single matching ATL toolset' }
        $atl = Join-Path $versions[0].FullName 'atlmfc'
        if (-not (Test-Path -LiteralPath "$atl\include\atlstr.h") -or
            -not (Test-Path -LiteralPath "$atl\lib\x64\atls.lib")) {
            throw 'Incomplete portable ATL headers or x64 library'
        }
        $scoped.CL = '/I"{0}\include" {1}' -f $atl, $env:CL
        $scoped.LINK = '/LIBPATH:"{0}\lib\x64" {1}' -f $atl, $env:LINK
    }
}

$previous = @{}
Push-Location -LiteralPath $client
try {
    foreach ($name in $scoped.Keys) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $scoped[$name], 'Process')
    }
    node.exe --experimental-strip-types (Join-Path $repo 'scripts\verify.ts') --build-web
    if ($LASTEXITCODE -ne 0) { throw 'TypeScript client build failed' }
    flutter.bat pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) {
        if (-not (Test-Path -LiteralPath '.flutter-plugins-dependencies')) {
            throw 'Flutter dependency resolution failed'
        }
        New-WindowsPluginJunctions
        flutter.bat pub get --enforce-lockfile
        if ($LASTEXITCODE -ne 0) { throw 'Check Flutter dependencies and plugin links' }
    }
    flutter.bat build windows --release --no-pub --target=lib/main.dart
    if ($LASTEXITCODE -ne 0) { throw 'Windows build failed' }
    Set-Location -LiteralPath $repo
    python scripts/verify.py
    if ($LASTEXITCODE -ne 0) { throw 'Windows verification failed' }
    Write-Output "PASS  $release\home_inventory.exe"
} finally {
    Pop-Location
    foreach ($name in $previous.Keys) {
        [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process')
    }
}
