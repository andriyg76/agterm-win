# agterm-server-win's installer for one architecture (#610), built from the release's agterm-server zip, which already
# carries every exe (signed in a release): packaging\agterm-server-win.iss over its unpacked contents.
# usage: scripts\server-setup.ps1 -Zip agterm-server-VERSION-windows-ARCH.zip -Version 0.50.0 -Arch x64|arm64 -Output DIR
#        [-SignTool "<signtool command with $f>"]
#   -> DIR\agterm-server-win-VERSION-ARCH-setup.exe and its .sha256
# -Version is the release (VERSION); the server inside reports VERSION-agw, which the zip's name carries.
# Needs Inno Setup 6.3 or later (ISCC, or AGTERM_ISCC): the script captures the server's output with ExecAndCaptureOutput.
param(
    [Parameter(Mandatory)][string]$Zip,
    [Parameter(Mandatory)][string]$Version,
    [ValidateSet("x64", "arm64")][string]$Arch = "x64",
    [Parameter(Mandatory)][string]$Output,
    [string]$SignTool
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "VERSION must be a.b.c, got $Version" }
$asset = @{ x64 = "x86_64"; arm64 = "aarch64" }[$Arch]
$name = Split-Path -Leaf $Zip
if ($name -notmatch "^agterm-server-(.+)-windows-$asset\.zip$") { throw "$name is not an agterm-server zip for $Arch" }
$serverVersion = $Matches[1]

$iscc = $env:AGTERM_ISCC
if (-not $iscc) {
    $iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") |
        Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $iscc) { $iscc = (Get-Command ISCC -ErrorAction SilentlyContinue).Source }
}
if (-not $iscc) { throw "no Inno Setup 6 (ISCC); install it or set AGTERM_ISCC" }

$stage = Join-Path ([IO.Path]::GetTempPath()) "agterm-server-win-stage-$Arch"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
Expand-Archive -LiteralPath $Zip -DestinationPath $stage
foreach ($file in "agterm-server.exe", "agtermctl.exe", "agterm-sh.exe", "zmx.exe") {
    if (-not (Test-Path (Join-Path $stage $file))) { throw "$name has no $file" }
}
try {
    New-Item -ItemType Directory -Force $Output | Out-Null
    # ISCC takes a relative OutputDir from the script's folder, not from here: the release run passes one
    $Output = (Resolve-Path -LiteralPath $Output).Path
    $defines = @("/DAppVersion=$Version", "/DServerVersion=$serverVersion", "/DArch=$Arch", "/DStage=$stage", "/DOutput=$Output")
    if ($SignTool) { $defines += @("/DSign", "/Sagterm=$SignTool") }
    & $iscc /Q @defines (Join-Path $root "packaging\agterm-server-win.iss")
    if ($LASTEXITCODE) { throw "ISCC failed" }
} finally { Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue }
$setup = Join-Path $Output "agterm-server-win-$Version-$Arch-setup.exe"
$hash = (Get-FileHash -Algorithm SHA256 $setup).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$setup.sha256", "$hash  $(Split-Path -Leaf $setup)`n")
"built $setup"
