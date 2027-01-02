# Local and WSL catalog overlay integration cases. Dot-sourced by shell-cases.ps1 after wsl-cases.ps1 (uses Get-WSLServer, $absent).

$overlayFixtures = Join-Path $PSScriptRoot "fixtures"
$overlayBogusSession = "00000000-0000-0000-0000-000000000011"

function Initialize-OverlayServerLaunch {
    param([string]$State)
    $dist = if ($env:AGTERM_WIN_GATE_WSL) { $env:AGTERM_WIN_GATE_WSL } else { $absent }
    Set-RemoteProperties $State @($dist) @{ $dist = "atLaunch" }
}

# Returns $null on success, or an array of failure strings.
function Connect-OverlayServerCatalogSession {
    param($Shell)
    $state = $Shell.State
    $dist = $env:AGTERM_WIN_GATE_WSL
    $failures = @()
    $server = Wait-Until { $s = Get-WSLServer $state $dist; if ($s.started) { $s } } 20
    if (-not $server) { return ,@("$dist did not start") }
    $connected = Wait-Until { $s = Get-WSLServer $state $dist; if ($s.connected) { $s } } 120
    if (-not $connected) { return ,@("AGTERM_WIN_GATE_WSL=$dist never reached connected") }
    $tree = (Invoke-Ctl $state @("tree", "--window", $connected.id)).result.tree
    $workspace = @($tree.workspaces | Select-Object -First 1)
    if (-not $workspace) { return ,@("no server workspace in tree") }
    $row = Invoke-Ctl $state @("session", "new", "--workspace", $workspace.id)
    if (-not $row.ok) { return ,@("session new on server replied $($row | ConvertTo-Json -Compress)") }
    $id = $row.result.id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $node = Wait-Until { Get-Node $state $id }
    if (-not $node) { return ,@("new server session $id is missing from tree") }
    # `presenters` is the origin's count of its viewers; this window reads its own stream back as `presentation`
    $presented = Wait-Until { $n = Get-Node $state $id; if ($n.presentation.state -eq "connected" -and $n.presentation.mode -eq "presenter") { $n } } 30
    if (-not $presented) {
        # a second viewer of the same server is granted mirror only; the gate needs a server no other agterm-win presents
        $failures += "presentation is not a connected presenter: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)"
        Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    }
    if ($failures.Count) { return ,$failures }
    $id
}

$shellPreparations["overlay-server-disconnected"] = { param($state) Initialize-OverlayServerLaunch $state }
$shellPreparations["overlay-server-program"] = { param($state) Initialize-OverlayServerLaunch $state }
$shellPreparations["overlay-server-html"] = { param($state) Initialize-OverlayServerLaunch $state }
$shellPreparations["server-status"] = { param($state) Initialize-OverlayServerLaunch $state }

# Local ctl refusals without opening a program overlay.
$shellCases["overlay-local-refusals"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $bogus = "00000000-0000-0000-0000-000000000099"
    $missing = Invoke-Ctl $state @("session", "overlay", "open", "echo x", "--target", $bogus)
    if ($missing.error -ne "no such session: $bogus") { $failures += "missing session replied $($missing | ConvertTo-Json -Compress)" }
    $id = New-PowerShellSession $state
    if (-not $id) { return $failures + @("no local session for overlay refusals") }
    $noOverlay = Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)
    if ($noOverlay.error -ne "no overlay") { $failures += "overlay text with no overlay replied $($noOverlay | ConvertTo-Json -Compress)" }
    $closeEmpty = Invoke-Ctl $state @("session", "overlay", "close", "--target", $id)
    if ($closeEmpty.error -ne "no overlay") { $failures += "overlay close with no overlay replied $($closeEmpty | ConvertTo-Json -Compress)" }
    $failures
}

# a local HUD reads back from tree, leaves the terminal typable, is replaced by an overlay, and hides after its timer
$shellCases["hud-local"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $open = Invoke-Ctl $state @("session", "hud", "open", "building agterm", "--detail", "step 1 of 3", "--spinner", "--position", "top", "--target", $id)
    if (-not $open.ok) { return @("hud open replied $($open | ConvertTo-Json -Compress)") }
    $hud = (Get-Node $state $id).hud
    if ($hud.message -ne "building agterm" -or $hud.detail -ne "step 1 of 3" -or $hud.position -ne "top-center" -or -not $hud.sizePercent) {
        $failures += "tree reads hud $($hud | ConvertTo-Json -Compress)"
    }
    Invoke-Ctl $state @("session", "type", "echo under-the-hud`r", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -match "under-the-hud" })) {
        $failures += "the terminal under the hud did not take typing"
    }
    Save-Snapshot $Shell "hud"
    # a file dropped from another process on the HUD reaches the pane under it, as a click does (upstream 9da171275)
    $panel = Wait-Until { Get-HudPanel $Shell.Process.MainWindowHandle } 10
    if (-not $panel) { $failures += "no HUD panel to drop a file on" }
    else {
        $dropped = Join-Path $env:TEMP "hd-$([guid]::NewGuid().ToString("N").Substring(0, 6)).txt"
        Set-Content $dropped "dropped" -Encoding ascii
        $box = Get-Rect $panel
        $out = "$dropped.out"
        $dragger = Start-Process powershell -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$(Join-Path $PSScriptRoot "drag-file.ps1")`"", "-Path", "`"$dropped`"",
            "-X", [int](($box.Left + $box.Right) / 2), "-Y", [int](($box.Top + $box.Bottom) / 2))
        $ended = $dragger.WaitForExit(40000)
        if (-not $ended) {
            $dragger.Kill()
            Add-Type -Namespace DragFile -Name Mouse -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, uint d, UIntPtr e);'
            [DragFile.Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
        }
        $drag = "$(Get-Content $out -Raw -ErrorAction SilentlyContinue)"
        Remove-Item $out -ErrorAction SilentlyContinue
        $name = Split-Path $dropped -Leaf
        if (-not $ended -or $dragger.ExitCode -eq 3) {
            # OLE's drag loop heard none of the injected mouse input on this desktop, so nothing was dropped: checked by hand
            Skip-Step "hud drop: the drag never ended on this desktop, so a drop on the HUD is checked by hand ($($drag.Trim()))"
        } elseif (-not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -match [regex]::Escape($name) } 10)) {
            $failures += "a file dropped on the HUD never reached the pane under it ($($drag.Trim()))"
        } else { Save-Snapshot $Shell "hud-drop" }
        Remove-Item $dropped -ErrorAction SilentlyContinue
    }
    $update = Invoke-Ctl $state @("session", "hud", "update", "tests passed", "--target", $id)
    if (-not $update.ok -or (Get-Node $state $id).hud.message -ne "tests passed") { $failures += "hud update replied $($update | ConvertTo-Json -Compress)" }
    $overlay = Invoke-Ctl $state @("session", "overlay", "open", "echo replaced& pause", "--target", $id)
    $node = Get-Node $state $id
    if (-not $overlay.ok -or $node.hud -or -not $node.overlay) { $failures += "overlay open over the hud left hud '$($node.hud | ConvertTo-Json -Compress)'" }
    $refused = Invoke-Ctl $state @("session", "hud", "open", "late", "--target", $id)
    if ($refused.error -ne "overlay already open") { $failures += "hud over a program replied $($refused | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $timed = Invoke-Ctl $state @("session", "hud", "open", "short", "--hide-after", "1", "--target", $id)
    if (-not $timed.ok) { $failures += "hud --hide-after replied $($timed | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $id).hud } 10)) { $failures += "a --hide-after 1 hud stayed" }
    $none = Invoke-Ctl $state @("session", "hud", "close", "--target", $id)
    if ($none.error -ne "no hud") { $failures += "hud close with no hud replied $($none | ConvertTo-Json -Compress)" }
    $failures
}

# an overlay takes the keyboard: Close Session's chord closes it and leaves the session; an exited --wait one closes on a key
$shellCases["overlay-keys"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $Shell.Process.Refresh()
    $window = $Shell.Process.MainWindowHandle
    $failures = @()
    Invoke-Ctl $state @("session", "overlay", "open", "ping -n 60 127.0.0.1", "--size-percent", "50", "--target", $id) | Out-Null
    $frame = Wait-Until { [AgtermWin32]::VisibleChildren($window, "agterm-overlay") | Select-Object -First 1 } 5
    if (-not $frame) { return @("no overlay frame came up") }
    $terminal = [AgtermWin32]::VisibleChildren($frame, "agterm-native") | Select-Object -First 1
    Save-Snapshot $Shell "overlay-open"
    [AgtermInput]::FocusOn($terminal)
    [AgtermInput]::SendChord($terminal, 0x4A, $false, $true)
    if (-not (Wait-Until { @((Get-Node $state $id).hiddenOverlays) -contains "session" } 5)) {
        $failures += "Ctrl+Alt+J did not hide the overlay"
    }
    $primary = [AgtermWin32]::VisibleChildren($window, "agterm-native") | Select-Object -First 1
    [AgtermInput]::FocusOn($primary)
    [AgtermInput]::SendChord($primary, 0x4A, $false, $true)
    if (-not (Wait-Until { @((Get-Node $state $id).hiddenOverlays) -notcontains "session" } 5)) {
        $failures += "Ctrl+Alt+J did not restore the overlay"
    }
    [AgtermInput]::FocusOn($terminal)
    [AgtermInput]::SendChord($terminal, 0x57, $false)
    if (-not (Wait-Until { -not (Get-Node $state $id).overlay } 5)) { $failures += "Ctrl+W left the overlay open" }
    if (-not (Get-Node $state $id)) { $failures += "Ctrl+W closed the session under the overlay" }
    if ([AgtermWin32]::VisibleChildren($window, "agterm-overlay").Count) { $failures += "the overlay's frame outlived it" }
    Invoke-Ctl $state @("session", "overlay", "open", "echo done", "--wait", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text -match "Press any key" })) {
        return $failures + "an exited --wait overlay does not offer to close: '$((Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text)'"
    }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-overlay") | Select-Object -First 1
    $terminal = [AgtermWin32]::VisibleChildren($frame, "agterm-native") | Select-Object -First 1
    [AgtermInput]::FocusOn($terminal)
    [AgtermInput]::SendChord($terminal, 0x41, $false)
    if (-not (Wait-Until { -not (Get-Node $state $id).overlay } 5)) { $failures += "a key left the exited --wait overlay open" }
    $result = Invoke-Ctl $state @("session", "overlay", "result", "--target", $id)
    if ($result.result.exitCode -ne 0) { $failures += "result after the key replied $($result | ConvertTo-Json -Compress)" }
    $failures
}

