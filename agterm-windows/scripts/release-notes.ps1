# Prints or writes the GitHub release notes for agterm-win <Version>, written for users before the release runs:
# docs/release-notes/v<Version>.md verbatim, or else docs/release-notes/next.md under the version line (the release
# workflow then renames it to v<Version>.md). A last `## Store` section is the Microsoft Store "What's new" entry: it is
# left out of the notes, and -StoreFile writes it under its version heading. -Check throws, before anything is built,
# when the notes or their Store entry are missing.
#   scripts\release-notes.ps1 -Version 0.45.5 [-OutFile notes.md] [-StoreFile store.md] [-Check]
param(
    [Parameter(Mandatory)][string]$Version,
    [string]$OutFile = "",
    [string]$StoreFile = "",
    [switch]$Check
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $root
$agterm = Get-Content (Join-Path $root "AGTERM_VERSION") -TotalCount 1
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "VERSION must be a.b.c, got $Version" }

$named = Join-Path $repoRoot "docs/release-notes/v$Version.md"
$next = Join-Path $repoRoot "docs/release-notes/next.md"
$text = if (Test-Path $named) {
    (Get-Content $named -Raw -Encoding utf8).Trim()
} elseif (Test-Path $next) {
    "agterm-win $Version (agterm $agterm)`n`n" + (Get-Content $next -Raw -Encoding utf8).Trim()
} else {
    throw "no release notes for ${Version}: commit docs/release-notes/next.md (or v$Version.md) before releasing"
}
$parts = $text -split '(?m)^## Store[ \t]*\r?$', 2
$notes = $parts[0].Trim() + "`n"
$store = if ($parts.Count -gt 1) { $parts[1].Trim() } else { "" }
if ($Check) {
    if (-not $store) { throw "the release notes for $Version have no ``## Store`` section, the Microsoft Store entry" }
    return
}
$utf8 = [Text.UTF8Encoding]::new($false)
if ($StoreFile) { [IO.File]::WriteAllText($StoreFile, "## $Version (MSIX $Version.0)`n`n$store`n", $utf8) }
if ($OutFile) { [IO.File]::WriteAllText($OutFile, $notes, $utf8) } else { $notes }
