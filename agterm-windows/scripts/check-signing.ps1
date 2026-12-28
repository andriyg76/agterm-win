# Checks that agterm-win's own exes are signed, or listed for signing.
#   -Signed DIR: a signed release's stages (windows-release.yml's build/stages-signed): every *.exe under each stage-*
#     folder and inside each server/*.zip must carry a signature; fails on the first NotSigned one, listing them all.
#   -Stage DIR [-ServerZip ZIP]: a stage.ps1 folder and a package-server.ps1 zip, at PR time: every *.exe they hold must
#     be named in the SignPath artifact configuration windows-release.yml documents, so a new exe is listed before a
#     release, where SignPath would leave it unsigned and green.
# Found by enumeration, so the next new exe is caught too. Third-party exes we ship as built are exempt by name only.
param(
    [string]$Signed,
    [string]$Stage,
    [string]$ServerZip
)
$ErrorActionPreference = "Stop"

# name -> why it is not ours to sign
$exempt = @{
    "OpenConsole.exe" = "Windows Terminal's console host (#908), shipped as Microsoft built and signed it"
}

function Exes([string]$folder) {
    Get-ChildItem $folder -Recurse -File -Filter *.exe | Where-Object { -not $exempt.ContainsKey($_.Name) }
}

function ZipExes([string]$zip, [string]$into) {
    Expand-Archive -LiteralPath $zip -DestinationPath $into -Force
    Exes $into
}

if ($Signed) {
    $unsigned = @()
    $scratch = Join-Path ([IO.Path]::GetTempPath()) "agterm-check-signing-$PID"
    try {
        foreach ($stage in Get-ChildItem $Signed -Directory -Filter "stage-*") {
            $unsigned += Exes $stage.FullName | Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -eq "NotSigned" } |
                ForEach-Object { "$($stage.Name)\$($_.FullName.Substring($stage.FullName.Length + 1))" }
        }
        foreach ($zip in Get-ChildItem (Join-Path $Signed "server") -File -Filter "agterm-server-*-windows-*.zip" -ErrorAction SilentlyContinue) {
            $into = Join-Path $scratch $zip.BaseName
            $unsigned += ZipExes $zip.FullName $into | Where-Object { (Get-AuthenticodeSignature $_.FullName).Status -eq "NotSigned" } |
                ForEach-Object { "$($zip.Name)\$($_.FullName.Substring($into.Length + 1))" }
        }
    } finally { Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue }
    if ($unsigned) {
        throw "not signed, though SignPath signed this release: $($unsigned -join ', '). List them in the SignPath artifact configuration (windows-release.yml documents it)"
    }
    "every exe of ours in $Signed is signed"
    exit 0
}

if (-not $Stage) { throw "give -Signed DIR, or -Stage DIR [-ServerZip ZIP]" }
$workflow = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) ".github\workflows\windows-release.yml"
$block = Get-Content $workflow | Where-Object { $_ -match '^\s*#.*<include path="' }
$stagePatterns = @($block | ForEach-Object { [regex]::Matches($_, '<include path="stage-\*/([^"]+)"') | ForEach-Object { $_.Groups[1].Value } })
$zipNames = @($block | Where-Object { $_ -notmatch 'path="stage-\*/|path="server/|setup\.exe' } |
    ForEach-Object { [regex]::Matches($_, '<include path="([^"]+)"') | ForEach-Object { $_.Groups[1].Value } })
$missing = @()
$root = (Resolve-Path $Stage).Path
foreach ($exe in Exes $root) {
    $relative = $exe.FullName.Substring($root.Length + 1).Replace('\', '/')
    if (-not ($stagePatterns | Where-Object { $relative -like $_ })) { $missing += "stage: $relative" }
}
if ($ServerZip) {
    $scratch = Join-Path ([IO.Path]::GetTempPath()) "agterm-check-signing-$PID"
    try {
        foreach ($exe in ZipExes (Resolve-Path $ServerZip).Path $scratch) {
            if ($zipNames -notcontains $exe.Name) { $missing += "server zip: $($exe.Name)" }
        }
    } finally { Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue }
}
if ($missing) {
    throw "not in the SignPath artifact configuration windows-release.yml documents: $($missing -join ', '). Add an <include> for each there (and tell the owner, who changes SignPath's own copy), or exempt a third-party exe by name in scripts\check-signing.ps1"
}
"every exe in $Stage$(if ($ServerZip) { " and $(Split-Path -Leaf $ServerZip)" }) is listed for signing"