# #340: an overlay agtermctl opens over the selected session takes the keyboard, wherever focus was in the window.
$shellCases["overlay-takes-keyboard"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $Shell.Process.Refresh()
    $window = $Shell.Process.MainWindowHandle
    if (-not (Bring-Front $window)) {
        $front = [AgtermInput]::GetForegroundWindow()
        Note "not run: Windows keeps '$([AgtermWin32]::ClassOf($front))' in front, and only a window in front takes the keyboard"
        return @()
    }
    $tree = Get-SidebarView $window
    if (-not $tree) { return @("no sidebar tree") }
    [AgtermInput]::FocusOn($tree)
    if ([AgtermInput]::FocusOf($window) -ne $tree) { return @("the sidebar did not take the keyboard") }
    Invoke-Ctl $state @("session", "overlay", "open", "ping -n 60 127.0.0.1", "--target", $id) | Out-Null
    $frame = Wait-Until { [AgtermWin32]::VisibleChildren($window, "agterm-overlay") | Select-Object -First 1 } 5
    if (-not $frame) { return @("no overlay frame came up") }
    $terminal = [AgtermWin32]::VisibleChildren($frame, "agterm-native") | Select-Object -First 1
    $failures = @()
    if (-not (Wait-Until { [AgtermInput]::FocusOf($window) -eq $terminal } 5)) {
        $focus = [AgtermInput]::FocusOf($window)
        $failures += "the keyboard stayed on '$([AgtermWin32]::ClassOf($focus))', not the new overlay"
    }
    Save-Snapshot $Shell "overlay-takes-keyboard"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

$shellCases["overlay-local-program"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "echo overlay-text& exit /b 4", "--wait", "--size-percent", "60", "--target", $id)
    if (-not $open.ok) { return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    $node = Get-Node $state $id
    if (-not $node.overlay -or $node.overlaySizePercent -ne 60) { $failures += "tree reads overlay '$($node.overlay)' at '$($node.overlaySizePercent)'" }
    if (-not (Wait-Until { (Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text -match "overlay-text" })) {
        $failures += "overlay text is '$((Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text)'"
    }
    if ((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -match "overlay-text") { $failures += "session text read the overlay" }
    $running = Invoke-Ctl $state @("session", "overlay", "result", "--target", $id)
    if ($running.error -ne "overlay still running") { $failures += "a --wait overlay's result replied $($running | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "floating"
    Invoke-Ctl $state @("session", "overlay", "hide", "--target", $id) | Out-Null
    if (@((Get-Node $state $id).hiddenOverlays) -notcontains "session") { $failures += "hide left hiddenOverlays '$((Get-Node $state $id).hiddenOverlays)'" }
    Save-Snapshot $Shell "hidden"
    $again = Invoke-Ctl $state @("session", "overlay", "open", "dir", "--target", $id)
    if ($again.error -ne "overlay hidden") { $failures += "opening over a hidden overlay replied $($again | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "show", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $closed = Invoke-Ctl $state @("session", "overlay", "result", "--target", $id)
    if ($closed.result.exitCode -ne 4) { $failures += "result after close replied $($closed | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "open", "exit /b 7", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).overlay })) { $failures += "an overlay without --wait stayed after its program exited" }
    $exited = Invoke-Ctl $state @("session", "overlay", "result", "--target", $id)
    if ($exited.result.exitCode -ne 7) { $failures += "result after exit replied $($exited | ConvertTo-Json -Compress)" }
    $failures
}

$shellCases["overlay-local-html"] = {
    param($Shell)
    $state = $Shell.State
    $page = Join-Path $overlayFixtures "overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--target", $id)
    if (-not $open.ok) { return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    $node = Wait-Until {
        $n = Get-Node $state $id
        if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n }
    } 45
    if (-not $node) {
        $snap = Get-Node $state $id
        return $failures + @("html overlay never reached loaded: $($snap.htmlOverlays | ConvertTo-Json -Compress)")
    }
    if ([IO.Path]::GetFullPath($node.htmlOverlays[0].file) -ne [IO.Path]::GetFullPath($page)) { $failures += "tree file is '$($node.htmlOverlays[0].file)'" }
    Save-Snapshot $Shell "overlay-html"
    $noRead = Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)
    if ($noRead.error -ne "no overlay to read: the slot holds an html page") { $failures += "overlay text replied $($noRead | ConvertTo-Json -Compress)" }
    # session overlay page reads the document the page shows (upstream #1285, #797)
    $read = Invoke-Ctl $state @("session", "overlay", "page", "--target", $id)
    $document = $read.result.document
    if (-not $read.ok -or $document.html -notmatch "<p>overlay-html-smoke</p>" -or $document.title -ne "agterm overlay smoke" -or $document.text) {
        $failures += "overlay page replied $($read | ConvertTo-Json -Compress -Depth 5)"
    } elseif ($document.page -ne $node.htmlOverlays[0].page) {
        $failures += "overlay page names '$($document.page)', tree '$($node.htmlOverlays[0].page)'"
    }
    $visible = Invoke-Ctl $state @("session", "overlay", "page", "--text", "--target", $id)
    if (-not $visible.ok -or $visible.result.document.text.Trim() -ne "overlay-html-smoke" -or $visible.result.document.html) {
        $failures += "overlay page --text replied $($visible | ConvertTo-Json -Compress -Depth 5)"
    }
    $Shell.Process.Refresh()
    $frame = [AgtermWin32]::VisibleChildren($Shell.Process.MainWindowHandle, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return $failures + @("no visible WebView2 overlay frame") }
    # the strip is drawn, not a child control: Close is its rightmost button, 22x20 px at 96 DPI, 10 px from the edge,
    # centred in the 28 px strip (PageStrip.Layout); a full-size page has no border
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($frame, [ref]$rect) | Out-Null
    $dpi = [AgtermWin32]::GetDpiForWindow($frame)
    $x = $rect.Right - [Math]::Round(21 * $dpi / 96)
    $y = [Math]::Round(14 * $dpi / 96)
    $point = [IntPtr](($y -shl 16) -bor ($x -band 0xFFFF))
    [AgtermWin32]::PostMessageW($frame, 0x0201, [IntPtr]1, $point) | Out-Null   # WM_LBUTTONDOWN
    [AgtermWin32]::PostMessageW($frame, 0x0202, [IntPtr]::Zero, $point) | Out-Null   # WM_LBUTTONUP
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the strip's Close left the HTML overlay in tree" }
    if ([AgtermWin32]::IsWindowVisible($frame)) { $failures += "the strip's Close left the WebView2 frame visible" }
    if (-not (Get-Node $state $id)) { $failures += "the strip's Close closed the session under the overlay" }
    $failures
}

# A page is a selector: open answers its pageID, `overlay submit` answers it and closes it, and `overlay result --page` reads
# that outcome, or dismissed for a page closed unanswered, after the page is gone (#125).
$shellCases["overlay-page-outcome"] = {
    param($Shell)
    $state = $Shell.State
    $page = Join-Path $overlayFixtures "overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $outcome = { param($pageID) (Invoke-Ctl $state @("session", "overlay", "result", "--page", $pageID)).result.pageOutcome }
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--target", $id)
    $pageID = $open.result.pageID
    if (-not $open.ok -or -not $pageID) { return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    if ((& $outcome $pageID).outcome -ne "pending") { $failures += "an open page reads $(& $outcome $pageID | ConvertTo-Json -Compress)" }
    $submitted = Invoke-Ctl $state @("session", "overlay", "submit", "--value", "main", "--target", $id)
    if (-not $submitted.ok) { $failures += "submit replied $($submitted | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "submit left the page open" }
    $answer = & $outcome $pageID
    if ($answer.outcome -ne "submitted" -or $answer.value -ne "main") { $failures += "the submitted page reads $($answer | ConvertTo-Json -Compress)" }

    $second = (Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--target", $id)).result.pageID
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    if ((& $outcome $second).outcome -ne "dismissed") { $failures += "a closed page reads $(& $outcome $second | ConvertTo-Json -Compress)" }
    $failures
}

# A --navigation page answers session.overlay.navigate and .reload through the handlers its strip's buttons use (#316, #125).
$shellCases["overlay-local-html-navigation"] = {
    param($Shell)
    $state = $Shell.State
    $page = Join-Path $overlayFixtures "overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--navigation", "--target", $id)
    if (-not $open.ok) { return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    if (-not (Wait-PageLoaded $state $id)) { return $failures + @("the page never loaded$(Get-PageFault $state $id)") }
    Save-Snapshot $Shell "overlay-html-navigation"
    $back = Invoke-Ctl $state @("session", "overlay", "navigate", "back", "--target", $id)
    if ($back.error -ne "no page to go back to") { $failures += "navigate back on a fresh page replied $($back | ConvertTo-Json -Compress)" }
    foreach ($arguments in @(@(), @("--current"))) {
        $reload = Invoke-Ctl $state (@("session", "overlay", "reload") + $arguments + @("--target", $id))
        if (-not $reload.ok) { $failures += "reload $arguments replied $($reload | ConvertTo-Json -Compress)" }
        if (-not (Wait-PageLoaded $state $id)) { $failures += "the page did not load again after reload $arguments$(Get-PageFault $state $id)" }
    }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# A local page reads only its own file without --cwd and the files inside DIR with --cwd DIR, as on a Mac (#427).
$shellCases["overlay-local-html-grant"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $folder = Join-Path $Shell.Dir "grant page"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $png = [Convert]::FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEklEQVR4nGP4z8CAFWEXHbQSACj/P8Fu7N9hAAAAAElFTkSuQmCC")
    [IO.File]::WriteAllBytes((Join-Path $folder "a.png"), $png)
    $page = Join-Path $folder "index.html"
    Set-Content -Path $page -Encoding utf8 -Value @(
        '<body style="background:#fff"><h1>grant</h1>',
        '<img src="a.png" width="64" height="64" style="border:4px solid red" onload="document.title=''loaded''" onerror="document.title=''broken''">',
        '</body>')
    $failures = @()
    foreach ($run in @(@{ Arguments = @(); Title = "broken"; Shot = "overlay-html-no-cwd" },
                       @{ Arguments = @("--cwd", $folder); Title = "loaded"; Shot = "overlay-html-cwd" })) {
        # the page reports its image through its own onload, a script that runs only with --js (#865)
        $open = Invoke-Ctl $state (@("session", "overlay", "open", "--html", $page, "--js") + $run.Arguments + @("--target", $id))
        if (-not $open.ok) { $failures += "overlay open $($run.Arguments) replied $($open | ConvertTo-Json -Compress)"; continue }
        $shown = Wait-Until { $p = Wait-PageLoaded $state $id 5; if ($p.title -in @("loaded", "broken")) { $p } } 45
        if (-not $shown) {
            $failures += "the page $($run.Arguments) never settled its image: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
        } elseif ($shown.title -ne $run.Title) {
            $failures += "the image beside the page $($run.Arguments) is $($shown.title), expected $($run.Title)"
        }
        Save-Snapshot $Shell $run.Shot
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# a --js page's methods answer agtermctl call, its events reach the event stream, and its own window.stop() leaves it
# loaded (upstream #1483, #1493, f23f18a31)
$shellCases["overlay-page-calls"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $page = Join-Path $Shell.Dir "calls.html"
    Set-Content -Path $page -Encoding utf8 -Value @(
        '<body><h1 id="n">0</h1><script>',
        'let count = 0;',
        'agterm.expose("notes", {',
        '  count: () => ({count}),',
        '  add: ({by}) => { count += by; document.getElementById("n").textContent = count; agterm.emit("notes.changed", {count}); return count; },',
        '  fail: () => { throw new Error("nope"); },',
        '  stop: () => { location.href = "calls.html?next"; window.stop(); return true; },',
        '}).then(() => { document.title = "exposed"; });',
        '</script></body>')
    $failures = @()
    $events = Join-Path $Shell.Dir "page-events.jsonl"
    $env:AGTERM_STATE_DIR = $state
    try {
        $stream = Start-Process -FilePath $ctl -ArgumentList @("events", "--kind", "page", "--json") -NoNewWindow -PassThru `
            -RedirectStandardOutput $events
    } finally { Remove-Item Env:AGTERM_STATE_DIR }
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--js", "--target", $id)
    if (-not $open.ok) { Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue; return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    $shown = Wait-Until { $p = Wait-PageLoaded $state $id 5; if ($p.title -eq "exposed" -and $p.methods) { $p } } 45
    if (-not $shown) { $failures += "the page never listed its methods: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)" }
    elseif ((@($shown.methods) -join ",") -ne "notes.add,notes.count,notes.fail,notes.stop") { $failures += "tree lists methods $(@($shown.methods) -join ',')" }
    $pageID = $shown.id

    Note "a call answers with the handler's value"
    $added = Invoke-Ctl $state @("call", "${pageID}:notes.add", "--args", '{"by":2}')
    if (-not $added.ok -or $added.result.value -ne 2) { $failures += "notes.add replied $($added | ConvertTo-Json -Compress -Depth 6)" }
    $counted = Invoke-Ctl $state @("call", "${pageID}:notes.count")
    if (-not $counted.ok -or $counted.result.value.count -ne 2) { $failures += "notes.count replied $($counted | ConvertTo-Json -Compress -Depth 6)" }

    Note "a failing handler, a missing method and a bad page id answer with their codes"
    $failed = Invoke-Ctl $state @("call", "${pageID}:notes.fail")
    if ($failed.ok -or $failed.code -ne "failed" -or $failed.error -notmatch "nope") { $failures += "notes.fail replied $($failed | ConvertTo-Json -Compress)" }
    $missing = Invoke-Ctl $state @("call", "${pageID}:notes.gone")
    if ($missing.ok -or $missing.code -ne "no_method") { $failures += "notes.gone replied $($missing | ConvertTo-Json -Compress)" }
    $nobody = Invoke-Ctl $state @("call", "$([guid]::NewGuid()):notes.count")
    if ($nobody.ok -or $nobody.code -ne "no_service") { $failures += "an unknown page replied $($nobody | ConvertTo-Json -Compress)" }

    Note "the handler's emit reaches the event stream"
    $event = Wait-Until { if (Test-Path $events) { $text = Get-Content $events -Raw; if ($text -match "notes.changed") { $text } } } 10
    if (-not $event) { $failures += "no page event: '$(if (Test-Path $events) { Get-Content $events -Raw })'" }
    elseif ($event -notmatch [regex]::Escape($pageID)) { $failures += "the page event names another page: $event" }
    Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue
    Save-Snapshot $Shell "overlay-page-calls"

    Note "a navigation the page stops itself leaves it loaded and callable"
    $stopped = Invoke-Ctl $state @("call", "${pageID}:notes.stop")
    if (-not $stopped.ok) { $failures += "notes.stop replied $($stopped | ConvertTo-Json -Compress)" }
    Start-Sleep -Seconds 2
    $after = (Get-Node $state $id).htmlOverlays | Select-Object -First 1
    if ($after.state -ne "loaded") { $failures += "the stopped navigation left the page $($after.state): $($after | ConvertTo-Json -Compress)" }
    $again = Invoke-Ctl $state @("call", "${pageID}:notes.count")
    if (-not $again.ok) { $failures += "after the stop notes.count replied $($again | ConvertTo-Json -Compress)" }

    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# Wait-PageLoaded is the session's first page once its document loaded, or null.
function Wait-PageLoaded($state, [string]$id, [int]$Seconds = 45) {
    Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n.htmlOverlays[0] } } $Seconds
}

# a markdown page renders through the Mac's renderer, with a local picture embedded (#156)
$shellCases["overlay-local-markdown"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $notes = Join-Path $Shell.Dir "notes.md"
    $png = [Convert]::FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEklEQVR4nGP4z8CAFWEXHbQSACj/P8Fu7N9hAAAAAElFTkSuQmCC")
    [IO.File]::WriteAllBytes((Join-Path $Shell.Dir "dot.png"), $png)
    Set-Content -Path $notes -Encoding utf8 -Value @(
        "# Release notes", "", "## Tests", "", "- **tests:** 412 passed", "- ``code`` and a [link](https://agterm.com)", "",
        "### Counts", "",
        "| kind | count |", "| --- | --- |", "| text | 3 |", "", '```swift', 'let answer = 42', '```', "", "![dot](dot.png)")
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $notes, "--target", $id)
    if (-not $open.ok) { return @("markdown open replied $($open | ConvertTo-Json -Compress)") }
    $page = Wait-PageLoaded $state $id
    if (-not $page) { return @("the markdown page never loaded: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)") }
    if (-not $page.markdown) { $failures += "the tree does not name the markdown file: $($page | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 800
    # the page is the markdown file, never the temporary HTML it is rendered into (#730)
    $shown = (Get-Node $state $id).htmlOverlays[0].page
    if ($shown -and -not $shown.EndsWith("notes.md")) { $failures += "the page reads '$shown', not notes.md" }
    Save-Snapshot $Shell "overlay-markdown"
    $missing = Join-Path $Shell.Dir "absent.md"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $absent = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $missing, "--target", $id)
    $failed = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "failed") { $n.htmlOverlays[0] } } 20
    if (-not $failed -or $failed.error -notmatch "unreadable markdown file") {
        $failures += "a missing file did not fail its page: open $($absent | ConvertTo-Json -Compress), page $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
    }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# a markdown page is a text viewer's: the control search and its read-back, a heading jump, Ctrl+F into the page's own
# Find, the heading list on f, and a control close that clears the search (#862)
$shellCases["overlay-markdown-find"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $notes = Join-Path $Shell.Dir "find.md"
    Set-Content -Path $notes -Encoding utf8 -Value @(
        "# Release notes", "", "The fix list below.", "", "## Tests", "", "- 412 passed after the fix", "",
        "## Fixes", "", "- fix one", "- fix two", "", "## Known issues", "", "- none")
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $notes, "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the markdown page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)") }
    $failures = @()
    $view = { (Get-Node $state $id).htmlOverlays[0].markdownView }
    $search = Invoke-Ctl $state @("session", "overlay", "search", "fix", "--target", $id)
    if (-not $search.ok) { $failures += "search replied $($search | ConvertTo-Json -Compress)" }
    $found = Wait-Until { $v = & $view; if ($v.search.matches -gt 0) { $v.search } } 15
    if (-not $found -or $found.matches -ne 5) { $failures += "the search read back $(& $view | ConvertTo-Json -Compress)" }
    $next = Invoke-Ctl $state @("session", "overlay", "search", "--next", "--target", $id)
    if ($next.result.text -ne "2 of 5") { $failures += "search next replied $($next | ConvertTo-Json -Compress)" }
    $go = Invoke-Ctl $state @("session", "overlay", "files", "--go", "3", "--target", $id)
    if ($go.result.text -ne "3 of 4: Fixes") { $failures += "files --go replied $($go | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (& $view).files.current -eq 3 } 10)) { $failures += "the heading read back $(& $view | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "markdown-search"

    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return $failures + @("could not bring the window forward for real input") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return $failures + @("no visible page frame") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    [AgtermInput]::Press(0x46)
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "markdown-headings"
    [AgtermInput]::Press(0x1B)
    Start-Sleep -Milliseconds 300
    if (-not (Get-Node $state $id).htmlOverlays) { return $failures + @("Esc in the heading list closed the page") }

    # Ctrl+F puts the keys in the page's Find, never the terminal's find bar under it
    # typed at once, as a user does: the first letters must not reach the page before its Find has the keys
    [AgtermInput]::Chord([byte]0x46, $false, $false)
    foreach ($key in [byte[]](0x54, 0x45, 0x53, 0x54)) { [AgtermInput]::Press($key) }
    if (-not (Wait-Until { (& $view).search.query -eq "test" } 10)) {
        $failures += "typing after Ctrl+F left the search $(& $view | ConvertTo-Json -Compress) (focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')"
    }
    Save-Snapshot $Shell "markdown-ctrl-f"
    Invoke-Ctl $state @("session", "overlay", "search", "--close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (& $view).search } 10)) { $failures += "search --close left $(& $view | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# a generated page (text, markdown, diff) reports no title, not the name of the file agterm wrote it to (#862)
$shellCases["overlay-generated-title"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $files = @{
        text = @("notes.log", @("one", "two"))
        markdown = @("notes.md", @("# Notes", "", "body"))
        diff = @("notes.patch", @("diff --git a/a.txt b/a.txt", "--- a/a.txt", "+++ b/a.txt", "@@ -1 +1 @@", "-old", "+new"))
    }
    $failures = @()
    foreach ($kind in "text", "markdown", "diff") {
        $path = Join-Path $Shell.Dir $files[$kind][0]
        Set-Content -Path $path -Encoding utf8 -Value $files[$kind][1]
        $flag = if ($kind -eq "markdown") { "--markdown" } else { "--text" }
        $open = Invoke-Ctl $state @("session", "overlay", "open", $flag, $path, "--target", $id)
        $page = if ($open.ok) { Wait-PageLoaded $state $id }
        if (-not $page) { $failures += "the $kind page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)"; continue }
        # the title settles after the load; give a wrong one time to show
        Start-Sleep -Milliseconds 800
        $title = (Get-Node $state $id).htmlOverlays[0].title
        if ($title) { $failures += "the $kind page reports the title '$title'" }
        Save-Snapshot $Shell "generated-title-$kind"
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# Ctrl+F on a diff page puts the keys in the page's Find, and the terminal's find bar under it stays shut (#862)
$shellCases["overlay-diff-ctrl-f"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $patch = Join-Path $Shell.Dir "find.patch"
    Set-Content -Path $patch -Encoding utf8 -Value @(
        "diff --git a/app.swift b/app.swift", "--- a/app.swift", "+++ b/app.swift", "@@ -1,3 +1,3 @@", " let a = 1",
        "-let ready = false", "+let ready = true", " let b = 2")
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $patch, "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the diff page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)") }
    $query = { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.search) { [string]$t.search.query } else { "" } }
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return @("could not bring the window forward for real input") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return @("no visible page frame") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    # typed at once; on a diff a lost E would also have toggled the expanded context
    [AgtermInput]::Chord([byte]0x46, $false, $false)
    foreach ($key in [byte[]](0x52, 0x45, 0x41, 0x44, 0x59)) { [AgtermInput]::Press($key) }
    $failures = @()
    if (-not (Wait-Until { (& $query) -eq "ready" } 10)) {
        $failures += "typing after Ctrl+F left the search '$(& $query)' (focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')"
    }
    Save-Snapshot $Shell "diff-ctrl-f"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# letters typed at once after Ctrl+F land in the page's Find on every text format, page keys (e, f, n, /) included, and a
# second Ctrl+F selects what Find holds; on a page still loading they reach neither the page's keys nor the terminal, and
# a Ctrl+F after the load gives Find the keys; an --html page's Ctrl+F does nothing (#862)
function Send-PageKeys([IntPtr]$Window, [byte[]]$Keys, [switch]$Find) {
    if ($Find) { [AgtermInput]::Chord([byte]0x46, $false, $false) }
    foreach ($key in $Keys) { [AgtermInput]::Press($key) }
}
function Click-Page([IntPtr]$Window) {
    $frame = [AgtermWin32]::VisibleChildren($Window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return $false }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    $true
}
$shellCases["overlay-find-typing"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return @("could not bring the window forward for real input") }
    $terminal = { [string](Invoke-Ctl $state @("session", "text", "--target", $id)).result.text }
    $query = {
        $p = (Get-Node $state $id).htmlOverlays[0]
        $s = if ($p.text) { $p.text.search } elseif ($p.markdownView) { $p.markdownView.search } else { $null }
        if ($s) { [string]$s.query } else { "" }
    }
    $diff = @("diff --git a/app.swift b/app.swift", "--- a/app.swift", "+++ b/app.swift", "@@ -1,3 +1,3 @@", " let a = 1",
              "-let ready = false", "+let ready = true", " let b = 2")
    $pages = [ordered]@{
        text = @("--text", "notes.txt", @("fen one", "two"))
        log = @("--text", "run.log", @("fen one", "two"))
        diff = @("--text", "find.patch", $diff)
        markdown = @("--markdown", "notes.md", @("# Notes", "", "fen one"))
    }
    $failures = @()
    # e f n / : each also a page key when Find does not have the keyboard; the keypad's / is / on every layout
    $letters = [byte[]](0x45, 0x46, 0x4E, 0x6F)
    foreach ($kind in $pages.Keys) {
        $flag, $name, $lines = $pages[$kind]
        $path = Join-Path $Shell.Dir $name
        Set-Content -Path $path -Encoding utf8 -Value $lines
        $open = Invoke-Ctl $state @("session", "overlay", "open", $flag, $path, "--target", $id)
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the $kind page never loaded$(Get-PageFault $state $id)"; continue }
        if (-not (Click-Page $window)) { $failures += "no visible $kind page frame"; continue }
        Send-PageKeys $window $letters -Find
        if (-not (Wait-Until { (& $query) -eq "efn/" } 10)) { $failures += "$kind`: typing after Ctrl+F left the search '$(& $query)'" }
        $page = (Get-Node $state $id).htmlOverlays[0]
        if ($page.text.expand) { $failures += "$kind`: a typed e reached the page and expanded the context" }
        Send-PageKeys $window ([byte[]](0x58)) -Find
        if (-not (Wait-Until { (& $query) -eq "x" } 10)) { $failures += "$kind`: a second Ctrl+F did not select the search, it reads '$(& $query)'" }
        Save-Snapshot $Shell "find-typing-$kind"
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    if ((& $terminal) -match "efn|EFN") { $failures += "the letters reached the terminal: $(& $terminal)" }

    # a page still loading: a large diff, keys sent as soon as its frame shows
    $big = Join-Path $Shell.Dir "big.patch"
    $body = New-Object System.Text.StringBuilder
    [void]$body.AppendLine("diff --git a/big.txt b/big.txt"); [void]$body.AppendLine("--- a/big.txt"); [void]$body.AppendLine("+++ b/big.txt")
    for ($h = 0; $h -lt 4000; $h++) {
        [void]$body.AppendLine("@@ -$($h * 10 + 1),3 +$($h * 10 + 1),3 @@"); [void]$body.AppendLine(" context line $h")
        [void]$body.AppendLine("-old value $h ready"); [void]$body.AppendLine("+new value $h ready"); [void]$body.AppendLine(" context after $h")
    }
    [IO.File]::WriteAllText($big, $body.ToString())
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $big, "--target", $id)
    if (-not $open.ok) { return $failures + @("the big diff did not open: $($open | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1 } 20)) { return $failures + @("the big diff showed no frame") }
    $loadedBefore = (Get-Node $state $id).htmlOverlays[0].state -eq "loaded"
    Click-Page $window | Out-Null
    Send-PageKeys $window $letters -Find
    if (-not (Wait-PageLoaded $state $id)) { return $failures + @("the big diff never loaded$(Get-PageFault $state $id)") }
    Start-Sleep -Milliseconds 500
    $page = (Get-Node $state $id).htmlOverlays[0]
    if ($page.text.expand) { $failures += "loading: a typed e reached the page and expanded the context" }
    if ((& $terminal) -match "efn|EFN") { $failures += "loading: the letters reached the terminal" }
    # under a full CPU load Find can miss the keys of a Ctrl+F made before the page loaded; the next one gives them (#862)
    Send-PageKeys $window ([byte[]](0x51)) -Find
    if (-not (Wait-Until { (& $query) -match "q$" } 10)) { $failures += "loading: a Ctrl+F after the load did not give Find the keys, the search reads '$(& $query)' (loaded before the keys: $loadedBefore, focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')" }
    Save-Snapshot $Shell "find-typing-loading"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null

    # an --html page: Ctrl+F does nothing; its own field keeps what is typed
    $html = Join-Path $Shell.Dir "form.html"
    Set-Content -Path $html -Encoding utf8 -Value '<!doctype html><title>form</title><input id="f" autofocus><script>document.getElementById("f").focus()</script>'
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $html, "--js", "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return $failures + @("the html page never loaded$(Get-PageFault $state $id)") }
    Click-Page $window | Out-Null
    Send-PageKeys $window ([byte[]](0x41, 0x42)) -Find
    Start-Sleep -Milliseconds 800
    $after = (Get-Node $state $id).htmlOverlays[0]
    if (-not $after) { $failures += "Ctrl+F on an --html page closed it" }
    elseif ($after.text -or $after.markdownView) { $failures += "Ctrl+F on an --html page opened a search: $($after | ConvertTo-Json -Compress)" }
    if ((& $terminal) -match "\bab\b|AB") { $failures += "html: the letters reached the terminal" }
    Save-Snapshot $Shell "find-typing-html"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# Ctrl+plus in a page zooms every page, as on a Mac: the tree reads the zoom, a page opened later shows it, Ctrl+0
# goes back to actual size (#862)
$shellCases["overlay-page-zoom"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $text = Join-Path $Shell.Dir "zoom.log"
    Set-Content -Path $text -Encoding utf8 -Value @("one", "two", "three")
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $text, "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the text page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)") }
    $zoom = { [double](Get-Node $state $id).htmlOverlays[0].zoom }
    $failures = @()
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return @("could not bring the window forward for real input") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return @("no visible page frame") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    # WebView2's steps from actual size are 110%, 125%, 150%
    # each press waits for its step to read back, so a slow app is not pressed past it
    foreach ($step in 1.1, 1.25, 1.5) {
        [AgtermInput]::Chord([byte]0xBB, $false, $false)
        if (-not (Wait-Until { (& $zoom) -eq $step } 10)) { $failures += "Ctrl+plus toward $step left the zoom at $(& $zoom)"; break }
    }
    $zoomed = & $zoom
    Save-Snapshot $Shell "page-zoom-150"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $text, "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return $failures + @("the second page never loaded$(Get-PageFault $state $id)") }
    if ((& $zoom) -ne $zoomed) { $failures += "a page opened later reads zoom $(& $zoom), not $zoomed" }
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    [AgtermInput]::Chord([byte]0x30, $false, $false)
    if (-not (Wait-Until { (& $zoom) -eq 1 } 10)) { $failures += "Ctrl+0 left the zoom at $(& $zoom)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    # a web page takes the same keys: its scripts run, so the shim's handler must still own Ctrl+0
    $html = Join-Path $Shell.Dir "zoom.html"
    Set-Content -Path $html -Encoding utf8 -Value "<!doctype html><title>zoom</title><p>zoom</p>"
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $html, "--js", "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return $failures + @("the web page never loaded$(Get-PageFault $state $id)") }
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    [AgtermInput]::Chord([byte]0xBB, $false, $false)
    if (-not (Wait-Until { (& $zoom) -eq 1.1 } 10)) { $failures += "Ctrl+plus on a web page left the zoom at $(& $zoom)" }
    [AgtermInput]::Chord([byte]0x30, $false, $false)
    if (-not (Wait-Until { (& $zoom) -eq 1 } 10)) { $failures += "Ctrl+0 on a web page left the zoom at $(& $zoom)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# a pdf page (#405): `--pdf` shows a checked file with page scripts off, since WebView2's PDF viewer otherwise runs the
# file's JavaScript; this one's open action would raise an alert and fill its field with "JS RAN". Esc closes it as a
# viewer, Open in Browser is refused, and a file that is not a PDF is refused before anything opens.
$pdfWithScript = "JVBERi0xLjcKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgL09wZW5BY3Rpb24gNSAwIFIgL0Fjcm9Gb3JtIDw8IC9GaWVsZHMgWzYgMCBSXSAvTmVlZEFwcGVhcmFuY2VzIHRydWUgPj4gPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUgL1BhZ2VzIC9LaWRzIFszIDAgUl0gL0NvdW50IDEgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCA2MTIgNzkyXSAvQ29udGVudHMgNCAwIFIgL1Jlc291cmNlcyA8PCAvRm9udCA8PCAvRjEgNyAwIFIgPj4gPj4gL0Fubm90cyBbNiAwIFJdIC9BQSA8PCAvTyA1IDAgUiA+PiA+PgplbmRvYmoKNCAwIG9iago8PCAvTGVuZ3RoIDUzID4+CnN0cmVhbQpCVCAvRjEgMjQgVGYgNzIgNzAwIFRkIChhZ3Rlcm0gUERGIHNjcmlwdCB0ZXN0KSBUaiBFVAplbmRzdHJlYW0KZW5kb2JqCjUgMCBvYmoKPDwgL1MgL0phdmFTY3JpcHQgL0pTIChhcHAuYWxlcnRcKCdhZ3Rlcm0tcGRmLWpzLWFsZXJ0J1wpOyB0cnkgeyB0aGlzLmdldEZpZWxkXCgnZidcKS52YWx1ZSA9ICdKUyBSQU4nOyB9IGNhdGNoIFwoZVwpIHt9IHRyeSB7IGFwcC5sYXVuY2hVUkxcKCdodHRwOi8vMTI3LjAuMC4xOjg3NjUvbGF1bmNoJywgdHJ1ZVwpOyB9IGNhdGNoIFwoZVwpIHt9IHRyeSB7IHRoaXMuc3VibWl0Rm9ybVwoe2NVUkw6ICdodHRwOi8vMTI3LjAuMC4xOjg3NjUvc3VibWl0JywgY1N1Ym1pdEFzOiAnSFRNTCd9XCk7IH0gY2F0Y2ggXChlXCkge30pID4+CmVuZG9iago2IDAgb2JqCjw8IC9UeXBlIC9Bbm5vdCAvU3VidHlwZSAvV2lkZ2V0IC9GVCAvVHggL1QgKGYpIC9WIChubyBzY3JpcHQgcmFuKSAvUmVjdCBbNzIgNjAwIDQwMCA2NDBdIC9QIDMgMCBSIC9EQSAoL0YxIDE4IFRmIDAgZykgL0YgNCA+PgplbmRvYmoKNyAwIG9iago8PCAvVHlwZSAvRm9udCAvU3VidHlwZSAvVHlwZTEgL0Jhc2VGb250IC9IZWx2ZXRpY2EgPj4KZW5kb2JqCnhyZWYKMCA4CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAwOSAwMDAwMCBuIAowMDAwMDAwMTMwIDAwMDAwIG4gCjAwMDAwMDAxODcgMDAwMDAgbiAKMDAwMDAwMDM0OCAwMDAwMCBuIAowMDAwMDAwNDUxIDAwMDAwIG4gCjAwMDAwMDA3NzAgMDAwMDAgbiAKMDAwMDAwMDkxMiAwMDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDggL1Jvb3QgMSAwIFIgPj4Kc3RhcnR4cmVmCjk4MgolJUVPRgo="
$shellCases["overlay-local-pdf"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $pdf = Join-Path $Shell.Dir "script.pdf"
    [IO.File]::WriteAllBytes($pdf, [Convert]::FromBase64String($pdfWithScript))
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--pdf", $pdf, "--target", $id)
    if (-not $open.ok) { return @("pdf open replied $($open | ConvertTo-Json -Compress)") }
    $page = Wait-PageLoaded $state $id
    if (-not $page) { return @("the pdf page never loaded: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)") }
    if ($page.pdf -notlike "*script.pdf") { $failures += "the tree names pdf '$($page.pdf)', not $pdf" }
    Start-Sleep 3
    # the screenshot shows the field still reading "no script ran" and no alert
    Save-Snapshot $Shell "overlay-pdf"
    $browser = Invoke-Ctl $state @("session", "overlay", "navigate", "browser", "--target", $id)
    if ($browser.ok -or $browser.error -notmatch "a pdf page opens only in its overlay") { $failures += "Open in Browser replied $($browser | ConvertTo-Json -Compress)" }
    if (-not (Bring-Front $window)) { return $failures + @("could not bring the window forward for real key input") }
    Start-Sleep -Milliseconds 500
    [AgtermInput]::Stroke(0x1B, $false)
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) {
        $failures += "Esc left the pdf page open (focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')"
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    }
    $fake = Join-Path $Shell.Dir "fake.pdf"
    Set-Content -Path $fake -Value "not a pdf"
    $refused = Invoke-Ctl $state @("session", "overlay", "open", "--pdf", $fake, "--target", $id)
    if ($refused.ok -or $refused.error -notmatch "not a pdf file") { $failures += "a file that is not a pdf replied $($refused | ConvertTo-Json -Compress)" }
    if ((Get-Node $state $id).htmlOverlays) { $failures += "the refused file still opened a page" }
    $failures
}

# pages wear the terminal theme (HtmlOverlayTheme): an HTML file page reads the scheme and variables at zero specificity, a
# markdown page shows the theme background where it paints nothing, and a theme change re-themes the open page (#244)
$shellCases["overlay-page-theme"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $probe = Join-Path $Shell.Dir "theme.html"
    Set-Content -Path $probe -Encoding utf8 -Value ('<!doctype html><title>theme</title><script>const s = getComputedStyle(document.documentElement);' +
        'agterm.request("session.overlay.submit", {args: {value: s.colorScheme + " " + s.getPropertyValue("--agterm-background").trim()}})</script>')
    $notes = Join-Path $Shell.Dir "theme.md"
    Set-Content -Path $notes -Encoding utf8 -Value @("# Theme", "", "a short page")
    $failures = @()
    foreach ($theme in @(@{ Name = "Dracula"; Scheme = "dark" }, @{ Name = "Atom One Light"; Scheme = "light" })) {
        $set = Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off")
        if (-not $set.ok) { $failures += "theme set $($theme.Name) replied $($set | ConvertTo-Json -Compress)"; continue }
        $pageID = (Invoke-Ctl $state @("session", "overlay", "open", "--html", $probe, "--js", "--target", $id)).result.pageID
        $answer = Wait-Until { $o = (Invoke-Ctl $state @("session", "overlay", "result", "--page", $pageID)).result.pageOutcome; if ($o.outcome -eq "submitted") { $o } } 30
        $scheme, $background = "$($answer.value)".Split(" ")
        if ($scheme -ne $theme.Scheme -or $background -notmatch "^#[0-9a-f]{6}$") {
            $failures += "under $($theme.Name) the HTML page read '$($answer.value)', not $($theme.Scheme) and a theme background"
            continue
        }
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        $open = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $notes, "--target", $id)
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the markdown page never loaded under $($theme.Name)$(Get-PageFault $state $id)"; continue }
        Start-Sleep -Milliseconds 800
        $window = $Shell.Process.MainWindowHandle
        $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
        if (-not $frame) { $failures += "no visible page frame under $($theme.Name)"; continue }
        $rect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetClientRect($frame, [ref]$rect) | Out-Null
        $canvas = Get-ControlColour $window $frame ($rect.Right - 12) ($rect.Bottom - 12)
        if (-not (Test-Colour $canvas $background.Substring(1))) { $failures += "under $($theme.Name) the markdown page shows $canvas, not $background" }
        Save-Snapshot $Shell "page-theme-$($theme.Scheme)"
        if ($theme.Scheme -eq "dark") {
            # the open page takes the next theme without a reopen
            Invoke-Ctl $state @("theme", "set", "Atom One Light", "--always-dark", "off") | Out-Null
            $light = Wait-Until { $c = Get-ControlColour $window $frame ($rect.Right - 12) ($rect.Bottom - 12); if ($c -ne $canvas) { $c } } 15
            if (-not $light) { $failures += "the open markdown page kept $canvas after the theme went light" }
            # the re-themed page still names its markdown file, not the temporary HTML of either render (#730)
            Start-Sleep -Milliseconds 800
            $shown = (Get-Node $state $id).htmlOverlays[0].page
            if ($shown -and -not $shown.EndsWith("theme.md")) { $failures += "after the theme change the page reads '$shown', not theme.md" }
        }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# a text page searches, steps a diff's changes and wraps through its own script; a log page follows an append (#156)
$shellCases["overlay-local-text"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $patch = Join-Path $Shell.Dir "fix.patch"
    Set-Content -Path $patch -Encoding utf8 -Value @(
        "diff --git a/app.swift b/app.swift", "--- a/app.swift", "+++ b/app.swift", "@@ -1,3 +1,3 @@", " let a = 1",
        "-let fix = false", "+let fix = true", " let b = 2", "@@ -10,2 +10,2 @@", " // tail", "-print(fix)", "+print(fix, a)")
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $patch, "--target", $id)
    if (-not $open.ok) { return @("text open replied $($open | ConvertTo-Json -Compress)") }
    if (-not (Wait-PageLoaded $state $id)) { return @("the text page never loaded: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)") }
    $changes = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.changes) { $t.changes } } 20
    if ($changes.count -ne 2) { $failures += "the diff page reported $($changes | ConvertTo-Json -Compress) changes, not 2" }
    $search = Invoke-Ctl $state @("session", "overlay", "search", "fix", "--target", $id)
    if (-not $search.ok) { $failures += "search replied $($search | ConvertTo-Json -Compress)" }
    $found = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.search.matches -gt 0) { $t.search } } 15
    if (-not $found -or $found.query -ne "fix") { $failures += "the page never reported matches for fix: $($found | ConvertTo-Json -Compress)" }
    $next = Invoke-Ctl $state @("session", "overlay", "search", "--next", "--target", $id)
    if ($next.result.text -notmatch "^\d+ of \d+$") { $failures += "search next replied $($next | ConvertTo-Json -Compress)" }
    $step = Invoke-Ctl $state @("session", "overlay", "changes", "--next", "--target", $id)
    if ($step.result.text -notmatch "^\d of 2$") { $failures += "changes next replied $($step | ConvertTo-Json -Compress)" }
    $wrap = Invoke-Ctl $state @("session", "overlay", "wrap", "on", "--target", $id)
    if ($wrap.result.text -ne "wrapped" -or -not (Get-Node $state $id).htmlOverlays[0].text.wrap) { $failures += "wrap replied $($wrap | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "overlay-text"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null

    $log = Join-Path $Shell.Dir "app.log"
    Set-Content -Path $log -Encoding utf8 -Value @("boot", "ready")
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $log, "--tail", "20", "--follow-file", "--target", $id)
    if (-not $open.ok) { return $failures + @("log open replied $($open | ConvertTo-Json -Compress)") }
    $first = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.lines -eq 2) { $t } } 30
    if (-not $first -or -not $first.following) { $failures += "the log page did not show 2 lines and follow: $($first | ConvertTo-Json -Compress)" }
    Add-Content -Path $log -Encoding utf8 -Value "request served"
    $grown = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.lines -eq 3) { $t } } 15
    if (-not $grown) { $failures += "the log page did not follow an append: $((Get-Node $state $id).htmlOverlays[0].text | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "overlay-log"
    $pause = Invoke-Ctl $state @("session", "overlay", "follow", "off", "--target", $id)
    if ($pause.result.text -ne "paused") { $failures += "follow off replied $($pause | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# A CSV file's columns line up on an expanded text page (upstream #1339), and go back to the file's own text.
$shellCases["overlay-local-table"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    $csv = Join-Path (Split-Path $state) "agents.csv"
    Set-Content $csv "agent,version,status`nClaude Code,2.1.354,completed`nCodex,0.179.0,active`nagy,1.6.1,`"blocked, waits`"" -Encoding utf8
    $made = Invoke-Ctl $state @("session", "new", "--command", "cmd.exe /d /k")
    $id = $made.result.id
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $csv, "--target", $id)
    if (-not $open.ok) { return @("overlay open --text of a .csv replied $($open | ConvertTo-Json -Compress)") }
    $failures = @()
    $on = Wait-Until { $r = Invoke-Ctl $state @("session", "overlay", "expand", "on", "--target", $id); if ($r.ok) { $r } } 20
    if (-not $on -or $on.result.text -ne "expanded") { $failures += "overlay expand on replied $($on | ConvertTo-Json -Compress)" }
    Start-Sleep 1
    Save-Snapshot $Shell "table-columns" $window
    $off = Invoke-Ctl $state @("session", "overlay", "expand", "off", "--target", $id)
    if (-not $off.ok -or $off.result.text -ne "collapsed") { $failures += "overlay expand off replied $($off | ConvertTo-Json -Compress)" }
    Start-Sleep 1
    Save-Snapshot $Shell "table-raw" $window
    $refused = Invoke-Ctl $state @("session", "overlay", "open", "--html", $csv, "--file-drops", "--target", $id)
    if ($refused.ok) { $failures += "--file-drops without --url, --js and --chromeless was taken" }
    $failures
}

# a real key reaches a viewer page's own script: Esc clears a text page's search and leaves the page (#223)
$shellCases["overlay-page-keys"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $text = Join-Path $Shell.Dir "keys.log"
    Set-Content -Path $text -Encoding utf8 -Value @("boot", "fix applied", "ready")
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $text, "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the text page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)") }
    $query = { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.search) { [string]$t.search.query } else { "" } }
    Invoke-Ctl $state @("session", "overlay", "search", "fix", "--target", $id) | Out-Null
    if (-not (Wait-Until { (& $query) -eq "fix" } 15)) { return @("the page never showed the search for fix") }
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return @("could not bring the window forward for real input") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return @("no visible page frame") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    [AgtermInput]::Press(0x1B)
    if (-not (Wait-Until { (& $query) -eq "" } 10)) {
        return @("Esc left the search '$(& $query)' (focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')")
    }
    Save-Snapshot $Shell "page-keys"
    $failures = @()
    if (-not (Get-Node $state $id).htmlOverlays) { $failures += "Esc with a search closed the page" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# Esc and Ctrl+. on a viewer page with no click first: the page covering the session takes the keyboard, the first Esc
# clears its search, the second closes the page and leaves its session, and Ctrl+. closes a page with no search (#223)
$shellCases["overlay-escape"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $text = Join-Path $Shell.Dir "escape.log"
    Set-Content -Path $text -Encoding utf8 -Value @("boot", "fix applied", "ready")
    $failures = @()
    $openPage = {
        $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $text, "--target", $id)
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return "the text page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)" }
        if (-not (Bring-Front $window)) { return "could not bring the window forward for real key input" }
        if (-not ([AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1)) { return "no visible page frame" }
        Start-Sleep -Milliseconds 500
    }
    $focus = { "(focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')" }
    $searchQuery = { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.search) { [string]$t.search.query } else { "" } }

    $problem = & $openPage
    if ($problem) { return @($problem) }
    Invoke-Ctl $state @("session", "overlay", "search", "fix", "--target", $id) | Out-Null
    if (-not (Wait-Until { (& $searchQuery) -eq "fix" } 15)) { return @("the page never showed the search for fix") }
    [AgtermInput]::Stroke(0x1B, $false)
    if (-not (Wait-Until { (& $searchQuery) -eq "" } 10)) { return @("the first Esc left the search 'fix' $(& $focus)") }
    if (-not (Get-Node $state $id).htmlOverlays) { return @("the first Esc closed the page past its search") }
    Save-Snapshot $Shell "escape-cleared"
    [AgtermInput]::Stroke(0x1B, $false)
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the second Esc left the page open $(& $focus)" }
    if (-not (Get-Node $state $id)) { return $failures + @("Esc closed the session under the page") }

    $problem = & $openPage
    if ($problem) { return $failures + @($problem) }
    [AgtermInput]::Stroke(0xBE, $true)
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "Ctrl+. left a page without a search open $(& $focus)" }
    $failures
}

# a page that failed to load (upstream #1176) shows the failure card, whichever renderer draws the page: the card holds
# the keyboard, so Ctrl+P still opens the palette over it, Tab and Enter press its Reload, which shows the file once it is
# there, and a bare Esc closes the page; a log waits for its file instead of failing
# Get-FailureCard is the failure card the page in `window` shows to UI Automation, with its Reload, or null
function Get-FailureCard([IntPtr]$Window) {
    $frame = [AgtermWin32]::VisibleChildren($Window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return $null }
    foreach ($class in "agterm-page-card", "agterm-page") {
        foreach ($handle in @([AgtermWin32]::VisibleChildren($frame, $class))) {
            $root = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
            if ($root.Current.Name -ne "The page could not be loaded") { continue }
            $condition = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty, "Reload")
            return [pscustomobject]@{ Root = $root; Class = $class; Reload = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
                Texts = @($root.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition) | % { $_.Current.Name }) }
        }
    }
    $null
}

$shellCaseLimits["overlay-failed-page-keys"] = 240
$shellCases["overlay-failed-page-keys"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $focus = { "(focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))')" }
    $page = { @((Get-Node $state $id).htmlOverlays)[0] }
    $failures = @()
    foreach ($kind in "markdown", "text") {
        $file = Join-Path $Shell.Dir "absent-$kind.$(if ($kind -eq 'markdown') { 'md' } else { 'txt' })"
        Remove-Item $file -ErrorAction SilentlyContinue
        $open = Invoke-Ctl $state @("session", "overlay", "open", "--$kind", $file, "--target", $id)
        $failed = Wait-Until { $p = & $page; if ($p.state -eq "failed") { $p } } 20
        if (-not $failed) { $failures += "${kind}: the missing file did not fail its page: open $($open | ConvertTo-Json -Compress)"; continue }
        $card = Wait-Until { Get-FailureCard $window } 5
        if (-not $card) { $failures += "${kind}: the failed page shows no failure card to UI Automation $(& $focus)" }
        elseif (-not $card.Reload) { $failures += "${kind}: the failure card has no Reload: $($card.Texts -join ' | ')" }
        elseif (-not ($card.Texts -match [regex]::Escape((Split-Path $file -Leaf)))) { $failures += "${kind}: the card does not name the file: $($card.Texts -join ' | ')" }
        Write-Host "overlay-failed-page-keys: $kind card on '$($card.Class)': $($card.Texts -join ' | ')"
        if (-not (Bring-Front $window)) { return $failures + @("could not bring the window forward for real key input") }
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "failed-$kind-card"
        [AgtermInput]::Chord([byte]0x50, $false, $false)
        $palette = Wait-Until { Get-Palette $window } 5
        if (-not $palette) { $failures += "${kind}: Ctrl+P over the failed page opened no palette $(& $focus)" }
        else {
            Save-Snapshot $Shell "failed-$kind-palette"
            [AgtermInput]::Stroke(0x1B, $false)
            if (-not (Wait-Until { -not (Get-Palette $window) } 5)) { return $failures + @("${kind}: Esc left the palette open") }
            Start-Sleep -Milliseconds 300
            if (-not (& $page)) { return $failures + @("${kind}: the palette's Esc also closed the failed page") }
        }
        # the file arrives: Tab puts the keys on Reload and Enter shows it
        Set-Content -Path $file -Value "# Here now`n`nthe file came back" -Encoding utf8
        [AgtermInput]::Stroke(0x09, $false)
        Start-Sleep -Milliseconds 200
        [AgtermInput]::Stroke(0x0D, $false)
        if (-not (Wait-Until { (& $page).state -eq "loaded" -and -not (Get-FailureCard $window) } 15)) {
            $failures += "${kind}: Tab and Enter on Reload did not show the file that came: $(& $page | ConvertTo-Json -Compress) $(& $focus)"
        } else { Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "failed-$kind-reloaded" }
        # the file goes: a Reload fails the page again, with the card
        Remove-Item $file -ErrorAction SilentlyContinue
        Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id) | Out-Null
        if (-not (Wait-Until { (& $page).state -eq "failed" -and (Get-FailureCard $window) } 15)) {
            $failures += "${kind}: a Reload after the file went did not fail the page with the card: $(& $page | ConvertTo-Json -Compress)"
        }
        if ($kind -eq "text") {
            # a file this user may not read fails the page the same way
            Set-Content -Path $file -Value "secret" -Encoding utf8
            & icacls $file /deny "$($env:USERNAME):(R)" | Out-Null
            Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id) | Out-Null
            $denied = Wait-Until { $p = & $page; if ($p.state -eq "failed" -and (Get-FailureCard $window)) { $p } } 15
            if (-not $denied) { $failures += "text: a file this user may not read did not fail the page with the card: $(& $page | ConvertTo-Json -Compress)" }
            else { Write-Host "overlay-failed-page-keys: unreadable file gives '$($denied.error)'"; Save-Snapshot $Shell "failed-text-unreadable" }
            & icacls $file /remove:d "$($env:USERNAME)" | Out-Null
            Remove-Item $file -ErrorAction SilentlyContinue
        }
        if (-not (Bring-Front $window)) { return $failures + @("could not bring the window forward for real key input") }
        [AgtermInput]::Stroke(0x1B, $false)
        if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) {
            $failures += "${kind}: Esc left the failed page open $(& $focus)"
            Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
            Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        }
    }
    # a log page waits for its file rather than failing
    $log = Join-Path $Shell.Dir "absent.log"
    Remove-Item $log -ErrorAction SilentlyContinue
    Invoke-Ctl $state @("session", "overlay", "open", "--text", $log, "--tail", "50", "--follow-file", "--target", $id) | Out-Null
    $waiting = Wait-Until { $p = & $page; if ($p -and ($p | ConvertTo-Json -Compress -Depth 6) -match '"waiting":true') { $p } } 15
    if (-not $waiting) { $failures += "a log page with no file did not wait for it: $(& $page | ConvertTo-Json -Compress -Depth 6)" }
    elseif ($waiting.state -eq "failed" -or (Get-FailureCard $window)) { $failures += "a log page waiting for its file reads failed" }
    else { Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "absent-log-waiting" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    $failures
}

# A page whose browser does not answer fails at the start limit and shows the failure card with its reason, comes up when
# the browser answers after all, and the card's Reload (UI Automation's Invoke, or Tab and Enter) starts a browser at once.
# page-browser-late holds each page's first start back until the case writes the release file, so which start brought a
# page up is the case's choice, never a race.
# the first browser of a fresh stage can take over a minute to start on a loaded VM (77 s seen on win11), and the late
# answer waits for it
$shellCaseLimits["overlay-browser-late"] = 300
$shellLaunches["overlay-browser-late"] = @{ Environment = { param($state)
    @{ AGTERM_TEST_HOOKS = "page-browser-late,short-deadlines"; AGTERM_WIN_TEST_BROWSER_RELEASE = (Join-Path $state "browser-release") } } }
$shellCases["overlay-browser-late"] = {
    param($Shell)
    $state = $Shell.State
    $release = Join-Path $state "browser-release"
    Remove-Item $release -ErrorAction SilentlyContinue
    $page = Join-Path $overlayFixtures "overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $failures = @()
    $open = { Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--target", $id) }
    $failedPage = { Wait-Until { $p = @((Get-Node $state $id).htmlOverlays)[0]; if ($p.state -eq "failed") { $p } } 20 }
    $card = {
        $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
        $host_ = if ($frame) { [AgtermWin32]::VisibleChildren($frame, "agterm-page") | Select-Object -First 1 }
        if (-not $host_) { return $null }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($host_)
        if ($root.Current.Name -ne "The page could not be loaded") { return $null }
        $condition = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty, "Reload")
        [pscustomobject]@{ Root = $root; Reload = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
            Texts = @($root.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition) | % { $_.Current.Name }) }
    }

    $opened = & $open
    if (-not $opened.ok) { return @("overlay open replied $($opened | ConvertTo-Json -Compress)") }
    $failed = & $failedPage
    if (-not $failed) { return @("the page never failed at the start limit$(Get-PageFault $state $id)") }
    if ($failed.error -ne "the browser did not start (0x800705B4)") { $failures += "the failed page gives '$($failed.error)'" }
    $shown = Wait-Until { & $card } 5
    if (-not $shown) { $failures += "the failed page shows no failure card to UI Automation" }
    else {
        if ($shown.Texts -notcontains "The browser did not start (0x800705B4)") { $failures += "the card reads $($shown.Texts -join ' | ')" }
        $invoke = $null
        if (-not $shown.Reload -or -not $shown.Reload.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) {
            $failures += "the card's Reload is no button UI Automation can press"
        }
    }
    Save-Snapshot $Shell "page-browser-late-card"
    Set-Content $release ""
    $up = Wait-PageLoaded $state $id 120
    if (-not $up) { $failures += "the browser's late answer did not bring the page up$(Get-PageFault $state $id)" }
    else {
        if ($up.error) { $failures += "the page that came up still reports '$($up.error)'" }
        if (& $card) { $failures += "the card stayed over the page that came up" }
    }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null

    foreach ($press in @("invoke", "keys")) {
        Remove-Item $release -ErrorAction SilentlyContinue
        $opened = & $open
        if (-not $opened.ok) { $failures += "the open for $press replied $($opened | ConvertTo-Json -Compress)"; continue }
        if (-not (& $failedPage)) { $failures += "the page for $press never failed at the start limit$(Get-PageFault $state $id)"; continue }
        $shown = Wait-Until { & $card } 5
        if (-not $shown) { $failures += "no card to press with $press"; continue }
        $log = Join-Path $state "agterm-win.log"
        $reloads = { @(Get-Content $log -ErrorAction SilentlyContinue | Select-String "native shell: page reload").Count }
        $before = & $reloads
        if ($press -eq "invoke") {
            $invoke = $null
            if ($shown.Reload -and $shown.Reload.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) { $invoke.Invoke() }
        } else {
            if (-not (Bring-Front $window)) { $failures += "could not bring the window forward for Tab and Enter"; continue }
            Start-Sleep -Milliseconds 300
            [AgtermInput]::Stroke(0x09, $false)
            Start-Sleep -Milliseconds 200
            Save-Snapshot $Shell "page-browser-late-card-focus"
            [AgtermInput]::Stroke(0x0D, $false)
        }
        # the held-back start waits for the release file, so only the card's Reload can bring the page up here; its log line
        # tells that apart from a stray start
        $loaded = Wait-PageLoaded $state $id 30
        if (-not $loaded) { $failures += "the card's Reload ($press) did not start the browser again$(Get-PageFault $state $id)" }
        elseif ($loaded.error) { $failures += "with $press the page that came up still reports '$($loaded.error)'" }
        elseif ((& $reloads) -le $before) { $failures += "with $press the page came up with the held-back start, not the card's Reload" }
        Set-Content $release ""
        Start-Sleep -Milliseconds 1000
        $after = @((Get-Node $state $id).htmlOverlays)[0]
        if ($loaded -and $after.state -ne "loaded") { $failures += "the held-back start answering after Reload left the page $($after.state)$(Get-PageFault $state $id)" }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    }

    $log = Get-Content (Join-Path $state "agterm-win.log") -Raw
    if ($log -notmatch "native page \d+: failed: the browser did not start \(0x800705B4\)") { $failures += "the log has no line for the failed start" }
    if ($log -notmatch "native page \d+: loaded, browser started in \d+ ms") { $failures += "the log has no line for the page coming up" }
    if ($log -split "`n" | ? { $_ -match "native page" -and $_ -match "overlay-page" }) { $failures += "a page state line carries the page's address" }
    $failures
}

# Stage B smoke: synthetic WSL, overlay ctl on unknown catalog id, tree stays up.
$shellCases["overlay-server-disconnected"] = {
    param($Shell)
    $state = $Shell.State
    $dist = if ($env:AGTERM_WIN_GATE_WSL) { $env:AGTERM_WIN_GATE_WSL } else { $absent }
    $failures = @()
    $server = Wait-Until { $s = Get-WSLServer $state $dist; if ($s.started) { $s } } 20
    if (-not $server) { return @("$dist did not start: $((Get-WSLServer $state $dist) | ConvertTo-Json -Compress)") }
    $refusal = Invoke-Ctl $state @("session", "overlay", "open", "echo smoke", "--target", $overlayBogusSession)
    if ($refusal.error -ne "no such session: $overlayBogusSession") { $failures += "missing session replied $($refusal | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 5)) { $failures += "tree stopped answering after overlay refusal" }
    if (-not $env:AGTERM_WIN_GATE_WSL) {
        if ($server.connected) { $failures += "$absent reads connected on the smoke path" }
    }
    $failures
}

# Stage B full gate: program overlay on a connected catalog session (needs AGTERM_WIN_GATE_WSL).
$shellCases["overlay-server-program"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @(& $shellCases["overlay-server-disconnected"] $Shell)
    if ($failures) { return $failures }
    if (-not $env:AGTERM_WIN_GATE_WSL) { return @() }

    $session = Connect-OverlayServerCatalogSession $Shell
    if ($session -is [System.Array]) { return @($session) }
    Test-ServerOverlayProgram $Shell $session
}

# Test-ServerOverlayProgram runs a program overlay on server session `$id`; local-server-overlay-program shares it (#428).
function Test-ServerOverlayProgram($Shell, [string]$id) {
    $state = $Shell.State
    $failures = @()
    $mark = "overlay-server-gate"
    # --wait keeps the overlay after echo exits, or it closes before tree is read
    Invoke-Ctl $state @("session", "overlay", "open", "echo $mark", "--wait", "--target", $id) | Out-Null
    $node = Wait-Until { $n = Get-Node $state $id; if ($n.overlay) { $n } } 30
    if (-not $node) { return $failures + @("tree never reported overlay on $id") }
    if (-not (Wait-Until { (Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text -match $mark } 30)) {
        $failures += "overlay text is '$((Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text)'"
    }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).overlay } 15)) { $failures += "overlay stayed on tree after close" }
    $failures
}

# A page opened from Windows on a catalog session, from Windows' files (#228; needs AGTERM_WIN_GATE_WSL).
$shellCases["overlay-server-html"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @(& $shellCases["overlay-server-disconnected"] $Shell)
    if ($failures) { return $failures }
    if (-not $env:AGTERM_WIN_GATE_WSL) { return @() }

    $session = Connect-OverlayServerCatalogSession $Shell
    if ($session -is [System.Array]) { return @($session) }
    Test-ServerOverlayHtml $Shell $session
}

# #994: a page the server opens from its own files (the session's `agtermctl session overlay open --html`) shows its
# document, with and without --js, not an empty frame (needs AGTERM_WIN_GATE_WSL).
$shellPreparations["overlay-server-file-html"] = { param($state) Initialize-OverlayServerLaunch $state }
$shellCaseLimits["overlay-server-file-html"] = 480
$shellCases["overlay-server-file-html"] = {
    param($Shell)
    $state = $Shell.State
    $dist = $env:AGTERM_WIN_GATE_WSL
    if (-not $dist) { return @() }
    $session = Connect-OverlayServerCatalogSession $Shell
    if ($session -is [System.Array]) { return @($session) }
    $id = $session
    $failures = @()
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
    # under the user's home, as the recipes write their pages (~/agterm-snapshots, a project's docs)
    $distHome = ((& wsl.exe -d $dist -e /bin/sh -c 'printf %s "$HOME"' 2>$null | Out-String) -replace "`r|`n", "")
    if (-not $distHome) { $distHome = "/tmp" }
    $folder = "$distHome/agterm-gate-page-$tag"
    $marker = "server-file-page-$tag"
    $pages = [ordered]@{
        "simple.html" = "<!doctype html><html><head><title>server page $tag</title></head><body><h1>$marker</h1></body></html>"
        "big.html" = "<!doctype html><html><head><title>big $tag</title></head><body><h1>$marker</h1>" + ("<p>" + ("lorem ipsum " * 40) + "</p>`n") * 500 + "</body></html>"
    }
    foreach ($fixture in "server-doc-classic.html", "server-doc-editorial.html") {
        $pages[$fixture] = (Get-Content (Join-Path $overlayFixtures $fixture) -Raw -Encoding UTF8) -replace '<body([^>]*)>', "<body`$1><h1>$marker</h1>"
    }
    & wsl.exe -d $dist -e mkdir -p $folder
    foreach ($name in $pages.Keys) {
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pages[$name]))
        # in pieces: a command line holds 32K characters
        $first = $true
        for ($at = 0; $at -lt $encoded.Length; $at += 24000) {
            $piece = $encoded.Substring($at, [Math]::Min(24000, $encoded.Length - $at))
            $op = if ($first) { ">" } else { ">>" }
            & wsl.exe -d $dist -e /bin/sh -c "printf %s $piece $op $folder/$name.b64"
            $first = $false
        }
        & wsl.exe -d $dist -e /bin/sh -c "base64 -d $folder/$name.b64 > $folder/$name && rm $folder/$name.b64"
    }
    $runs = @(
        @{ Page = "simple.html"; Args = "" }, @{ Page = "simple.html"; Args = " --js" },
        @{ Page = "big.html"; Args = "" },
        @{ Page = "server-doc-classic.html"; Args = " --navigation" }, @{ Page = "server-doc-editorial.html"; Args = " --size-percent 92" }
    )
    # the early start: the server's page browser runs before its first page asks for it (#994)
    $warm = @(Get-CimInstance Win32_Process -Filter "Name = 'msedgewebview2.exe'" -ErrorAction SilentlyContinue |
        ? { $_.CommandLine -notlike "*--type=*" -and $_.CommandLine -like "*$(Join-Path $state 'WebView2')*" })
    Write-Host "overlay-server-file-html: page browsers running before the first page: $($warm.Count)"
    foreach ($run in $runs) {
        $label = "$($run.Page)$($run.Args)"
        $opened = (& wsl.exe -d $dist -e /bin/sh -c "`"`$HOME/.local/bin/agtermctl`" session overlay open --html $folder/$($run.Page)$($run.Args) --target $id" 2>&1 | Out-String).Trim()
        Write-Host "overlay-server-file-html ($label): open replied $opened"
        $node = Wait-Until {
            $n = Get-Node $state $id
            if ($n.htmlOverlays -and $n.htmlOverlays[0].state -in @("loaded", "failed")) { $n }
        } 45
        if (-not $node) {
            $failures += "($label) the page never settled: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)"
        } else {
            Write-Host "overlay-server-file-html ($label): tree $($node.htmlOverlays[0] | ConvertTo-Json -Compress)"
            Start-Sleep -Milliseconds 1500
            Save-Snapshot $Shell ("server-file-" + ($label -replace '[^A-Za-z0-9]+', '-'))
            $read = Invoke-Ctl $state @("session", "overlay", "page", "--text", "--target", $id)
            $text = "$($read.result.document.text)"
            Write-Host "overlay-server-file-html ($label): page --text ok=$($read.ok) chars=$($text.Length) head='$($text.Substring(0, [Math]::Min(80, $text.Length)))' error=$($read.error)"
            if ($node.htmlOverlays[0].state -ne "loaded") { $failures += "($label) the page failed: $($node.htmlOverlays[0] | ConvertTo-Json -Compress)" }
            elseif (-not $read.ok -or $text -notmatch $marker) {
                $failures += "($label) the page shows no document: $($read | ConvertTo-Json -Compress -Depth 5)"
            }
        }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15 | Out-Null
    }
    & wsl.exe -d $dist -e rm -rf $folder
    # each open starts one page: a closed page the origin offered again would start one more (#994)
    Start-Sleep -Seconds 3
    $log = Get-AgtermWinLog $state
    $shown = @($log -split "`n" | ? { $_ -match "replica page over server session \[$id\]" })
    Write-Host "overlay-server-file-html: $(@($log -split "`n" | ? { $_ -match 'native page \d+: (loaded|failed)' }) -join '; ')"
    if ($shown.Count -ne $runs.Count) { $failures += "$($runs.Count) opens showed $($shown.Count) pages: a closed page came back" }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    $failures
}

# Test-ServerOverlayHtml opens a page from Windows' files on server session `$id`; local-server-overlay-html shares it.
function Test-ServerOverlayHtml($Shell, [string]$id) {
    $state = $Shell.State
    $failures = @()
    $page = Join-Path $overlayFixtures "overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--target", $id)
    if (-not $open.ok) { return @("server html overlay open replied $($open | ConvertTo-Json -Compress)") }
    $node = Wait-Until {
        $n = Get-Node $state $id
        if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n }
    } 45
    if (-not $node) {
        return $failures + @("server html overlay never reached loaded: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)")
    }
    Save-Snapshot $Shell "overlay-server-html"
    $noRead = Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)
    if ($noRead.error -ne "no overlay to read: the slot holds an html page") { $failures += "overlay text replied $($noRead | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "hide", "--target", $id) | Out-Null
    if (-not (Wait-Until { @((Get-Node $state $id).hiddenOverlays) -contains "session" } 5)) { $failures += "hide left hiddenOverlays '$((Get-Node $state $id).hiddenOverlays)'" }
    Invoke-Ctl $state @("session", "overlay", "show", "--target", $id) | Out-Null
    if (-not (Wait-Until { @((Get-Node $state $id).hiddenOverlays) -notcontains "session" } 5)) { $failures += "show left hiddenOverlays '$((Get-Node $state $id).hiddenOverlays)'" }
    $reload = Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id)
    if (-not $reload.ok) { $failures += "reload replied $($reload | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "resize", "--size-percent", "60", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).overlaySizePercent -eq 60 } 5)) { $failures += "resize read back '$((Get-Node $state $id).overlaySizePercent)'" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "html overlay stayed on tree after close" }
    $failures
}

# Back-compat: old case names (deprecated; use overlay-local-program / overlay-local-html).
$shellCases["overlay"] = $shellCases["overlay-local-program"]
$shellCases["overlay-html"] = $shellCases["overlay-local-html"]

# #339: agtermctl.exe setting a server session's status sets it on the server, as the server's own agtermctl does.
$shellCases["server-status"] = {
    param($Shell)
    $state = $Shell.State
    $dist = $env:AGTERM_WIN_GATE_WSL
    $session = Connect-OverlayServerCatalogSession $Shell
    if ($session -is [System.Array]) { return @($session) }
    $treeJson = { (& wsl.exe -d $dist -e /bin/sh -c '"$HOME/.local/bin/agtermctl" tree --json' 2>$null | Out-String) }
    Test-ServerStatusSet $Shell $session $treeJson
}

# Test-ServerStatusSet sets server session `$id`'s status from Windows and reads it back from the server's own tree, which
# `$TreeJson` prints; local-server-status shares it (#428). With `$ServerCtl`, which runs the server's agtermctl, it also
# checks that a completed --auto-reset the server sets on the selected row stays until the row is left, and that leaving
# it clears the server's status too.
function Test-ServerStatusSet($Shell, [string]$id, [scriptblock]$TreeJson, [scriptblock]$ServerCtl) {
    $state = $Shell.State
    $serverNode = {
        ((& $TreeJson) | ConvertFrom-Json).result.tree.workspaces | % { $_.sessions } | ? { $_.id -eq $id } | Select-Object -First 1
    }
    $failures = @()
    $reply = Invoke-Ctl $state @("session", "status", "blocked", "--blink", "--target", $id)
    if (-not $reply.ok) { $failures += "session status on the server session replied $($reply | ConvertTo-Json -Compress)" }
    $node = Wait-Until { $n = & $serverNode; if ($n.status -eq "blocked") { $n } } 10
    if (-not $node) { $failures += "the server's tree still shows '$((& $serverNode).status)'" }
    elseif (-not $node.statusBlink) { $failures += "the server's status lost --blink" }
    if (-not (Wait-Until { (Get-Node $state $id).status -eq "blocked" } 10)) { $failures += "the sidebar does not show the server's status" }
    $reply = Invoke-Ctl $state @("session", "status", "idle", "--target", $id)
    if (-not $reply.ok) { $failures += "session status idle replied $($reply | ConvertTo-Json -Compress)" }
    # the tree leaves out an idle session's status
    if (-not (Wait-Until { $n = & $serverNode; if ($n -and $n.status -in @($null, "idle")) { $n } } 10)) {
        $failures += "idle did not reach the server: it shows '$((& $serverNode).status)'"
    }
    if ($ServerCtl) {
        Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
        & $ServerCtl @("session", "status", "completed", "--auto-reset", "--target", $id) | Out-Null
        if (-not (Wait-Until { (Get-Node $state $id).status -eq "completed" } 10)) {
            $failures += "a completed --auto-reset set on the server never showed on the selected row ('$((Get-Node $state $id).status)')"
        } else {
            # it was cleared within milliseconds of arriving, as if the row had been visited
            Start-Sleep -Seconds 2
            $shown = (Get-Node $state $id).status
            if ($shown -ne "completed") { $failures += "the selected row's completed --auto-reset ended by itself: it shows '$shown'" }
            Save-Snapshot $Shell "server-completed-selected"
            $other = New-PowerShellSession $state
            if (-not $other) { $failures += "could not open a local session to leave the server row for" }
            else {
                Invoke-Ctl $state @("session", "select", "--target", $other) | Out-Null
                if (-not (Wait-Until { (Get-Node $state $id).status -in @($null, "idle") } 10)) {
                    $failures += "leaving the row did not clear its completed status ('$((Get-Node $state $id).status)')"
                }
                if (-not (Wait-Until { $n = & $serverNode; if ($n -and $n.status -in @($null, "idle")) { $n } } 10)) {
                    $failures += "leaving the row did not clear the server's status: it shows '$((& $serverNode).status)'"
                }
                Invoke-Ctl $state @("session", "close", "--target", $other) | Out-Null
            }
        }
    }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    $failures
}

# Test-DataAgtermButton clicks the page's full-size data-agterm button, which renames session `$id`; it returns failures.
function Test-DataAgtermButton($Shell, [string]$id) {
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return @("could not bring the window forward to click the button") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return @("no visible page frame to click") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 3)
    [AgtermInput]::Drag($x, $y, $x, $y)
    if (-not (Wait-Until { (Get-Node $state $id).name -eq "by-button" } 10)) {
        return @("the data-agterm button on a page without --js did not rename the session (name '$((Get-Node $state $id).name)')")
    }
    @()
}

# #865: a page runs its own scripts only with --js, as on a Mac. Each page's script retitles it; the tree's title tells
# whether it ran. A --url page from a local server and an --html file page, each without and with --js.
$shellCases["overlay-page-js"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $html = "<!doctype html><title>static</title><body style='font:20px sans-serif'><h1 id=h>no script ran</h1><button type=button data-agterm=session.rename data-agterm-target=$id data-agterm-args='{`"name`":`"by-button`"}' style='position:fixed;left:0;right:0;bottom:0;height:60%;font-size:20px'>rename</button><script>document.title='JS RAN';document.getElementById('h').textContent='JS RAN'</script></body>"
    $file = Join-Path $Shell.Dir "script.html"
    Set-Content -Path $file -Value $html -Encoding utf8
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $job = Start-Job -ArgumentList $port, $html -ScriptBlock {
        param($port, $html)
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port); $listener.Start()
        $body = [Text.Encoding]::UTF8.GetBytes($html)
        while ($true) {
            # Stop-Job cannot interrupt a blocked AcceptTcpClient or ReadLine: page-isolation waited 121 s on one
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 50; continue }
            $client = $listener.AcceptTcpClient()
            $client.ReceiveTimeout = 2000
            try {
                $stream = $client.GetStream(); $reader = [IO.StreamReader]::new($stream)
                while ($reader.ReadLine()) { }
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
                $stream.Write($head, 0, $head.Length); $stream.Write($body, 0, $body.Length); $stream.Flush()
            } catch { } finally { $client.Close() }
        }
    }
    $failures = @()
    try {
        foreach ($source in @(@("--url", "http://127.0.0.1:$port/"), @("--html", $file))) {
            foreach ($js in @($false, $true)) {
                $label = "$($source[0])$(if ($js) { ' --js' })"
                $open = Invoke-Ctl $state (@("session", "overlay", "open") + $source + $(if ($js) { @("--js") } else { @() }) + @("--target", $id))
                $page = if ($open.ok) { Wait-PageLoaded $state $id }
                if (-not $page) { $failures += "the $label page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)"; continue }
                $want = if ($js) { "JS RAN" } else { "static" }
                # a script that runs does so at once; without --js give it time to show it did not
                if (-not $js) { Start-Sleep 2 }
                $title = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].title; if ($t -eq $want) { $t } } 10
                if (-not $title) { $failures += "the $label page reads title '$((Get-Node $state $id).htmlOverlays[0].title)', not '$want'" }
                Save-Snapshot $Shell "page-js-$($source[0].TrimStart('-'))$(if ($js) { '-js' })"
                if ($source[0] -eq "--html" -and -not $js) {
                    # agterm's own scripts still run on it: a data-agterm button renames the session
                    $failures += Test-DataAgtermButton $Shell $id
                }
                Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
                Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
            }
        }
    } finally {
        Stop-Job $job -ErrorAction SilentlyContinue; Remove-Job $job -Force -ErrorAction SilentlyContinue
    }
    $failures
}

