# Stages a self-contained agterm-win folder: the built exe and agtermctl, the native terminal core, the agterm version
# it is locked to, the agterm-server release it installs (SERVER_RELEASE) with its tarballs' sha256, zmx, and the runtime DLLs it loads, so it runs on a machine
# with no Swift toolchain (Windows Sandbox, a package). A release build links the Swift runtime and vcruntime into the exes
# (scripts\swift-build-static.ps1) and needs only msvcp140.dll and the vcruntime DLLs it imports; a debug build loads the whole Swift and MSVC runtime.
param(
    [ValidateSet("debug", "release")][string]$Configuration = "debug",
    [Parameter(Mandatory)][string]$Output,
    [string]$SwiftRuntime,
    [string]$Version
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root ".build\$Configuration"
# a plain string: Windows PowerShell 5 writes Get-Content's line to JSON with its PSPath and other notes
$agterm = (Get-Content (Join-Path $root "AGTERM_VERSION") -TotalCount 1).Trim()
if (-not $Version) { $Version = (Get-Content (Join-Path $root "VERSION") -TotalCount 1).Trim() }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must be a.b.c, got $Version" }
foreach ($exe in "agterm.exe", "agtermctl.exe", "agterm-sh.exe") {
    if (-not (Test-Path (Join-Path $build $exe))) { throw "build $Configuration first: no $build\$exe (swift build --product agtermctl builds the CLI)" }
}
if ($Configuration -eq "debug" -and -not $SwiftRuntime) {
    $runtimes = @((Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes"), (Join-Path $env:ProgramFiles "Swift\Runtimes"))
    $latest = Get-ChildItem $runtimes -Directory -ErrorAction SilentlyContinue | Sort-Object { [version]$_.Name } | Select-Object -Last 1
    if (-not $latest) { throw "no Swift runtime under $($runtimes -join ', '); pass -SwiftRuntime" }
    $SwiftRuntime = Join-Path $latest.FullName "usr\bin"
}
if (Test-Path $Output) { Remove-Item -Recurse -Force $Output }
New-Item -ItemType Directory $Output | Out-Null
Copy-Item (Join-Path $build "agterm.exe"), (Join-Path $build "agtermctl.exe"), (Join-Path $build "agterm-sh.exe") $Output
# the shim's name before #630, which an existing sshd DefaultShell still names; no installer may take it away (#630)
Copy-Item (Join-Path $build "agterm-sh.exe") (Join-Path $Output "agterm-ssh.exe")
Copy-Item (Join-Path $root "AGTERM_VERSION"), (Join-Path $root "SERVER_RELEASE"), (Join-Path $root "vendor\server\agterm-server.sha256") $Output
# a CI build's own agterm-server, which no release carries (windows.yml puts it there)
$assets = Join-Path $root "vendor\server\assets"
if (Test-Path $assets) { Copy-Item -Recurse $assets (Join-Path $Output "server-assets") }
$identity = [ordered]@{
    version = $Version
    agtermVersion = $agterm
    buildDate = (Get-Item (Join-Path $build "agterm.exe")).LastWriteTimeUtc.ToString("yyyy-MM-ddTHH:mm:ssZ")
}
if ($env:GITHUB_ACTIONS -eq "true") {
    $branch = if ($env:GITHUB_HEAD_REF) { $env:GITHUB_HEAD_REF } else { $env:GITHUB_REF_NAME }
    if ($branch) { $identity.branch = $branch }
    if ($env:GITHUB_EVENT_NAME -in @("pull_request", "pull_request_target") -and $env:GITHUB_EVENT_PATH) {
        $event = Get-Content -Raw $env:GITHUB_EVENT_PATH | ConvertFrom-Json
        if ($event.pull_request.number) { $identity.pullRequest = [int]$event.pull_request.number }
    }
}
[IO.File]::WriteAllText((Join-Path $Output "build-info.json"), ($identity | ConvertTo-Json) + "`n")
# the bundled terminal themes, agterm's macOS names from iTerm2-Color-Schemes at the commit ghostty's themes pin, with its LICENSE,
# and the Nordic themes adapted from coltondick/nordic-theme-main, whose license goes to licenses\nordic-theme
Copy-Item -Recurse (Join-Path $root "Resources\themes") (Join-Path $Output "themes")
# the interface strings: manifest.json and each language's i18next catalog (en.meta.json is for translators and stays out)
New-Item -ItemType Directory -Force (Join-Path $Output "locales") | Out-Null
Get-ChildItem (Join-Path $root "Resources\locales") -File -Filter "*.json" | ? Name -notlike "*.meta.json" |
    Copy-Item -Destination (Join-Path $Output "locales")
# the agents' status adapters agterm-win installs into ~\.config\agterm\agent-status, with the Mac's bash shell integration
Copy-Item -Recurse (Join-Path $root "Resources\agent-status") (Join-Path $Output "agent-status")
New-Item -ItemType Directory (Join-Path $Output "agent-status\shell") | Out-Null
Copy-Item (Join-Path $root "..\agterm\Resources\agent-status\shell\integration.sh") (Join-Path $Output "agent-status\shell")
# the markdown and text page renderers, the Mac's own files with their licenses
Copy-Item -Recurse (Join-Path $root "..\agterm\Resources\markdown") (Join-Path $Output "markdown")
# the agent skill Settings > Agent Status installs, from the one source every installed copy comes from
Copy-Item -Recurse (Join-Path $root "..\plugins\agterm\skills\agterm") (Join-Path $Output "skill")
# the icon an installation outside the Store registers for its notifications
Copy-Item (Join-Path $root "Resources\agterm.png") $Output
# zmx goes to zmx\<version>-<sha12>, named by zmx\current: an upgrade adds a folder beside the one a running daemon holds open
$zmx = Join-Path $root "vendor\zmx"
if (Test-Path (Join-Path $zmx "zmx.exe")) {
    $version, $null, $sha256 = (Get-Content (Join-Path $zmx ".version")).Split(" ")
    $rev = "$version-$($sha256.Substring(0, 12))"
    $folder = Join-Path $Output "zmx\$rev"
    New-Item -ItemType Directory $folder | Out-Null
    Copy-Item (Join-Path $zmx "zmx.exe"), (Join-Path $zmx "LICENSE") $folder
    [IO.File]::WriteAllText((Join-Path $Output "zmx\current"), "$rev`n")
} else {
    Write-Warning "no vendor\zmx\zmx.exe (scripts\fetch-zmx.ps1); staged without zmx, so --local falls back to the source tree"
}
$ghosttyVT = Join-Path $root "vendor\ghostty-vt"
if (-not (Test-Path (Join-Path $ghosttyVT "LICENSE"))) {
    throw "no vendor\ghostty-vt (scripts\fetch-ghostty-vt.ps1); the native terminal core is required"
}
Copy-Item (Join-Path $ghosttyVT "LICENSE") (Join-Path $Output "libghostty-vt-LICENSE")
New-Item -ItemType Directory (Join-Path $Output "licenses") | Out-Null
Copy-Item -Recurse (Join-Path $ghosttyVT "licenses") (Join-Path $Output "licenses\libghostty-vt")
Copy-Item -Recurse (Join-Path $root "Resources\licenses\nordic-theme") (Join-Path $Output "licenses\nordic-theme")
Get-ChildItem $build -Directory -Filter "*.resources" | % { Copy-Item -Recurse $_.FullName $Output }
if ($Configuration -eq "debug") {
    Get-ChildItem $SwiftRuntime -Filter "*.dll" | % { Copy-Item $_.FullName $Output }
}
# msvcp140.dll imports the vcruntime DLLs, which Server Core and Nano lack, though the exes link vcruntime statically
"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll" | % { Copy-Item (Join-Path $env:SystemRoot "System32\$_") $Output }
"staged $Output from $build"
