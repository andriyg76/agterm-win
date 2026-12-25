# Downloads Windows Terminal's OpenConsole.exe and OpenConsoleProxy.dll (MIT) for -Arch into vendor\openconsole, with the
# terminal's LICENSE and NOTICE. agterm as the default terminal (#908) needs both: OpenConsole is the console host Windows
# hands a console program to (DelegationConsole), and its proxy/stub marshals the handoff's handles to agterm. The release
# zip is pinned by its sha256.
param([ValidateSet("x64", "arm64")][string]$Arch = "x64")
$ErrorActionPreference = "Stop"
$version = "1.25.3521.0"
$sha256 = @{
    x64   = "cb1628dab101d77713bbe180d53fdb8b47caedb42172cc0c4e02f45658091d21"
    arm64 = "48763fc5c9981e4aa7dc6cbdfee73d5710ae681352d577f932d25faf62db2d05"
}[$Arch]
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $root "vendor\openconsole"
$stamp = Join-Path $target ".version"
$want = "$version $Arch $sha256"
if ((Test-Path $stamp) -and ((Get-Content $stamp) -eq $want) -and (Test-Path (Join-Path $target "OpenConsole.exe"))) { exit 0 }

$zip = Join-Path $env:TEMP "agterm-wt-$version-$Arch.zip"
$extract = Join-Path $env:TEMP "agterm-wt-$version-$Arch"
Invoke-WebRequest -UseBasicParsing "https://github.com/microsoft/terminal/releases/download/v$version/Microsoft.WindowsTerminal_${version}_$Arch.zip" -OutFile $zip
$actual = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLowerInvariant()
if ($actual -ne $sha256) { throw "Windows Terminal $version ($Arch) is $actual, not the pinned $sha256" }
if (Test-Path $extract) { Remove-Item -Recurse -Force $extract }
Expand-Archive -Path $zip -DestinationPath $extract -Force
$folder = Join-Path $extract "terminal-$version"
if (Test-Path $target) { Remove-Item -Recurse -Force $target }
New-Item -ItemType Directory -Force $target | Out-Null
Copy-Item (Join-Path $folder "OpenConsole.exe"), (Join-Path $folder "OpenConsoleProxy.dll"), (Join-Path $folder "NOTICE.html") $target
Invoke-WebRequest -UseBasicParsing "https://raw.githubusercontent.com/microsoft/terminal/v$version/LICENSE" -OutFile (Join-Path $target "LICENSE")
Set-Content $stamp $want
Remove-Item -Recurse -Force $extract, $zip
Write-Host "openconsole $version ($Arch) in $target"
