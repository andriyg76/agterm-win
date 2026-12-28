# server-panes on two servers, one body (#428): `server-panes` against a local agterm-server (local-server-cases.ps1)
# runs in hosted CI, `docker-server-panes` against the Linux agterm-server in the docker-remote container runs in the gate.
# A backend supplies the remote's name, its shell prompt, its server's agtermctl (Ctl), a way to put a page's file on the
# server (Write, returning the server's path), the agtermctl path a pane types (PaneCtl) and the line a pane types to
# print an OSC 9;4 progress report (Progress) and a program overlay's command that prints one and keeps running
# (OverlayProgress), and whether a file exists on the server (Exists). Dot-sourced by shell-cases.ps1.

$dockerServerBackend = [pscustomobject]@{
    Name = $dockerRemoteName
    Prompt = $dockerPrompt
    # each word single-quoted for the container's sh; Invoke-InContainer's line may hold no double quote
    Ctl = {
        param([string[]]$Arguments, [hashtable]$Environment = @{})
        $words = @($Arguments | % { "'" + ($_ -replace "'", "'\''") + "'" })
        Invoke-InContainer ('$HOME/.local/bin/agtermctl ' + ($words -join ' ')) $Environment
    }
    Write = {
        param([string]$Name, [byte[]]$Bytes)
        Invoke-InContainer "mkdir -p `$HOME/pages && echo $([Convert]::ToBase64String($Bytes)) | base64 -d > `$HOME/pages/$Name" | Out-Null
        "/home/agterm/pages/$Name"
    }
    PaneCtl = { '$HOME/.local/bin/agtermctl' }
    # the line a pane types to print an OSC 9;4 report, `$Report` being what follows `9;4;`
    Progress = { param([string]$Report) "printf '\033]9;4;$Report\007'" }
    OverlayProgress = { param([string]$Report) "printf '\033]9;4;$Report\007'; sleep 60" }
    # the gate's pinned agterm-server (SERVER_RELEASE) has no session.progress until a release carries #402
    SessionProgress = $false
    Exists = { param([string]$Path) (Invoke-InContainer "test -f '$Path' && echo found").Out -match 'found' }
    Probe = { param([string]$Nonce) @{ Line = "echo attached-$Nonce-`$((6*7)) on-`$(hostname)"; Expect = "attached-$Nonce-42 on-agterm-remote" } }
}

