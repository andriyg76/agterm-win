# Renders SERVER_RELEASE from SERVER_RELEASE.template for a server release: the line `<owner>/<repo> <version>` and the
# tarball URL, `{arch}` left for `agtermctl server install`. windows-release.yml renders the release's own; -Check
# re-renders the committed file from its own first line and fails when the two differ.
#   scripts\render-server-release.ps1 -Repository andriyg76/agterm-win -Version 0.45.1 [-OutFile <path>]
#   scripts\render-server-release.ps1 -Check
param([string]$Repository, [string]$Version, [string]$OutFile, [switch]$Check)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$committed = Join-Path $root "SERVER_RELEASE"
if ($Check) { $Repository, $Version = (Get-Content $committed -TotalCount 1).Trim() -split '\s+' }
if ($Repository -notmatch '^[\w.-]+/[\w.-]+$') { throw "the repository is not '<owner>/<repo>': $Repository" }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "the server version is not x.y.z: $Version" }
$text = [IO.File]::ReadAllText((Join-Path $root "SERVER_RELEASE.template")).Replace("`r`n", "`n")
$text = $text.Replace("{repository}", $Repository).Replace("{version}", $Version)
if ($text.Replace("{arch}", "") -match '[{}]') { throw "SERVER_RELEASE.template has a variable this script does not fill: $text" }
if ($Check) {
    if ([IO.File]::ReadAllText($committed).Replace("`r`n", "`n") -ne $text) {
        throw "SERVER_RELEASE differs from SERVER_RELEASE.template rendered for $Repository $Version"
    }
    "SERVER_RELEASE matches its template for $Repository $Version"
    return
}
if (-not $OutFile) { $OutFile = $committed }
# agterm-win and agtermctl split on newlines, so LF on every runner
[IO.File]::WriteAllText($OutFile, $text)
Get-Content $OutFile