# Start-HitServer serves one HTML page on 127.0.0.1 from a job and counts its requests in a file, so a case reads how
# often the page was loaded; TcpListener needs no URL reservation, which HttpListener would.
function Start-HitServer([string]$Dir) {
    $hits = Join-Path $Dir "hits.txt"
    Set-Content -Path $hits -Value "" -NoNewline
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $job = Start-Job -ArgumentList $port, $hits -ScriptBlock {
        param($port, $hits)
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port); $listener.Start()
        $loads = 0
        while ($true) {
            # polled, as in the page-js server above
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 50; continue }
            $client = $listener.AcceptTcpClient()
            $client.ReceiveTimeout = 2000
            try {
                $stream = $client.GetStream(); $reader = [IO.StreamReader]::new($stream)
                $line = $reader.ReadLine()
                while ($reader.ReadLine()) { }
                if ($line -like "GET / *") { Add-Content -Path $hits -Value "hit"; $loads++ }
                $body = [Text.Encoding]::UTF8.GetBytes("<!doctype html><title>esc page</title><body style='font:20px sans-serif'><h1>agterm page</h1><p>loaded $loads times</p><input id=f placeholder=field></body>")
                $status = if ($line -like "GET / *") { "200 OK" } else { "404 Not Found" }
                $payload = if ($line -like "GET / *") { $body } else { [byte[]]@() }
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: text/html; charset=utf-8`r`nCache-Control: no-store`r`nContent-Length: $($payload.Length)`r`nConnection: close`r`n`r`n")
                $stream.Write($head, 0, $head.Length); $stream.Write($payload, 0, $payload.Length); $stream.Flush()
            } catch { } finally { $client.Close() }
        }
    }
    [pscustomobject]@{ Url = "http://127.0.0.1:$port/"; Hits = { @(Get-Content -Path $hits -ErrorAction SilentlyContinue | Where-Object { $_ }).Count }.GetNewClosure(); Job = $job }
}

