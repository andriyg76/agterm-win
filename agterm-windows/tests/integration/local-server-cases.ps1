# local-server (#428): agterm-server-win from the zip windows.yml packs from the same commit, installed into a home the
# case owns (AGTERM_SERVER_HOME) and reached as the remote.properties remote `local-server = cmd /d /c`, so a server
# window's path runs on any Windows runner, arm64 included, without WSL or Docker. Dot-sourced by shell-cases.ps1.
# AGTERM_WIN_SERVER_ZIP names the zip, or the folder package-server.ps1 wrote it to; the cases skip without it.

$localServerName = "local-server"
$localServerPrompt = '[A-Za-z]:\\[^\r\n>]*>'
$localServer = [pscustomobject]@{ Home = $null; State = $null; Ctl = $null; Failure = $null }

function LocalServerZip {
    $source = $env:AGTERM_WIN_SERVER_ZIP
    if (-not $source -or -not (Test-Path $source)) { return $null }
    if (Test-Path $source -PathType Leaf) { return (Resolve-Path $source).Path }
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "aarch64" } else { "x86_64" }
    Get-ChildItem $source -Filter "agterm-server-*-windows-$arch.zip" | Select-Object -First 1 -ExpandProperty FullName
}

function LocalServerSkipReason {
    if (-not (LocalServerZip)) { "no agterm-server zip: set AGTERM_WIN_SERVER_ZIP to it or to the folder package-server.ps1 wrote" }
}

function LocalServerHome([string]$state) { Join-Path (Split-Path $state) "server-home" }

