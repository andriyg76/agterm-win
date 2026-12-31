# agterm-server's zip for one Windows architecture, as scripts/server-package.sh packs the Linux tarball: agterm-server,
# agtermctl, agterm-server-tray (its notification-area icon, #948) with its icons, agterm-sh (sshd's DefaultShell for this server, #608), zmx, msvcp140.dll and the vcruntime DLLs it imports, the agent
# hooks, the skill and zmx's license, at the archive root.
# The exes link the Swift runtime and vcruntime statically (scripts\swift-build-static.ps1); msvcp140.dll and its vcruntime DLLs ship app-local for
# hosts without the VC++ runtime.
# usage: scripts\package-server.ps1 -Arch x64|arm64 -Version VERSION -Output DIR
#   -> DIR\agterm-server-VERSION-windows-x86_64|aarch64.zip and its .sha256
# needs scripts\fetch-zmx.ps1 -Arch ARCH and Go; builds agtermCore's release products, agterm-sh (scripts\build-agterm-sh.ps1)
# and agterm-windows' agterm-server-tray, fetching the libghostty-vt and WebView2 SDK it links when they are missing.
param(
    [ValidateSet("x64", "arm64")][string]$Arch = "x64",
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$core = Join-Path (Split-Path -Parent $root) "agtermCore"
$asset = @{ x64 = "x86_64"; arm64 = "aarch64" }[$Arch]
$zmx = Join-Path $root "vendor\zmx"
if (-not (Test-Path (Join-Path $zmx "zmx.exe"))) { throw "no vendor\zmx\zmx.exe; run scripts\fetch-zmx.ps1 -Arch $Arch" }

# upstream gave the musl server an 8 MiB stack for its overlay dispatch path (#1058); a Windows exe defaults to 1 MiB
# the release number is stamped into ServerVersion.swift for the build, as scripts/server-build.sh does, and put back after
$stamp = Join-Path $core "Sources\AgtermServerKit\ServerVersion.swift"
$original = [IO.File]::ReadAllText($stamp)
[IO.File]::WriteAllText($stamp, $original.Replace('current = "0.0.0"', "current = `"$Version`""))
Push-Location $core
try {
    $static = Join-Path $PSScriptRoot "swift-build-static.ps1"
    & $static --product agterm-server -Xlinker /STACK:8388608
    if ($LASTEXITCODE) { throw "swift build agterm-server failed" }
    & $static --product agtermctl
    if ($LASTEXITCODE) { throw "swift build agtermctl failed" }
    $build = (& $static --show-bin-path | Select-Object -Last 1).Trim()
} finally { Pop-Location; [IO.File]::WriteAllText($stamp, $original) }
# the icon is agterm-windows' (AgtermWinUI shares Add Phone with agterm), so it builds there, with that package's vendor SDKs
Push-Location $root
try {
    & (Join-Path $PSScriptRoot "fetch-ghostty-vt.ps1") -Arch $Arch
    & (Join-Path $PSScriptRoot "fetch-webview2.ps1") -Arch $Arch
    $env:AGTERM_WEBVIEW2_ARCH = $Arch
    & $static --product agterm-server-tray
    if ($LASTEXITCODE) { throw "swift build agterm-server-tray failed" }
    $trayBuild = (& $static --show-bin-path | Select-Object -Last 1).Trim()
} finally { Pop-Location }
$reported = (& (Join-Path $build "agterm-server.exe") --version | Select-Object -First 1).Trim()
if ($reported -ne $Version) { throw "agterm-server reports version $reported, not $Version" }

$stage = Join-Path $env:TEMP "agterm-server-stage-$Arch"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory (Join-Path $stage "resources\skill"), (Join-Path $stage "licenses\zmx") | Out-Null
Copy-Item (Join-Path $build "agterm-server.exe"), (Join-Path $build "agtermctl.exe"), (Join-Path $zmx "zmx.exe") $stage
Copy-Item (Join-Path $trayBuild "agterm-server-tray.exe") $stage
# the windows the icon shares with the app take their texts from the catalog; the server stays English, so only that one
New-Item -ItemType Directory (Join-Path $stage "resources\locales") | Out-Null
Copy-Item (Join-Path $root "Resources\locales\en.json") (Join-Path $stage "resources\locales")
Copy-Item -Recurse (Join-Path $root "Resources\server-tray") (Join-Path $stage "resources\server-tray")
& (Join-Path $PSScriptRoot "build-agterm-sh.ps1") -Output $stage -Arch $Arch
Get-ChildItem $build -Directory -Filter "*.resources" | % { Copy-Item -Recurse $_.FullName $stage }
"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll" | % { Copy-Item (Join-Path $env:SystemRoot "System32\$_") $stage }
Copy-Item -Recurse (Join-Path $root "Resources\agent-status") (Join-Path $stage "resources\agent-status")
New-Item -ItemType Directory (Join-Path $stage "resources\agent-status\shell") | Out-Null
Copy-Item (Join-Path $root "..\agterm\Resources\agent-status\shell\integration.sh") (Join-Path $stage "resources\agent-status\shell")
Copy-Item -Recurse (Join-Path $root "..\plugins\agterm\skills\agterm") (Join-Path $stage "resources\skill\agterm")
Copy-Item (Join-Path $zmx "LICENSE") (Join-Path $stage "licenses\zmx")

New-Item -ItemType Directory -Force $Output | Out-Null
$name = "agterm-server-$Version-windows-$asset.zip"
$zip = Join-Path $Output $name
if (Test-Path $zip) { Remove-Item $zip }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip)
Remove-Item -Recurse -Force $stage
$sha = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$zip.sha256", "$sha  $name`n")
"packaged $zip"