# an agterm-server session's split, swap and scratch are the server's, its ratio and focus this window's; each pane is
# typed and read on its own; the server's mail, pages, page bridge, HUD and status sounds reach this window
function Invoke-ServerPanes($Shell, $Backend) {
    $state = $Shell.State
    $serverCtl = { param([string[]]$Arguments, [hashtable]$Environment = @{}) & $Backend.Ctl $Arguments $Environment }
    $put = { param([string]$Name, [string]$Text) & $Backend.Write $Name ([Text.Encoding]::UTF8.GetBytes($Text)) }
    $paneCtl = & $Backend.PaneCtl
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.presentation.state -eq "connected" -and $n.presentation.mode -eq "presenter" } 30)) {
        return @("presentation is not a connected presenter: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)")
    }
    $failures = @()
    $own = @{ AGTERM_SESSION_ID = $id }

    # #713: remote list is the app's, so the server window in front names no window on it
    $listed = Invoke-Ctl $state @("remote", "list")
    if (-not $listed.ok -or -not @($listed.result.remotes.entries | ? { $_.label -eq $Backend.Name })) {
        $failures += "remote list with the server window in front replied $($listed | ConvertTo-Json -Compress -Depth 5)"
    }

    Note "split"
    $reply = Invoke-Ctl $state @("session", "split", "on", "--target", $id)
    if (-not $reply.ok) { return @("session split replied $($reply | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.split -and $n.hasSplit } 30)) { return @("the server row never reported its split") }
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 2 } 15)) { $failures += "$(@(Get-Panes $window).Count) terminal(s) are visible, not 2" }
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match $Backend.Prompt } 30)) { return $failures + "the server split never showed a prompt" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "right", "echo server-split-ok`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "server-split-ok" } 15)) { $failures += "the server split did not run what was typed into it" }
    if ((Get-PaneText $state $id "left") -match "server-split-ok") { $failures += "typing into the server split reached the primary pane" }
    Save-Snapshot $Shell "server-split" $window

    Note "lead (#607)"
    $lead = { param([string]$Kind) ((Get-Node $state $id).surfaces | ? { $_.kind -eq $Kind }).lead }
    foreach ($kind in "left", "right") {
        if (-not (Wait-Until { (& $lead $kind) -eq "leader" } 15)) { $failures += "the server's $kind pane reads lead '$(& $lead $kind)', not leader" }
    }
    $taken = Invoke-Ctl $state @("session", "lead", "--pane", "right", "--target", $id)
    if (-not $taken.ok) { $failures += "session lead on the leading split replied $($taken | ConvertTo-Json -Compress)" }
    $scratchLead = Invoke-Ctl $state @("session", "lead", "--pane", "scratch", "--target", $id)
    if ($scratchLead.error -ne "the scratch terminal has no lead") { $failures += "session lead --pane scratch replied $($scratchLead | ConvertTo-Json -Compress)" }

    Note "a server pane whose link drops attaches again"
    # Stop-Process ends with -1, what Windows OpenSSH reports when the server drops the connection; a record with {cmd}
    # passes the attach as one shell-quoted line ('attach' 'agterm-...'), one without (the gate's docker) as bare words
    # the attach may run under a wrapper (the gate's docker-tty.exe starts docker.exe), so look through every descendant
    $all = @(Get-CimInstance Win32_Process)
    $tree = @(); $parents = @($Shell.Process.Id)
    while ($parents.Count) {
        $children = @($all | ? { $_.ParentProcessId -in $parents -and $_.ProcessId -notin $tree.ProcessId })
        # piped, not @($children.ProcessId): that is @($null) when nothing is left, and the walk never ends
        $tree += $children; $parents = @($children | % ProcessId)
    }
    $attaches = @($tree | ? { $_.CommandLine -match "'?\battach'? '?agterm-[0-9a-f]{32}\b" })
    $roots = @($attaches | ? { $_.ParentProcessId -notin $attaches.ProcessId })
    if ($roots.Count -lt 2) {
        $failures += "found $($roots.Count) pane attach process(es), not 2, among: $(@($tree | % { "$($_.ProcessId)<$($_.ParentProcessId) $($_.CommandLine)" }) -join ' | ')"
    }
    $attaches | % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if (Wait-Until { (Get-PaneText $state $id "left") -match "Reconnecting" -or (Get-PaneText $state $id "left") -match "exited with code" } 10) {
        Save-Snapshot $Shell "server-pane-link-lost" $window
    }
    foreach ($kind in "left", "right") {
        $probe = & $Backend.Probe "back-$kind"
        if (-not (Wait-Until {
            if ((Get-PaneText $state $id $kind) -match [regex]::Escape($probe.Expect)) { return $true }
            Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", $kind, "$($probe.Line)`r") | Out-Null
            $false
        } 45)) { $failures += "the server's $kind pane did not attach again after its link dropped: $(Get-PaneText $state $id $kind)" }
    }
    Save-Snapshot $Shell "server-pane-reattached" $window

    Note "a restarted server pane leads its new shell (#594)"
    # a pane at its shell prompt has nothing to replay, so the restart names a line; the shell comes back after it
    $restart = Invoke-Ctl $state @("session", "restart", "--pane", "left", "--command", "echo restarted-left", "--target", $id)
    if ($restart.error -match "too old") { Note "the server predates session.restart: $($restart.error)" }
    elseif (-not $restart.ok) { $failures += "session restart on the server row replied $($restart | ConvertTo-Json -Compress -Depth 4)" }
    elseif (-not (Wait-Until { (& $lead "left") -eq "leader" -and (Get-PaneText $state $id "left") -match $Backend.Prompt } 30)) {
        $failures += "the restarted server pane reads lead '$(& $lead "left")'"
    }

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
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 1 -and (Get-PaneText $state $id "scratch") -match $Backend.Prompt } 30)) {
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
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "left", "$paneCtl msg send --to ${id}:right server-mail-ok`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneNode $state $id "right").pendingMessages -eq 1 } 30)) {
        $failures += "the server split never showed one pending message: $(Get-PaneText $state $id 'left')"
    }
    $event = Wait-Until { if (Test-Path $out) { $text = Get-Content $out -Raw; if ($text -match $id) { $text } } } 15
    if (-not $event) { $failures += "no message event for the server row: '$(if (Test-Path $out) { Get-Content $out -Raw })'" }
    Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue
    $refused = Invoke-Ctl $state @("msg", "send", "--to", "${id}:left", "x")
    if (@($refused.result.rejected)[0].detail -ne "remote session") { $failures += "a Windows send to the server row replied $($refused | ConvertTo-Json -Compress -Depth 5)" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "right", "$paneCtl msg read --ack`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "server-mail-ok" } 15)) { $failures += "the server split did not read its mail" }
    if (-not (Wait-Until { -not (Get-PaneNode $state $id "right").pendingMessages } 15)) { $failures += "the ack left the server mail pending" }

    # Windows lists page.content and page.text, so the origin hands its markdown and text pages over, and a search the
    # origin runs is answered by the page Windows shows (#156); with no --target the server's own pane is meant (#272)
    Note "server markdown page"
    $png = & $Backend.Write "dot.png" ([Convert]::FromBase64String("iVBORw0KGgoAAAANSUhEUgAAADAAAAAgCAIAAADbtmxLAAAAMUlEQVR42u3OQQkAAAgEsItjCPtjLFuIj8ECLNP1SoSEhISEhISEhISEhISEhISELi0OYAhqyqxAPAAAAABJRU5ErkJggg=="))
    # the picture beside the page comes over the page channel, from a Windows server's drive folder too (#470)
    $markdown = & $put "page.md" "# Server page`n`n- **one**`n- two`n`n![dot](dot.png)`n"
    $page = & $serverCtl @("session", "overlay", "open", "--markdown", $markdown) $own
    if ($page.Code -ne 0) { $failures += "the origin did not take the markdown page: $($page.Out)" }
    $wait = & $serverCtl @("session", "wait", "--until", "idle", "--until", "active", "--until", "completed", "--until", "blocked",
        "--timeout", "10", "--json") $own
    if ($wait.Code -ne 0 -or $wait.Out -notmatch $id) { $failures += "an untargeted session wait on the server did not resolve its own session: $($wait.Out)" }
    $shown = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n.htmlOverlays[0] } } 30
    if (-not $shown) { $failures += "Windows never showed the server's markdown page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)" }
    else { Start-Sleep -Milliseconds 800; Save-Snapshot $Shell "server-markdown" $window }
    & $serverCtl @("session", "overlay", "close") $own | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's markdown page left it on Windows" }
    Note "server text page"
    $notes = & $put "notes.txt" "alpha fix`nbeta`nfix again`n"
    $page = & $serverCtl @("session", "overlay", "open", "--text", $notes, "--target", $id)
    if ($page.Code -ne 0) { $failures += "the origin did not take the text page: $($page.Out)" }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)) {
        $failures += "Windows never showed the server's text page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
    } else {
        Start-Sleep -Milliseconds 800
        & $serverCtl @("session", "overlay", "search", "fix", "--target", $id) | Out-Null
        $step = Wait-Until { $r = & $serverCtl @("session", "overlay", "search", "--next", "--target", $id); if ($r.Out -match "of 2") { $r } } 15
        if (-not $step) { $failures += "the origin's search on the Windows page never answered N of 2" }
        Save-Snapshot $Shell "server-text" $window
    }
    & $serverCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    # the panes under a shown page are disabled, and the HUD's anchors are measured from the enabled ones
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's text page left it on Windows" }
    # the origin refuses to open a missing file, so a server text page fails when its file goes after it opened: the
    # Windows page shows the failure card on a Reload, and a Reload once the file is back shows it; a backend whose
    # files are not on this disk (Docker) skips it
    Note "server text page whose file goes"
    $later = & $put "later.txt" "here first`n"
    if (-not (Test-Path $later)) { Write-Host "server-panes: the server's files are not on this disk; the gone-file step is skipped" }
    else {
        $page = & $serverCtl @("session", "overlay", "open", "--text", $later, "--target", $id)
        if ($page.Code -ne 0) { $failures += "the origin did not take later.txt: $($page.Out)" }
        elseif (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)) {
            $failures += "Windows never showed later.txt: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
        } else {
            Remove-Item $later
            Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id) | Out-Null
            if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "failed" -and (Get-FailureCard $window) } 30)) {
                $failures += "a Reload after the server's file went did not fail with the card: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
            } else { Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "server-text-gone" $window }
            & $put "later.txt" "back again`n" | Out-Null
            Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id) | Out-Null
            if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" -and -not (Get-FailureCard $window) } 30)) {
                $failures += "a Reload after the server's file came back did not show it: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
            } else { Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "server-text-back" $window }
        }
        & $serverCtl @("session", "overlay", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing later.txt left it on Windows" }
    }
    # a server image page is fetched over the page channel and shown (#50)
    Note "server image page"
    $page = & $serverCtl @("session", "overlay", "open", "--image", $png, "--target", $id)
    if ($page.Code -ne 0) { $failures += "the origin did not take the image page: $($page.Out)" }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)) {
        $failures += "Windows never showed the server's image page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
    } else { Start-Sleep -Milliseconds 800; Save-Snapshot $Shell "server-image" $window }
    & $serverCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's image page left it on Windows" }

    # Windows lists page.pdf (#405): the origin's pdf page shows here with page scripts off; $pdfWithScript is
    # overlay-cases.ps1's file, whose open action would raise an alert
    Note "server pdf page"
    $pdf = & $Backend.Write "script.pdf" ([Convert]::FromBase64String($pdfWithScript))
    $page = & $serverCtl @("session", "overlay", "open", "--pdf", $pdf, "--target", $id)
    if ($page.Code -ne 0) { $failures += "the origin did not take the pdf page: $($page.Out)" }
    $shown = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n.htmlOverlays[0] } } 30
    if (-not $shown) { $failures += "Windows never showed the server's pdf page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)" }
    else { Start-Sleep 3; Save-Snapshot $Shell "server-pdf" $window }
    & $serverCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the server's pdf page left it on Windows" }

    # a file page the server opened reaches it through the page bridge: its own submit arrives as the page's outcome (#313)
    Note "server page bridge"
    $html = & $put "bridge.html" '<!doctype html><title>bridge</title><script>agterm.request("session.overlay.submit", {args: {value: "bridge-ok"}})</script>'
    $opened = & $serverCtl @("session", "overlay", "open", "--html", $html, "--js", "--target", $id, "--json")
    $pageId = if ($opened.Out -match '"pageID"\s*:\s*"([^"]*)"') { $Matches[1] }
    if (-not $pageId) { $failures += "the server did not open the bridge page: $($opened.Out)" }
    else {
        $result = Wait-Until { $r = & $serverCtl @("session", "overlay", "result", "--page", $pageId); if ($r.Out -match "submitted") { $r } } 30
        if (-not $result -or $result.Out -notmatch "bridge-ok") { $failures += "the server page's bridge submit never arrived" }
    }
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "the submitted server page stayed on Windows" }

    # the server's HUD is drawn from its whole spec: anchored with the edge margin, its own colours, a border only while
    # framed, and it clears itself at --hide-after (#118, #109)
    Note "server hud"
    $area = Wait-Until { Get-SessionArea $window } 15
    if (-not $area) { return $failures + @("no enabled pane in the server window to anchor the HUD against") }
    $hud = & $serverCtl @("session", "hud", "--markdown", "**tests:** 412 passed", "--detail", "done", "--position", "top-right",
        "--spinner-style", "braille", "--background-color=#5a1e1e", "--text-color=#ffffff", "--target", $id)
    if ($hud.Code -ne 0) { $failures += "the server refused the HUD: $($hud.Out)" }
    $panel = Wait-Until { Get-HudPanel $window } 15
    if (-not $panel) { $failures += "no HUD panel showed for the server's HUD" }
    else {
        Save-Snapshot $Shell "server-hud" $window
        $failures += @(Test-HudAnchor (Get-Rect $panel) $area "top-right")
        $colour = Get-ControlColour $window $panel 3 3
        if (-not (Test-Colour $colour "5a1e1e")) { $failures += "the HUD background reads $colour, not 5a1e1e" }
        & $serverCtl @("session", "hud", "update", "moved", "--position", "bottom-left", "--no-frame", "--target", $id) | Out-Null
        $moved = Wait-Until { $p = Get-HudPanel $window; if ($p -and -not @(Test-HudAnchor (Get-Rect $p) $area "bottom-left")) { $p } } 15
        if (-not $moved) { $failures += "the HUD did not move bottom-left: $(Get-Rect (Get-HudPanel $window) | ConvertTo-Json -Compress)" }
        else { Save-Snapshot $Shell "server-hud-moved" $window }
        & $serverCtl @("session", "hud", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-HudPanel $window) } 15)) { $failures += "hud close left the panel" }
    }
    # a link in the server's HUD takes a Ctrl+click here as in a local HUD, and no other click (#863)
    Note "server hud link"
    $hud = & $serverCtl @("session", "hud", "--markdown", "deployed: [the build](http://127.0.0.1:9/server-hud)", "--target", $id)
    if ($hud.Code -ne 0) { $failures += "the server refused the HUD with a link: $($hud.Out)" }
    elseif (-not ($terminal = Wait-Until { Get-HudTerminal $window } 15)) { $failures += "no HUD panel showed for the server's HUD with a link" }
    else {
        $link = Find-HudLink $terminal
        if ($link.Plain) { $failures += "the server's HUD took the pointer at $($link.Plain) points without Ctrl" }
        if (-not $link.Point) { $failures += "no point of the server HUD's link takes a Ctrl+click" }
        else { $failures += @(Test-HudLinkHover $Shell $window $link.Point "server-hud-link-hover") }
    }
    & $serverCtl @("session", "hud", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-HudPanel $window) } 15)) { $failures += "hud close left the linked panel" }
    $timed = & $serverCtl @("session", "hud", "timed", "--hide-after", "3", "--target", $id)
    if ($timed.Code -ne 0) { $failures += "the server refused the timed HUD: $($timed.Out)" }
    elseif (-not (Wait-Until { Get-HudPanel $window } 10)) { $failures += "the timed HUD never showed" }
    elseif (-not (Wait-Until { -not (Get-HudPanel $window) } 15)) { $failures += "the timed HUD outlived its --hide-after" }

    # a HUD the server anchors to a pane sits over that pane here (#887), and a HUD for a session not in view selects
    # nothing (#888)
    Note "server hud on a pane"
    # the panes are read before the HUD, whose panel is a terminal window too
    $panes = @(Wait-Until { $shown = @(Get-Panes $window | Sort-Object { (Get-Rect $_).Left }); if ($shown.Count -eq 2) { , $shown } } 15)
    $hud = & $serverCtl @("session", "hud", "over the split", "--pane", "right", "--target", $id)
    if ($panes.Count -ne 2) { $failures += "$(@(Get-Panes $window).Count) terminal(s) are visible before the pane HUD, not 2: split $((Get-Node $state $id).split)" }
    elseif ($hud.Code -ne 0) { $failures += "the server refused the pane HUD: $($hud.Out)" }
    elseif (-not ($panel = Wait-Until { Get-HudPanel $window } 15)) { $failures += "no HUD panel showed for the server's --pane right HUD: hud $((Get-Node $state $id).hud | ConvertTo-Json -Compress)" }
    else {
        $box = Get-Rect $panel; $right = Get-Rect $panes[1]
        $x = ($box.Left + $box.Right) / 2; $y = ($box.Top + $box.Bottom) / 2
        if ($x -lt $right.Left -or $x -gt $right.Right -or $y -lt $right.Top -or $y -gt $right.Bottom) {
            $failures += "the --pane right HUD sits at $($box | ConvertTo-Json -Compress), outside the right pane $($right | ConvertTo-Json -Compress)"
        } else { Save-Snapshot $Shell "server-hud-pane" $window }
    }
    & $serverCtl @("session", "hud", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-HudPanel $window) } 15)) { $failures += "hud close left the pane panel" }
    $second = New-ServerSession $state $Backend
    if ($second.Failure) { $failures += "a second server session: $($second.Failure)" }
    else {
        $other = $second.Id
        Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
        & $serverCtl @("session", "hud", "elsewhere", "--target", $other) | Out-Null
        if (-not (Wait-Until { (Get-Node $state $other).hud } 15)) { $failures += "the HUD on the session not in view never reached its row" }
        elseif (-not (Get-Node $state $id).active) { $failures += "the server's HUD on session $other moved the selection off $id" }
        & $serverCtl @("session", "hud", "close", "--target", $other) | Out-Null
        Invoke-Ctl $state @("session", "close", "--target", $other) | Out-Null
    }

    # the server's status sounds play here, its own name as the Windows counterpart, else this window's Blocked sound (#157)
    Note "server status sound"
    $log = Join-Path $state "agterm-win.log"
    $soundsBefore = @(Get-Content $log -Encoding UTF8 | ? { $_ -match " status sound .* from server" }).Count
    $set = & $serverCtl @("session", "status", "completed", "--sound", "Submarine", "--target", $id)
    if ($set.Code -ne 0) { $failures += "the server's status with a sound failed: $($set.Out)" }
    & $serverCtl @("session", "status", "blocked", "--target", $id) | Out-Null
    $played = Wait-Until {
        $lines = @(Get-Content $log -Encoding UTF8 | ? { $_ -match " status sound .* from server" } | Select-Object -Skip $soundsBefore)
        if ($lines.Count -ge 2) { $lines }
    } 15
    if (-not $played) { $failures += "the server's sounds logged: $(@(Get-Content $log -Encoding UTF8 | ? { $_ -match ' status sound ' }) -join ' | ')" }
    elseif ($played[0] -notmatch "status sound Submarine as Notification\.Mail" -or $played[1] -notmatch "status sound Mail as Notification\.Mail") {
        $failures += "the server's sounds played as: $($played -join ' | ')"
    }

    # a review the server opens marks its session blocked here, though agterm-win does not show reviews yet, and a cancel
    # through the CLI clears that (upstream #1468)
    Note "server review blocks the row until it is cancelled"
    & $serverCtl @("session", "status", "idle", "--target", $id) | Out-Null
    $doc = & $put "review.md" "# plan`n`none line`n"
    # a review names a POSIX path, so only a Linux agterm-server (the docker backend) takes one
    if (-not $doc.StartsWith("/")) { Write-Host "server-panes: a Windows agterm-server opens no review; the review step is skipped" }
    else {
        $opened = & $serverCtl @("review", "open", $doc, "--target", $id)
        $review = "$($opened.Out)".Trim()
        if ($opened.Code -ne 0 -or -not $review) { $failures += "the server's review open: $($opened.Out)" }
        elseif (-not (Wait-Until { (Get-Node $state $id).status -eq "blocked" } 15)) {
            $failures += "a review open on the server left the row $((Get-Node $state $id).status)"
        } else {
            Save-Snapshot $Shell "server-review-blocked" $window
            $cancel = & $serverCtl @("review", "cancel", $review)
            if ($cancel.Code -ne 0) { $failures += "review cancel failed: $($cancel.Out)" }
            elseif (-not (Wait-Until { -not (Get-Node $state $id).status } 15)) {
                $failures += "a cancelled review left the row $((Get-Node $state $id).status)"
            }
        }
    }

    # a server pane's OSC 9;4 report, parsed by the Windows terminal attached to it, reads back and draws the bar (#400)
    Note "server progress"
    # the row shows the focused terminal's report, and the mail step left the split focused
    Invoke-Ctl $state @("session", "focus", "left", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "left", "$(& $Backend.Progress '1;37')`r") | Out-Null
    $read = Wait-Until { $p = @((Get-Node $state $id).progress | ? { $_ }); if ($p) { $p[0] } } 15
    if (-not $read -or "$($read.pane):$($read.state):$($read.percent)" -ne "left:set:37") {
        $failures += "the server pane's progress reads $((Get-Node $state $id).progress | ConvertTo-Json -Compress)"
    } else { Start-Sleep -Milliseconds 300; Save-Snapshot $Shell "server-progress" $window }
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "left", "$(& $Backend.Progress '0')`r") | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).progress } 15)) { $failures += "9;4;0 left the server pane's progress" }

    # a program overlay the server opens reports for the row it covers, under its own slot, and closing it clears it (#401)
    Note "server overlay progress"
    $opened = & $serverCtl @("session", "overlay", "open", (& $Backend.OverlayProgress '1;64'), "--target", $id)
    if ($opened.Code -ne 0) { $failures += "the server's overlay open failed: $($opened.Out)" }
    $read = Wait-Until { @((Get-Node $state $id).progress | ? { $_.pane -eq "overlay" }) | Select-Object -First 1 } 20
    if (-not $read -or "$($read.state):$($read.percent)" -ne "set:64") {
        $failures += "the server overlay's progress reads $((Get-Node $state $id).progress | ConvertTo-Json -Compress)"
    } else { Start-Sleep -Milliseconds 300; Save-Snapshot $Shell "server-overlay-progress" $window }
    & $serverCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).progress } 15)) {
        $failures += "closing the server overlay left progress $((Get-Node $state $id).progress | ConvertTo-Json -Compress)"
    }

    # session.progress on a server session runs on the server, from this window and from the server's own agtermctl,
    # and the server's stream mirrors the bar here (#402)
    Note "server session progress command"
    if (-not $Backend.SessionProgress) { Note "skipped: this backend's pinned agterm-server predates session.progress" }
    else {
        $read = { $p = @((Get-Node $state $id).progress | ? { $_ }); if ($p) { "$($p[0].pane):$($p[0].state):$($p[0].percent)" } }
        $here = Invoke-Ctl $state @("session", "progress", "set", "55", "--target", $id)
        if (-not $here.ok) { $failures += "session progress on the server session replied $($here | ConvertTo-Json -Compress)" }
        elseif (-not (Wait-Until { (& $read) -eq "left:set:55" } 15)) { $failures += "this window's write reads $(& $read)" }
        else { Start-Sleep -Milliseconds 300; Save-Snapshot $Shell "server-progress-command" $window }
        $there = & $serverCtl @("session", "progress", "pause", "70", "--target", $id)
        if ($there.Code -ne 0) { $failures += "the server's session progress failed: $($there.Out)" }
        elseif (-not (Wait-Until { (& $read) -eq "left:pause:70" } 15)) { $failures += "the server's write reads $(& $read)" }
        Invoke-Ctl $state @("session", "progress", "clear", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $id).progress } 15)) { $failures += "clear left the server session's progress $(& $read)" }
    }

    # a file pasted into a server pane is copied to the server, whose path is pasted (#504)
    Note "server paste copies files"
    $source = Join-Path ([IO.Path]::GetTempPath()) "paste-504-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Force $source | Out-Null
    $file = Join-Path $source "note-504.txt"
    Set-Content -LiteralPath $file "pasted-504" -NoNewline
    Set-ClipboardFiles @($file)
    $pasted = Invoke-Ctl $state @("session", "paste", "--target", $id)
    # a long path wraps, so the pane's lines are joined first
    $staged = { if (((Get-PaneText $state $id "left") -replace "`r?`n", "") -match '([A-Za-z]:[\\/][^"\s>]*|/[^\s'']*)note-504\.txt') { $Matches[1] + "note-504.txt" } }
    if (-not $pasted.ok) { $failures += "session paste of a file replied $($pasted | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { & $staged } 30)) { $failures += "the server's path never showed: $(Get-PaneText $state $id 'left')" }
    else {
        $copied = & $staged
        if ($copied -eq $file -or $copied -notmatch 'paste') { $failures += "the pane got '$copied', not a path the server staged" }
        elseif (-not (& $Backend.Exists $copied)) { $failures += "the server has no file at $copied" }
        # the copy's progress panel closes once its paths are pasted
        elseif (-not (Wait-Until { -not (Get-HudPanel $window) } 5)) { $failures += "the paste's progress panel outlived the copy" }
        else { Save-Snapshot $Shell "server-paste" $window }
    }

    # a server's --accept-files page takes a real Ctrl+V as paths on the server, the file copied there first (#408)
    Note "server page takes pasted files"
    $accept = & $put "accept.html" ('<!doctype html><title>accept</title><script>addEventListener("agterm:files", (e) => ' +
        'agterm.request("session.overlay.submit", {args: {value: e.detail.kind + "|" + e.detail.paths.join("|")}}))</script><p>Paste here</p>')
    $opened = & $serverCtl @("session", "overlay", "open", "--html", $accept, "--js", "--accept-files", "--target", $id, "--json")
    $pageId = if ($opened.Out -match '"pageID"\s*:\s*"([^"]*)"') { $Matches[1] }
    $shown = $pageId -and (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)
    $frame = if ($shown) { [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1 }
    if (-not $frame) { $failures += "Windows never showed the server's accepting page: $($opened.Out)" }
    elseif (-not (Bring-Front $window)) { $failures += "could not bring the window forward for real input" }
    else {
        Set-ClipboardFiles @($file)
        $result = Paste-IntoPage $frame { $r = & $serverCtl @("session", "overlay", "result", "--page", $pageId); if ($r.Out -match "submitted") { $r } }
        # the result is JSON, whose encoder writes / as \/
        $got = if ($result -and $result.Out -match 'paste\|([^"\r\n]*note-504\.txt)') { $Matches[1] -replace '\\/', '/' }
        if (-not $got) { $failures += "the server page never got the pasted file: $($result.Out)" }
        elseif ($got -eq $file -or -not (& $Backend.Exists $got)) { $failures += "the server page got '$got', not a file the server staged" }
    }
    & $serverCtl @("session", "overlay", "close", "--target", $id) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15 | Out-Null
    Remove-Item -Recurse -Force $source -ErrorAction SilentlyContinue

    Note "close"
    Invoke-Ctl $state @("session", "split", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).hasSplit -and @(Get-Panes $window).Count -eq 1 } 30)) { $failures += "split close left the split" }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    $failures
}

$shellPreparations["server-panes"] = { param($state) Start-LocalServer $state @{ blockedStatusSound = "Mail" } }
$shellLaunches["server-panes"] = $localServerLaunch
$shellCaseLimits["server-panes"] = 420
$shellTeardowns["server-panes"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-panes"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    Invoke-ServerPanes $Shell $localServerBackend
}

# the same on the Linux agterm-server (needs Docker with Linux containers): kept in the gate while we ship our own server
$shellPreparations["docker-server-panes"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"blockedStatusSound": "Mail"}'
    Start-DockerRemote $state
}
$shellCaseLimits["docker-server-panes"] = 420
$shellTeardowns["docker-server-panes"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-panes"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    Invoke-ServerPanes $Shell $dockerServerBackend
}