# Start-LocalServer unpacks the zip where `agtermctl server install` would and runs its `install`, which starts the
# server detached; the test home keeps it off the user's logon task, Run value and agent hooks. The remote and the
# version policy are seeded so the window connects to this server instead of replacing it with SERVER_RELEASE's.
function Start-LocalServer([string]$state, [hashtable]$Settings = @{}) {
    try {
        $serverHome = LocalServerHome $state
        $localServer.Home = $serverHome
        $localServer.State = Join-Path $serverHome ".local\state\agterm-server"
        $localServer.Ctl = Join-Path $serverHome ".local\bin\agtermctl.exe"
        $new = Join-Path $serverHome ".local\lib\agterm-server.new"
        New-Item -ItemType Directory -Force $new | Out-Null
        Expand-Archive -LiteralPath (LocalServerZip) -DestinationPath $new -Force

        $ErrorActionPreference = "Continue"
        $env:AGTERM_SERVER_HOME = $serverHome
        try { $install = (& (Join-Path $new "agterm-server-win.exe") install 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE }
        finally { Remove-Item Env:AGTERM_SERVER_HOME }
        Set-Content (Join-Path (Split-Path $state) "server-install.txt") $install
        Note "local server install exited $code"
        if ($code -ne 0) { throw "agterm-server-win install exited $code`: $install" }

        $config = Join-Path $state "config"
        New-Item -ItemType Directory -Force $config | Out-Null
        [IO.File]::WriteAllText((Join-Path $config "remote.properties"), "# seeded by the local-server cases`n$localServerName = cmd /d /c`n")
        $native = @{ general = @{ serverUpdates = "older" } } + $Settings
        [IO.File]::WriteAllText((Join-Path $state "native.json"), ($native | ConvertTo-Json -Depth 8))
    } catch {
        $localServer.Failure = "preparation: $($_.Exception.Message)"
    }
}

# Stop-LocalServer ends every process running from the home, the server and its zmx daemons, keeps its log and removes it.
function Stop-LocalServer($Shell) {
    if (-not $localServer.Home) { return }
    $root = $localServer.Home.TrimEnd('\') + '\'
    Get-CimInstance Win32_Process | ? { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) } |
        % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $log = Join-Path $localServer.State "agterm-server.log"
    if (Test-Path $log) { Copy-Item $log (Join-Path $Shell.Dir "agterm-server.log") }
    Start-Sleep -Milliseconds 500
    Remove-Item -Recurse -Force $localServer.Home -ErrorAction SilentlyContinue
    $localServer.Home = $localServer.Failure = $null
}

$localServerLaunch = @{ Environment = { param($state) @{ AGTERM_SERVER_HOME = (LocalServerHome $state) } } }

# Invoke-LocalServerCtl runs the server's own agtermctl on the server's socket, as a pane of it would.
function Invoke-LocalServerCtl([string[]]$Arguments, [hashtable]$Environment = @{}) {
    $ErrorActionPreference = "Continue"
    $variables = @{ AGTERM_STATE_DIR = $localServer.State } + $Environment
    $saved = @{}
    foreach ($key in $variables.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $variables[$key]) }
    try { $out = (& $localServer.Ctl @Arguments 2>&1 | Out-String).Trim() } finally {
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function Get-LocalServerWindow([string]$State) {
    (Invoke-Ctl $State @("window", "list")).result.windows | ? { $_.remote.host -eq $localServerName } | Select-Object -First 1
}

# New-LocalServerSession makes a session on the local server and waits for its cmd prompt, returning its id or a failure.
function New-LocalServerSession([string]$State) {
    $created = Invoke-Ctl $State @("session", "new", "--remote", $localServerName)
    if (-not $created.ok) { return [pscustomobject]@{ Failure = "session new --remote replied $($created | ConvertTo-Json -Compress)" } }
    $id = $created.result.id
    $node = Wait-Until { Get-Node $State $id } 30
    if (-not $node) { return [pscustomobject]@{ Failure = "session $id never showed in the tree" } }
    if ($node.remoteHost -ne $localServerName) { return [pscustomobject]@{ Failure = "session $id reads remoteHost '$($node.remoteHost)'" } }
    if (-not (Wait-SessionText $State $id $localServerPrompt)) {
        return [pscustomobject]@{ Failure = "no prompt in session $id`: $((Invoke-Ctl $State @("session", "text", "--target", $id)).result.text)" }
    }
    [pscustomobject]@{ Id = $id; Failure = $null }
}

# Open-LocalServerWindow opens the server window and waits for it to connect, returning the window handle or a failure.
function Open-LocalServerWindow($Shell) {
    $opened = Invoke-Ctl $Shell.State @("window", "remote", "open", $localServerName)
    if (-not $opened.ok) { return [pscustomobject]@{ Failure = "window remote open replied $($opened | ConvertTo-Json -Compress)" } }
    $window = Get-ServerShellWindow $Shell
    if (-not $window) { return [pscustomobject]@{ Failure = "window remote open opened no server window" } }
    if (-not (Wait-Until { (Get-LocalServerWindow $Shell.State).remote.state -eq "connected" } 60)) {
        return [pscustomobject]@{ Failure = "$localServerName did not connect: $((Get-LocalServerWindow $Shell.State).remote | ConvertTo-Json -Compress)" }
    }
    [pscustomobject]@{ Window = $window; Failure = $null }
}

# an agterm-server session's split, swap and scratch are the server's, its ratio and focus this window's; each pane is
# typed and read on its own; the server's mail, pages, page bridge, HUD and status sounds reach this window
$shellPreparations["server-panes"] = { param($state) Start-LocalServer $state @{ blockedStatusSound = "Mail" } }
$shellLaunches["server-panes"] = $localServerLaunch
$shellCaseLimits["server-panes"] = 420
$shellTeardowns["server-panes"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-panes"] = {
    param($Shell)
    $state = $Shell.State
    if ($localServer.Failure) { return @($localServer.Failure) }
    $open = Open-LocalServerWindow $Shell
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $session = New-LocalServerSession $state
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.presentation.state -eq "connected" -and $n.presentation.mode -eq "presenter" } 30)) {
        return @("presentation is not a connected presenter: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)")
    }
    $failures = @()
    $own = @{ AGTERM_SESSION_ID = $id }
    $pages = Join-Path $localServer.Home "pages"
    New-Item -ItemType Directory -Force $pages | Out-Null

    Note "split"
    $reply = Invoke-Ctl $state @("session", "split", "on", "--target", $id)
    if (-not $reply.ok) { return @("session split replied $($reply | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.split -and $n.hasSplit } 30)) { return @("the server row never reported its split") }
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 2 } 15)) { $failures += "$(@(Get-Panes $window).Count) terminal(s) are visible, not 2" }
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match $localServerPrompt } 30)) { return $failures + "the server split never showed a prompt" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "right", "echo server-split-ok`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "server-split-ok" } 15)) { $failures += "the server split did not run what was typed into it" }
    if ((Get-PaneText $state $id "left") -match "server-split-ok") { $failures += "typing into the server split reached the primary pane" }
    Save-Snapshot $Shell "server-split" $window

    Note "ratio and focus"
    $resized = Invoke-Ctl $state @("session", "resize", "--target", $id, "--split-ratio", "0.3")
    if ($resized.result.ratio -ne 0.3) { $failures += "resize replied $($resized | ConvertTo-Json -Compress)" }
    $panes = Get-Panes $window | Sort-Object { (Get-Rect $_).Left }
    if ($panes.Count -eq 2) {
        $left = Get-Rect $panes[0]; $right = Get-Rect $panes[1]
        $share = ($left.Right - $left.Left) / (($left.Right - $left.Left) + ($right.Right - $right.Left))
        if ([Math]::Abs($share - 0.3) -gt 0.03) { $failures += "the primary pane takes {0:N2} of the width, not 0.30" -f $share }
    }
    Invoke-Ctl $state @("session", "focus", "right", "--target", $id) | Out-Null
    if (-not (Get-Node $state $id).splitFocused) { $failures += "focus right left the primary pane focused" }

    Note "scratch"
    $scratch = Invoke-Ctl $state @("session", "scratch", "on", "--target", $id)
    if (-not $scratch.ok) { $failures += "scratch replied $($scratch | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Get-Node $state $id).scratch } 30)) { $failures += "the server row never reported its scratch shown" }
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 1 -and (Get-PaneText $state $id "scratch") -match $localServerPrompt } 30)) {
        $failures += "the scratch is not the one terminal in view with a prompt"
    } else {
        Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "scratch", "echo server-scratch-ok`r") | Out-Null
        if (-not (Wait-Until { (Get-PaneText $state $id "scratch") -match "server-scratch-ok" } 15)) { $failures += "the scratch did not run what was typed into it" }
    }
    Invoke-Ctl $state @("session", "scratch", "off", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).scratch -and @(Get-Panes $window).Count -eq 2 } 30)) { $failures += "hiding the scratch did not bring both panes back" }

    # mail between the server's own panes reaches Windows as the pane's pending count and a `message` event, while a
    # Windows sender is refused: the server row's panes live in its server's bus (#158)
    Note "server mail"
    $out = Join-Path $Shell.Dir "server-message-events.jsonl"
    $env:AGTERM_STATE_DIR = $state
    try {
        $stream = Start-Process -FilePath $ctl -ArgumentList @("events", "--kind", "message", "--json") -NoNewWindow -PassThru `
            -RedirectStandardOutput $out
    } finally { Remove-Item Env:AGTERM_STATE_DIR }
    Start-Sleep -Seconds 2
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "left", "$($localServer.Ctl) msg send --to ${id}:right server-mail-ok`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneNode $state $id "right").pendingMessages -eq 1 } 30)) {
        $failures += "the server split never showed one pending message: $(Get-PaneText $state $id 'left')"
    }
    $event = Wait-Until { if (Test-Path $out) { $text = Get-Content $out -Raw; if ($text -match $id) { $text } } } 15
    if (-not $event) { $failures += "no message event for the server row: '$(if (Test-Path $out) { Get-Content $out -Raw })'" }
    Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue
    $refused = Invoke-Ctl $state @("msg", "send", "--to", "${id}:left", "x")
    if (@($refused.result.rejected)[0].detail -ne "remote session") { $failures += "a Windows send to the server row replied $($refused | ConvertTo-Json -Compress -Depth 5)" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "right", "$($localServer.Ctl) msg read --ack`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "server-mail-ok" } 15)) { $failures += "the server split did not read its mail" }
    if (-not (Wait-Until { -not (Get-PaneNode $state $id "right").pendingMessages } 15)) { $failures += "the ack left the server mail pending" }

    # Windows lists page.content and page.text, so the origin hands its markdown and text pages over, and a search the
    # origin runs is answered by the page Windows shows (#156); with no --target the server's own pane is meant (#272)
    Note "server markdown page"
    $markdown = Join-Path $pages "page.md"
    [IO.File]::WriteAllText($markdown, "# Server page`n`n- **one**`n- two`n")
    $page = Invoke-LocalServerCtl @("session", "overlay", "open", "--markdown", $markdown) $own
    if ($page.Code -ne 0) { $failures += "the origin did not take the markdown page: $($page.Out)" }
    $wait = Invoke-LocalServerCtl @("session", "wait", "--until", "idle", "--until", "active", "--until", "completed", "--until", "blocked",
        "--timeout", "10", "--json") $own
    if ($wait.Code -ne 0 -or $wait.Out -notmatch $id) { $failures += "an untargeted session wait on the server did not resolve its own session: $($wait.Out)" }
    $shown = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n.htmlOverlays[0] } } 30
    if (-not $shown) { $failures += "Windows never showed the server's markdown page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)" }
    else { Start-Sleep -Milliseconds 800; Save-Snapshot $Shell "server-markdown" $window }
    Invoke-LocalServerCtl @("session", "overlay", "close") $own | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's markdown page left it on Windows" }
    Note "server text page"
    $notes = Join-Path $pages "notes.txt"
    [IO.File]::WriteAllText($notes, "alpha fix`nbeta`nfix again`n")
    $page = Invoke-LocalServerCtl @("session", "overlay", "open", "--text", $notes, "--target", $id)
    if ($page.Code -ne 0) { $failures += "the origin did not take the text page: $($page.Out)" }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)) {
        $failures += "Windows never showed the server's text page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
    } else {
        Start-Sleep -Milliseconds 800
        Invoke-LocalServerCtl @("session", "overlay", "search", "fix", "--target", $id) | Out-Null
        $step = Wait-Until { $r = Invoke-LocalServerCtl @("session", "overlay", "search", "--next", "--target", $id); if ($r.Out -match "of 2") { $r } } 15
        if (-not $step) { $failures += "the origin's search on the Windows page never answered N of 2" }
        Save-Snapshot $Shell "server-text" $window
    }
    Invoke-LocalServerCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    # the panes under a shown page are disabled, and the HUD's anchors are measured from the enabled ones
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's text page left it on Windows" }
    # a server image page is fetched over the page channel and shown (#50)
    Note "server image page"
    $png = Join-Path $pages "dot.png"
    [IO.File]::WriteAllBytes($png, [Convert]::FromBase64String("iVBORw0KGgoAAAANSUhEUgAAADAAAAAgCAIAAADbtmxLAAAAMUlEQVR42u3OQQkAAAgEsItjCPtjLFuIj8ECLNP1SoSEhISEhISEhISEhISEhISELi0OYAhqyqxAPAAAAABJRU5ErkJggg=="))
    $page = Invoke-LocalServerCtl @("session", "overlay", "open", "--image", $png, "--target", $id)
    if ($page.Code -ne 0) { $failures += "the origin did not take the image page: $($page.Out)" }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)) {
        $failures += "Windows never showed the server's image page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
    } else { Start-Sleep -Milliseconds 800; Save-Snapshot $Shell "server-image" $window }
    Invoke-LocalServerCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's image page left it on Windows" }

    # a file page the server opened reaches it through the page bridge: its own submit arrives as the page's outcome (#313)
    Note "server page bridge"
    $html = Join-Path $pages "bridge.html"
    [IO.File]::WriteAllText($html, '<!doctype html><title>bridge</title><script>agterm.request("session.overlay.submit", {args: {value: "bridge-ok"}})</script>')
    $opened = Invoke-LocalServerCtl @("session", "overlay", "open", "--html", $html, "--js", "--target", $id, "--json")
    $pageId = if ($opened.Out -match '"pageID"\s*:\s*"([^"]*)"') { $Matches[1] }
    if (-not $pageId) { $failures += "the server did not open the bridge page: $($opened.Out)" }
    else {
        $result = Wait-Until { $r = Invoke-LocalServerCtl @("session", "overlay", "result", "--page", $pageId); if ($r.Out -match "submitted") { $r } } 30
        if (-not $result -or $result.Out -notmatch "bridge-ok") { $failures += "the server page's bridge submit never arrived" }
    }
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "the submitted server page stayed on Windows" }

    # the server's HUD is drawn from its whole spec: anchored with the edge margin, its own colours, a border only while
    # framed, and it clears itself at --hide-after (#118, #109)
    Note "server hud"
    $area = Wait-Until { Get-SessionArea $window } 15
    if (-not $area) { return $failures + @("no enabled pane in the server window to anchor the HUD against") }
    $hud = Invoke-LocalServerCtl @("session", "hud", "--markdown", "**tests:** 412 passed", "--detail", "done", "--position", "top-right",
        "--spinner-style", "braille", "--background-color=#5a1e1e", "--text-color=#ffffff", "--target", $id)
    if ($hud.Code -ne 0) { $failures += "the server refused the HUD: $($hud.Out)" }
    $panel = Wait-Until { Get-HudPanel $window } 15
    if (-not $panel) { $failures += "no HUD panel showed for the server's HUD" }
    else {
        Save-Snapshot $Shell "server-hud" $window
        $failures += @(Test-HudAnchor (Get-Rect $panel) $area "top-right")
        $colour = Get-ControlColour $window $panel 3 3
        if (-not (Test-Colour $colour "5a1e1e")) { $failures += "the HUD background reads $colour, not 5a1e1e" }
        Invoke-LocalServerCtl @("session", "hud", "update", "moved", "--position", "bottom-left", "--no-frame", "--target", $id) | Out-Null
        $moved = Wait-Until { $p = Get-HudPanel $window; if ($p -and -not @(Test-HudAnchor (Get-Rect $p) $area "bottom-left")) { $p } } 15
        if (-not $moved) { $failures += "the HUD did not move bottom-left: $(Get-Rect (Get-HudPanel $window) | ConvertTo-Json -Compress)" }
        else { Save-Snapshot $Shell "server-hud-moved" $window }
        Invoke-LocalServerCtl @("session", "hud", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-HudPanel $window) } 15)) { $failures += "hud close left the panel" }
    }
    $timed = Invoke-LocalServerCtl @("session", "hud", "timed", "--hide-after", "3", "--target", $id)
    if ($timed.Code -ne 0) { $failures += "the server refused the timed HUD: $($timed.Out)" }
    elseif (-not (Wait-Until { Get-HudPanel $window } 10)) { $failures += "the timed HUD never showed" }
    elseif (-not (Wait-Until { -not (Get-HudPanel $window) } 15)) { $failures += "the timed HUD outlived its --hide-after" }

    # the server's status sounds play here, its own name as the Windows counterpart, else this window's Blocked sound (#157)
    Note "server status sound"
    $log = Join-Path $state "agterm-win.log"
    $soundsBefore = @(Get-Content $log -Encoding UTF8 | ? { $_ -match " status sound .* from server" }).Count
    $set = Invoke-LocalServerCtl @("session", "status", "completed", "--sound", "Submarine", "--target", $id)
    if ($set.Code -ne 0) { $failures += "the server's status with a sound failed: $($set.Out)" }
    Invoke-LocalServerCtl @("session", "status", "blocked", "--target", $id) | Out-Null
    $played = Wait-Until {
        $lines = @(Get-Content $log -Encoding UTF8 | ? { $_ -match " status sound .* from server" } | Select-Object -Skip $soundsBefore)
        if ($lines.Count -ge 2) { $lines }
    } 15
    if (-not $played) { $failures += "the server's sounds logged: $(@(Get-Content $log -Encoding UTF8 | ? { $_ -match ' status sound ' }) -join ' | ')" }
    elseif ($played[0] -notmatch "status sound Submarine as Notification\.Mail" -or $played[1] -notmatch "status sound Mail as Notification\.Mail") {
        $failures += "the server's sounds played as: $($played -join ' | ')"
    }

    Note "close"
    Invoke-Ctl $state @("session", "split", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).hasSplit -and @(Get-Panes $window).Count -eq 1 } 30)) { $failures += "split close left the split" }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    $failures
}
