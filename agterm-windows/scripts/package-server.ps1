# agterm-server's zip for one Windows architecture, as scripts/server-package.sh packs the Linux tarball: agterm-server-win,
# agtermctl, zmx, msvcp140.dll, the agent hooks, the skill and zmx's license, at the archive root.
# The exes link the Swift runtime and vcruntime statically; msvcp140 stays a DLL because the static Swift libraries are built
# /MD and lld refuses libcpmt beside them (RuntimeLibrary mismatch), so it ships app-local for hosts without the VC++ runtime.
# usage: scripts\package-server.ps1 -Arch x64|arm64 -Version VERSION -Output DIR
#   -> DIR\agterm-server-VERSION-windows-x86_64|aarch64.zip and its .sha256
# needs scripts\fetch-zmx.ps1 -Arch ARCH; builds agtermCore's release products itself.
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
Push-Location $core
try {
    # Windows PowerShell stops on a compiler warning written to stderr under Stop; the exit codes decide instead
    $ErrorActionPreference = "Continue"
    $static = "--static-swift-stdlib", "-Xlinker", "/NODEFAULTLIB:vcruntime.lib", "-Xlinker", "/DEFAULTLIB:libvcruntime.lib"
    swift build -c release @static --product agterm-server-win -Xlinker /STACK:8388608
    if ($LASTEXITCODE) { throw "swift build agterm-server-win failed" }
    swift build -c release @static --product agtermctl
    if ($LASTEXITCODE) { throw "swift build agtermctl failed" }
    $build = (swift build -c release @static --show-bin-path).Trim()
} finally { Pop-Location; $ErrorActionPreference = "Stop" }

$stage = Join-Path $env:TEMP "agterm-server-stage-$Arch"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory (Join-Path $stage "resources\skill"), (Join-Path $stage "licenses\zmx") | Out-Null
Copy-Item (Join-Path $build "agterm-server-win.exe"), (Join-Path $build "agtermctl.exe"), (Join-Path $zmx "zmx.exe") $stage
Get-ChildItem $build -Directory -Filter "*.resources" | % { Copy-Item -Recurse $_.FullName $stage }
Copy-Item (Join-Path $env:SystemRoot "System32\msvcp140.dll") $stage
Copy-Item -Recurse (Join-Path $root "Resources\agent-status") (Join-Path $stage "resources\agent-status")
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
