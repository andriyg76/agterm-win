# agterm-win versions are its own major.minor.patch, independent of AGTERM_VERSION (the upstream pin the build is locked to).
# windows-port releases a minor or major, which opens a line; the release workflow then creates release/v<major>.<minor>
# at that release's commit, and the line's patches (incremental) are released only from there.
# agterm-windows\VERSION holds the line a branch builds as major.minor.0, so a line's first release is .1: release/vX.Y
# holds X.Y.0, windows-port the next line, which a minor or major release opens and then moves past.
#   scripts\release-version.ps1 -Kind major|minor|incremental [-Branch <name>]   the next version and its base tag
#   scripts\release-version.ps1 -Version 0.44.1012 [-Branch <name>]             throws unless the branch may release it
param(
    [ValidateSet("major", "minor", "incremental")][string]$Kind,
    [string]$Version,
    [string]$Branch
)
$ErrorActionPreference = "Stop"
if ([bool]$Kind -eq [bool]$Version) { throw "pass -Kind or -Version" }
$root = Split-Path -Parent $PSScriptRoot
if (-not $Branch) { $Branch = git -C $root rev-parse --abbrev-ref HEAD }

# a 4-part tag from before this scheme (v0.44.1.11) counts as the MSIX version it shipped as (0.44.1011),
# so the Store's package version never goes back
$base = git -C $root describe --tags --abbrev=0 --match "v[0-9]*" HEAD 2>$null
if ($base -notmatch '^v(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?$') { throw "no release tag reachable from HEAD (got '$base')" }
$major, $minor = [int]$Matches[1], [int]$Matches[2]
$patch = if ($Matches[4]) { 1000 * [int]$Matches[3] + [int]$Matches[4] } else { [int]$Matches[3] }
$baseLine = "$major.$minor"
$versionFile = Join-Path $root "VERSION"
$stored = if (Test-Path $versionFile) { (Get-Content $versionFile -TotalCount 1).Trim() } else { "" }

$maintenance = $Branch -match '^release/v(\d+\.\d+)$'
if ($maintenance) {
    $line = $Matches[1]
    if ($line -ne $baseLine) { throw "$Branch maintains $line, but its last release is $base" }
} elseif ($Branch -ne "windows-port") {
    throw "releases run from windows-port or release/v<major>.<minor>, not $Branch"
}

if ($Version) {
    if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "VERSION must be a.b.c, got $Version" }
    if ($maintenance -and $Version -notlike "$line.*") { throw "$Branch releases only $line.<patch>, not $Version" }
    $versionLine = ($Version -split '\.')[0..1] -join '.'
    if ($versionLine -ne $baseLine -and -not $Version.EndsWith(".1")) { throw "$Version skips the $versionLine line's first release, .1" }
    if ($stored -and $stored -ne "$versionLine.0") { throw "VERSION is $stored; set it to $versionLine.0 before releasing $Version" }
    exit 0
}

if ($maintenance -and $Kind -ne "incremental") { throw "$Branch releases only incremental; $Kind runs from windows-port" }
# a line's patches come from its branch
if (-not $maintenance -and $Kind -eq "incremental") {
    throw "windows-port releases a minor or major; release a $baseLine patch from release/v$baseLine"
}

$next = switch ($Kind) {
    # a major's first line is .1, as a line's first release is: x.0 is never released
    "major" { "$($major + 1).1.1" }
    "minor" { "$major.$($minor + 1).1" }
    "incremental" { "$major.$minor.$($patch + 1)" }
}
if (git -C $root tag --list "v$next") { throw "v$next is already tagged" }
$nextLine = ($next -split '\.')[0..1] -join '.'
# a major from windows-port skips the minor line VERSION holds there; the release commit takes the major's line
$skipped = "$major.$($minor + 1).0"
$retarget = $Kind -eq "major" -and $stored -eq $skipped
if ($stored -and $stored -ne "$nextLine.0" -and -not $retarget) { throw "VERSION is $stored; $Branch releases $next only with VERSION $nextLine.0" }
# a new line's release creates its branch at the release commit, so the branch must not exist yet
if ($Kind -ne "incremental") {
    if (git -C $root ls-remote --heads origin "release/v$nextLine") { throw "release/v$nextLine exists; the $nextLine line has been released" }
}
# a patch takes GitHub's Latest only while its line is the newest released one
$newest = git -C $root tag --list "v[0-9]*" | Where-Object { $_ -match '^v(\d+)\.(\d+)\.\d+(?:\.\d+)?$' } |
    ForEach-Object { [version]"$($Matches[1]).$($Matches[2])" } | Sort-Object -Descending | Select-Object -First 1
$latest = -not $maintenance -or -not $newest -or [version]$baseLine -ge $newest
[pscustomobject]@{ Version = $next; Base = $base; BaseLine = $baseLine; Latest = $latest; NewLine = $Kind -ne "incremental"; Retarget = $retarget }
