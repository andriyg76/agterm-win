# Renders packaging\winget, packaging\chocolatey and packaging\scoop for a published release into
# build\package-managers\<version>, taking the installers' and portable zips' sha256 from the release, and packs the
# Chocolatey .nupkg when choco is on PATH.
#   scripts\package-managers.ps1 -Version 0.44.1012
# winget: the winget workflow submits the winget folder as a microsoft/winget-pkgs PR; version-winget/v<version> resubmits one.
# Chocolatey: the chocolatey workflow runs this, then attaches and pushes the nupkg; version-choco/v<version> resubmits one.
# Scoop: scoop\agterm-win.json and scoop\agterm-server-win.json are bucket/<name>.json in andriyg76/scoop-bucket, whose
# Excavator updates them from then on.
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$repo = (git -C $root remote get-url origin) -replace '^https://github\.com/', '' -replace '\.git$', ''
$tag = "v$Version"
$release = gh release view $tag --repo $repo --json publishedAt | ConvertFrom-Json
if ($LASTEXITCODE) { throw "no release $tag in $repo" }
$tokens = @{
    Version     = $Version
    ReleaseDate = ([datetime]$release.publishedAt).ToUniversalTime().ToString("yyyy-MM-dd")
}
foreach ($arch in @{ X64 = "x64"; Arm64 = "arm64" }.GetEnumerator()) {
    foreach ($asset in @{ "" = "setup.exe"; Portable = "portable.zip" }.GetEnumerator()) {
        $file = "agterm-win-$Version-$($arch.Value)-$($asset.Value)"
        $sha256 = ((gh release download $tag --repo $repo --pattern "$file.sha256" --output -) -split '\s+')[0].ToLowerInvariant()
        if ($sha256 -notmatch '^[0-9a-f]{64}$') { throw "release $tag has no readable $file.sha256" }
        $tokens["$($asset.Key)Url$($arch.Key)"] = "https://github.com/$repo/releases/download/$tag/$file"
        $tokens["$($asset.Key)Sha256$($arch.Key)"] = $sha256
        $tokens["$($asset.Key)Sha256$($arch.Key)Upper"] = $sha256.ToUpperInvariant()
    }
}
# agterm-server-win (#610): the server zips the release carries (Scoop) and its installers (winget, Chocolatey)
# the zips' sha256 are lines of agterm-server.sha256; each installer has its own .sha256
$serverSums = gh release download $tag --repo $repo --pattern "agterm-server.sha256" --output -
foreach ($arch in @{ X64 = @("x64", "x86_64"); Arm64 = @("arm64", "aarch64") }.GetEnumerator()) {
    foreach ($asset in @{ ServerZip = "agterm-server-$Version-agw-windows-$($arch.Value[1]).zip"; ServerSetup = "agterm-server-win-$Version-$($arch.Value[0])-setup.exe" }.GetEnumerator()) {
        $file = $asset.Value
        $line = if ($asset.Key -eq "ServerZip") { $serverSums | Where-Object { $_ -match "\s$([regex]::Escape($file))$" } | Select-Object -First 1 }
                else { gh release download $tag --repo $repo --pattern "$file.sha256" --output - }
        $sha256 = ("$line" -split '\s+')[0].ToLowerInvariant()
        if ($sha256 -notmatch '^[0-9a-f]{64}$') { throw "release $tag has no readable $file.sha256" }
        $tokens["$($asset.Key)Url$($arch.Key)"] = "https://github.com/$repo/releases/download/$tag/$file"
        $tokens["$($asset.Key)Sha256$($arch.Key)"] = $sha256
        $tokens["$($asset.Key)Sha256$($arch.Key)Upper"] = $sha256.ToUpperInvariant()
    }
}

$out = Join-Path $root "build\package-managers\$Version"
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
$utf8 = New-Object System.Text.UTF8Encoding $false
# winget-server and chocolatey-server render agterm-server-win's, which nothing submits yet (#610)
foreach ($kind in "winget", "chocolatey", "scoop", "winget-server", "chocolatey-server") {
    $source = Join-Path $root "packaging\$kind"
    foreach ($file in Get-ChildItem $source -Recurse -File) {
        $text = [IO.File]::ReadAllText($file.FullName)
        foreach ($name in $tokens.Keys) { $text = $text.Replace("{{$name}}", $tokens[$name]) }
        if ($text -match '\{\{\w+\}\}') { throw "$($file.Name) has an unknown token $($Matches[0])" }
        $target = Join-Path (Join-Path $out $kind) $file.FullName.Substring($source.Length + 1)
        New-Item -ItemType Directory -Force (Split-Path -Parent $target) | Out-Null
        [IO.File]::WriteAllText($target, $text, $utf8)
    }
}
if (Get-Command choco -ErrorAction SilentlyContinue) {
    choco pack (Join-Path $out "chocolatey\agterm-win.nuspec") --out $out
    if ($LASTEXITCODE) { throw "choco pack failed" }
}
"rendered $out"