# upstream #1312 and #1306 on Windows: a --url page opened with --esc hides or closes on an Esc its scripts leave, one
# without --esc keeps Esc, --esc needs --url; F5 and Ctrl+R pressed in a page reload it from its source
$shellCases["overlay-url-esc-reload"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $shellWindow = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.open } | Select-Object -First 1
    if ($shellWindow) { Invoke-Ctl $state @("window", "resize", $shellWindow.id, "--width", "900", "--height", "560") | Out-Null }
    $server = Start-HitServer $Shell.Dir
    $failures = @()
    try {
        $refused = Invoke-Ctl $state @("session", "overlay", "open", "--text", (Join-Path $Shell.Dir "none.log"), "--esc", "hide", "--target", $id)
        if ($refused.ok -or $refused.error -notmatch "--esc requires --url") { $failures += "--esc on a text page replied $($refused | ConvertTo-Json -Compress)" }
        $bad = Invoke-Ctl $state @("session", "overlay", "open", "--url", $server.Url, "--esc", "away", "--target", $id)
        if ($bad.ok -or $bad.error -notmatch "--esc must be close or hide") { $failures += "--esc away replied $($bad | ConvertTo-Json -Compress)" }
        $press = {
            param([byte]$key, [bool]$control)
            if (-not (Bring-Front $window)) { return $false }
            Start-Sleep -Milliseconds 500
            [AgtermInput]::Stroke($key, $control)
            $true
        }
        foreach ($esc in @("hide", "close", $null)) {
            $openArgs = @("session", "overlay", "open", "--url", $server.Url, "--target", $id) + $(if ($esc) { @("--esc", $esc) } else { @() })
            $open = Invoke-Ctl $state $openArgs
            if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the --esc $esc page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)"; continue }
            if ($esc -eq "hide") { Save-Snapshot $Shell "url-esc-page" }
            if (-not (& $press 0x1B $false)) { $failures += "could not bring the window forward for Esc"; continue }
            switch ($esc) {
                "hide" {
                    if (-not (Wait-Until { @((Get-Node $state $id).hiddenOverlays) -contains "session" } 10)) { $failures += "Esc left the --esc hide page shown" }
                    else { Save-Snapshot $Shell "url-esc-hidden" }
                    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
                }
                "close" {
                    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) {
                        $failures += "Esc left the --esc close page open"
                        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
                    }
                }
                default {
                    Start-Sleep 2
                    if (-not (Get-Node $state $id).htmlOverlays -or @((Get-Node $state $id).hiddenOverlays) -contains "session") { $failures += "Esc acted on a page opened without --esc" }
                }
            }
        }
        # the page left open above, without --esc: F5 and then Ctrl+R in it each load it again from the server
        if ((Get-Node $state $id).htmlOverlays) {
            foreach ($key in @(@{ Key = 0x74; Control = $false; Name = "F5" }, @{ Key = 0x52; Control = $true; Name = "Ctrl+R" })) {
                $before = & $server.Hits
                if (-not (& $press $key.Key $key.Control)) { $failures += "could not bring the window forward for $($key.Name)"; continue }
                if (-not (Wait-Until { (& $server.Hits) -gt $before } 10)) { $failures += "$($key.Name) in the page did not reload it ($before hits)" }
                Start-Sleep 1
                Save-Snapshot $Shell "url-reloaded-$($key.Name -replace '\W', '')"
            }
            Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        }
    } finally {
        Stop-Job $server.Job -ErrorAction SilentlyContinue; Remove-Job $server.Job -Force -ErrorAction SilentlyContinue
    }
    $failures
}
