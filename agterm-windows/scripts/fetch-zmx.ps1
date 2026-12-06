# Downloads the pinned zmx Windows port for -Arch into vendor\zmx (zmx.exe and its LICENSE), which --local panes
# attach through. zmx-win's windows-release workflow builds it on GitHub runners and publishes release v<version>;
# the sha256 pinned here, not the release's own zmx.sha256, is what the download must match. The port carries
# agterm's zmx patches as commits, so nothing is applied over the pin.
param([ValidateSet("x64", "arm64")][string]$Arch = "x64")
$ErrorActionPreference = "Stop"
$version = "1.0.1.3"
$sha256 = @{
    x64   = "48145ed37113d7e2dd639143cebfcc52c6ea0ac6ce0d0b7518249c2ddb6be491"
    arm64 = "b4811cf49a5f6cedfe78a0db473bb38c18a2c59a76ad323bea1e3f908450e0f5"
}[$Arch]
$release = "https://github.com/andriyg76/zmx-win/releases/download/v$version"

$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $root "vendor\zmx"
$stamp = Join-Path $target ".version"
$want = "$version $Arch $sha256"
if ((Test-Path $stamp) -and ((Get-Content $stamp) -eq $want) -and (Test-Path (Join-Path $target "zmx.exe"))) { exit 0 }

$download = Join-Path $env:TEMP "agterm-zmx-$version-$Arch"
if (Test-Path $download) { Remove-Item -Recurse -Force $download }
New-Item -ItemType Directory $download | Out-Null
$exe = Join-Path $download "zmx.exe"
Invoke-WebRequest -UseBasicParsing "$release/zmx-$Arch.exe" -OutFile $exe
Invoke-WebRequest -UseBasicParsing "$release/LICENSE" -OutFile (Join-Path $download "LICENSE")
$actual = (Get-FileHash -Algorithm SHA256 $exe).Hash.ToLowerInvariant()
if ($actual -ne $sha256) { throw "zmx-$Arch.exe from $release is $actual, not the pinned $sha256" }

if (Test-Path $target) { Remove-Item -Recurse -Force $target }
New-Item -ItemType Directory -Force $target | Out-Null
Copy-Item $exe, (Join-Path $download "LICENSE") $target
Set-Content $stamp $want
Remove-Item -Recurse -Force $download
