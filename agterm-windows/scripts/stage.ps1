# Stages a self-contained agterm-win folder: the built exe and agtermctl, agterm-sh (built here for -Arch), the native terminal core, the agterm version
# it is locked to, the agterm-server built from this tree (SERVER_RELEASE, the archives and their sha256, own-server.ps1), zmx, and the runtime DLLs it loads, so it runs on a machine
# with no Swift toolchain (Windows Sandbox, a package). A release build links the Swift runtime and vcruntime into the exes
# (scripts\swift-build-static.ps1) and needs only msvcp140.dll and the vcruntime DLLs it imports; a debug build loads the whole Swift and MSVC runtime.
param(
    [ValidateSet("debug", "release")][string]$Configuration = "debug",
    [Parameter(Mandatory)][string]$Output,
    [string]$SwiftRuntime,
    [string]$Version,
    # the Linux agterm-server tarballs of this commit, for own-server.ps1; without them the build carries the Windows zip only
    [string]$ServerAssets,
    # a task number for the development server's version, x.y.0-agw.i<task>.g<commit>
    [string]$Task,
    [ValidateSet("x64", "arm64")][string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" })
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root ".build\$Configuration"
# a plain string: Windows PowerShell 5 writes Get-Content's line to JSON with its PSPath and other notes
$agterm = (Get-Content (Join-Path $root "AGTERM_VERSION") -TotalCount 1).Trim()
if (-not $Version) { $Version = (Get-Content (Join-Path $root "VERSION") -TotalCount 1).Trim() }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must be a.b.c, got $Version" }
foreach ($exe in "agterm.exe", "agtermctl.exe") {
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
Copy-Item (Join-Path $build "agterm.exe"), (Join-Path $build "agtermctl.exe") $Output
& (Join-Path $PSScriptRoot "build-agterm-sh.ps1") -Output $Output -Arch $Arch -Askpass
# the build carries the agterm-server of its own commit (#903). CI and the release put theirs in place before this runs; a
# local build makes it here unless the one in place names this commit, or is the release's own and the stage was asked
# for that release (release.ps1 passes -Version), or the stage was asked for other assets or a task
$release = Join-Path $root "SERVER_RELEASE"
$carried = if (Test-Path $release) { (Get-Content $release -TotalCount 1).Trim() } else { "" }
$commit = "$(git -C $root rev-parse HEAD 2>$null)".Trim()
$commit = if ($commit -match '^[0-9a-f]{40}$') { $commit.Substring(0, 7) } else { "" }
$keepLinux = $false
$askedRelease = $PSBoundParameters.ContainsKey("Version") -and $carried.EndsWith(" $Version-agw")
$current = $carried -and ($env:GITHUB_ACTIONS -eq "true" -or ($commit -and $carried -match "\.g$commit$") -or $askedRelease)
if ($current -and $env:GITHUB_ACTIONS -ne "true") {
    # own-server.ps1 packs one Windows architecture: a stage for the other one builds its own
    # and only the zip of the version SERVER_RELEASE names: an older commit's zip may still lie there
    $windowsAsset = @{ x64 = "x86_64"; arm64 = "aarch64" }[$Arch]
    $carriedVersion = ($carried -split ' ')[-1]
    if (-not (Test-Path (Join-Path $root "vendor\server\assets\agterm-server-$carriedVersion-windows-$windowsAsset.zip"))) {
        $current = $false
        # the Linux tarballs of this version stay right for the other architecture
        $keepLinux = $true
    }
    # the commit names the server only when the files it is built from are committed: an edit to them builds it again
    $inputs = @(":/agtermCore", ":/scripts", ":/agterm/Resources/agent-status", ":/plugins/agterm/skills", ":/agterm-windows/agterm-sh",
        ":/agterm-windows/Resources/agent-status", ":/agterm-windows/scripts/package-server.ps1",
        ":/agterm-windows/scripts/swift-build-static.ps1", ":/agterm-windows/scripts/build-agterm-sh.ps1", ":/agterm-windows/scripts/fetch-zmx.ps1",
        # agterm-server-tray (#948) and what it is built from
        ":/agterm-windows/scripts/fetch-ghostty-vt.ps1", ":/agterm-windows/scripts/fetch-webview2.ps1", ":/agterm-windows/Package.swift",
        ":/agterm-windows/Resources/server-tray", ":/agterm-windows/Resources/agterm.res", ":/agterm-windows/Sources/agterm-server-tray",
        ":/agterm-windows/Sources/AgtermWinUI", ":/agterm-windows/Sources/AgtermWinKit", ":/agterm-windows/Sources/NativeShim")
    if (git -C $root status --porcelain -- @inputs 2>$null) {
        # the version format has no mark for an uncommitted tree: a host already running this version keeps its server
        Write-Warning ("the agterm-server sources have uncommitted changes; building the server again, still named after $commit, " +
            "so a host already running that version keeps its server: commit, or pass -Task, for a version of its own")
        $current = $false
        # the Linux tarballs in place were built before the edit
        $keepLinux = $false
    }
    # a release's stage carries the server the release built, never a development one made in its place
    if (-not $current -and $askedRelease) {
        throw "SERVER_RELEASE names this release's server, but it is not usable for $Arch or its sources changed; put it in place again with scripts\own-server.ps1 -Version $Version-agw"
    }
}
if (-not $current -or $ServerAssets -or $Task) {
    $own = @{ Arch = $Arch }
    if ($ServerAssets) { $own.ServerAssets = $ServerAssets }
    if ($Task) { $own.Task = $Task }
    if ($keepLinux) { $own.KeepLinux = $true }
    & (Join-Path $PSScriptRoot "own-server.ps1") @own
}
Copy-Item (Join-Path $root "AGTERM_VERSION"), $release, (Join-Path $root "vendor\server\agterm-server.sha256") $Output
# the build's own agterm-server, which no release carries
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
# the review page, the Mac's own, which runs on the markdown renderers above
Copy-Item -Recurse (Join-Path $root "..\agterm\Resources\review") (Join-Path $Output "review")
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
New-Item -ItemType Directory (Join-Path $Output "licenses\SwiftHighlight") | Out-Null
Copy-Item (Join-Path $root "Packages\SwiftHighlight\LICENSE") (Join-Path $Output "licenses\SwiftHighlight")
# Windows Terminal's console host and its handoff proxy, which agterm as the default terminal registers (#908)
$openConsole = Join-Path $root "vendor\openconsole"
# always: its version-and-architecture stamp replaces another -Arch's files left from an earlier stage
& (Join-Path $PSScriptRoot "fetch-openconsole.ps1") -Arch $Arch
Copy-Item (Join-Path $openConsole "OpenConsole.exe"), (Join-Path $openConsole "OpenConsoleProxy.dll") $Output
New-Item -ItemType Directory (Join-Path $Output "licenses\windows-terminal") | Out-Null
Copy-Item (Join-Path $openConsole "LICENSE"), (Join-Path $openConsole "NOTICE.html") (Join-Path $Output "licenses\windows-terminal")
Get-ChildItem $build -Directory -Filter "*.resources" | % { Copy-Item -Recurse $_.FullName $Output }
if ($Configuration -eq "debug") {
    Get-ChildItem $SwiftRuntime -Filter "*.dll" | % { Copy-Item $_.FullName $Output }
}
# msvcp140.dll imports the vcruntime DLLs, which Server Core and Nano lack, though the exes link vcruntime statically
"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll" | % { Copy-Item (Join-Path $env:SystemRoot "System32\$_") $Output }
"staged $Output from $build"
