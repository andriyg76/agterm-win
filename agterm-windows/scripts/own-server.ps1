# Puts this tree's own agterm-server into vendor\server, the servers a build carries (#903): writes SERVER_RELEASE, the
# sha256 `agtermctl server install` checks against (vendor\server\agterm-server.sha256) and the archives themselves
# (vendor\server\assets, which stage.ps1 packs as server-assets). No release carries a development build's server, so
# it exists only in the build it comes with.
# The version is the release's x.y.z-agw when -Version gives one, else a development build's x.y.0-agw.g<commit>, with
# .i<task> before the commit for -Task: a line's first release is x.y.1, so x.y.0 never names a release.
# The Windows zip is built here (package-server.ps1) unless -WindowsZip names one. The Linux tarballs cannot be built on
# Windows: -ServerAssets names a folder holding them, built on Linux from the same commit with
# `scripts/server-package.sh <arch> <version>` or taken from that commit's CI run. Without them the build carries the
# Windows zip only, and `server install` on a Linux host says so. A Windows zip of the other architecture in that folder
# is carried too, which a release staged by hand needs (release.ps1 checks for all four archives).
# usage: scripts\own-server.ps1 [-Arch x64|arm64] [-Version V] [-Task N] [-ServerAssets DIR] [-WindowsZip FILE] [-KeepLinux]
param(
    [ValidateSet("x64", "arm64")][string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }),
    [string]$Version,
    [string]$Task,
    [string]$ServerAssets,
    [string]$WindowsZip,
    [switch]$KeepLinux,
    [string]$Repository = $(if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { "andriyg76/agterm-win" })
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot

function DevelopmentVersion {
    $line = (Get-Content (Join-Path $root "VERSION") -TotalCount 1).Trim()
    if ($line -notmatch '^(\d+)\.(\d+)\.\d+$') { throw "VERSION is not x.y.z: $line" }
    # taken now: the commit's check below replaces $Matches
    $lineName = "$($Matches[1]).$($Matches[2])"
    # always the first 7 hex digits, as windows.yml and server.yml take them: --short could grow in a larger repository
    $commit = "$(git -C $root rev-parse HEAD)".Trim()
    if ($LASTEXITCODE -or $commit -notmatch '^[0-9a-f]{40}$') { throw "no commit to name the server after: git rev-parse failed" }
    $commit = $commit.Substring(0, 7)
    $taskPart = if ($Task) { ".i$($Task.TrimStart('#'))" } else { "" }
    "$lineName.0-agw$taskPart.g$commit"
}

if (-not $Version) { $Version = DevelopmentVersion }
# ServerInstall.versionPattern without the older intermediate forms, which no build makes any more
if ($Version -notmatch '^\d+\.\d+\.\d+-agw((\.i\d+)?\.g[0-9a-f]{7,40})?$') {
    throw "Version must be a release's x.y.z-agw or a development build's x.y.0-agw[.i<task>].g<commit>, got $Version"
}
$asset = @{ x64 = "x86_64"; arm64 = "aarch64" }[$Arch]

# the TEMP folders this run makes (the built Windows zip, the kept Linux tarballs) go when it ends, done or failed: their
# archives are copied into vendor\server\assets first, and each run's version names a new folder, so they piled up
$temporary = @()
try {
    if (-not $WindowsZip) {
        $built = Join-Path $env:TEMP "agterm-own-server-$Version"
        if (Test-Path $built) { Remove-Item -Recurse -Force $built }
        $temporary += $built
        & (Join-Path $PSScriptRoot "package-server.ps1") -Arch $Arch -Version $Version -Output $built
        $WindowsZip = Join-Path $built "agterm-server-$Version-windows-$asset.zip"
    }
    if (-not (Test-Path $WindowsZip)) { throw "no Windows server zip at $WindowsZip" }
    if ((Split-Path -Leaf $WindowsZip) -ne "agterm-server-$Version-windows-$asset.zip") {
        throw "$WindowsZip is not agterm-server-$Version-windows-$asset.zip"
    }

    $archives = @($WindowsZip)
    $vendor = Join-Path $root "vendor\server"
    $assets = Join-Path $vendor "assets"
    # -KeepLinux (stage.ps1, for the other Windows architecture of the same tree) keeps the Linux tarballs of this version
    # already in place; a rebuild over uncommitted edits does not, since those tarballs predate the edit
    $kept = Join-Path $env:TEMP "agterm-own-server-linux-$Version"
    if (Test-Path $kept) { Remove-Item -Recurse -Force $kept }
    if ($KeepLinux -and -not $ServerAssets -and (Get-ChildItem $assets -Filter "agterm-server-$Version-linux-*.tar.gz" -File -ErrorAction SilentlyContinue)) {
        New-Item -ItemType Directory $kept | Out-Null
        $temporary += $kept
        Copy-Item (Join-Path $assets "agterm-server-$Version-linux-*.tar.gz") $kept
        $ServerAssets = $kept
        "keeping the Linux agterm-server $Version already in vendor\server\assets"
    }
    if ($ServerAssets) {
        $tarballs = @(Get-ChildItem $ServerAssets -Filter "agterm-server-$Version-linux-*.tar.gz" -File -ErrorAction SilentlyContinue)
        if (-not $tarballs) {
            throw "no agterm-server-$Version-linux-*.tar.gz in $ServerAssets; build them from this commit with scripts/server-package.sh <arch> $Version"
        }
        $archives += $tarballs.FullName
        # a release staged by hand vouches for the other Windows architecture's zip too, as windows-release.yml does
        # (an empty match adds nothing: .FullName of an empty array is $null)
        foreach ($zip in Get-ChildItem $ServerAssets -Filter "agterm-server-$Version-windows-*.zip" -File -ErrorAction SilentlyContinue) {
            if ($zip.Name -ne (Split-Path -Leaf $WindowsZip)) { $archives += $zip.FullName }
        }
    } else {
        Write-Warning "no -ServerAssets: this build carries no Linux agterm-server; scripts/server-package.sh <arch> $Version builds one"
    }

    if (Test-Path $assets) { Remove-Item -Recurse -Force $assets }
    New-Item -ItemType Directory -Force $assets | Out-Null
    $sums = foreach ($archive in $archives) {
        Copy-Item $archive $assets
        "$((Get-FileHash -Algorithm SHA256 $archive).Hash.ToLowerInvariant())  $(Split-Path -Leaf $archive)"
    }
    $line = "$Repository $Version"
    # ServerInstall.checksum splits on LF and reads the name to the line's end, so no CRLF
    [IO.File]::WriteAllText((Join-Path $vendor "agterm-server.sha256"), ($sums -join "`n") + "`n")
    [IO.File]::WriteAllText((Join-Path $root "SERVER_RELEASE"), "$line`n")
    Set-Content (Join-Path $vendor ".version") $line
    "this build carries agterm-server $Version"
    $sums
} finally {
    foreach ($folder in $temporary) { Remove-Item -Recurse -Force $folder -ErrorAction SilentlyContinue }
}
