# Split panes, scratch, the quick terminal and the dashboard: driven with agtermctl, the title bar's buttons (clicks
# posted as the mouse sends them) and the keymap's chords (sent to the focused terminal), read back through the tree,
# each pane's text and the windows on screen. Dot-sourced by shell-cases.ps1 after title-bar-cases.ps1 and
# palette-cases.ps1, whose AgtermWin32 and AgtermInput helpers they use.

function Get-Panes([IntPtr]$Window) { @([AgtermWin32]::VisibleChildren($Window, "agterm-native")) }

function Get-PaneText([string]$State, [string]$Id, [string]$Pane) {
    "$((Invoke-Ctl $State @("session", "text", "--target", $Id, "--pane", $Pane)).result.text)"
}

function Get-Rect([IntPtr]$Window) {
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($Window, [ref]$rect) | Out-Null
    $rect
}

# a split is a second shell beside the first: typed and read on its own, resized, focused, swapped, hidden and closed
$shellCases["split"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()

    Note "split"
    $reply = Invoke-Ctl $state @("session", "split", "--target", $id)
    if (-not $reply.ok) { return @("session split replied $($reply | ConvertTo-Json -Compress)") }
    $node = Get-Node $state $id
    if (-not $node.split -or -not $node.hasSplit -or $node.splitAxis -ne "vertical" -or -not $node.splitFocused) {
        $failures += "tree reads split '$($node.split)' hasSplit '$($node.hasSplit)' axis '$($node.splitAxis)' focused '$($node.splitFocused)'"
    }
    $panes = Wait-Until { $p = Get-Panes $window; if ($p.Count -eq 2) { , $p } } 5
    if (-not $panes) { $failures += "$(@(Get-Panes $window).Count) terminal(s) are visible, not 2" }
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match ">" } 30)) { return $failures + "the split's shell never showed a prompt" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "right", "echo split-pane-ok`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "split-pane-ok" })) { $failures += "the split pane did not run what was typed into it" }
    if ((Get-PaneText $state $id "left") -match "split-pane-ok") { $failures += "typing into the split reached the primary pane" }
    if ((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -notmatch "split-pane-ok") { $failures += "session text did not read the focused split" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo bare-type-ok`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left") -match "bare-type-ok" })) { $failures += "a bare session type did not reach the primary pane while the split had focus (#467)" }
    if ((Get-PaneText $state $id "right") -match "bare-type-ok") { $failures += "a bare session type reached the focused split (#467)" }
    Save-Snapshot $Shell "split"

    Note "resize"
    $resized = Invoke-Ctl $state @("session", "resize", "--target", $id, "--split-ratio", "0.3")
    if ($resized.result.ratio -ne 0.3) { $failures += "resize replied $($resized | ConvertTo-Json -Compress)" }
    if ((Get-Node $state $id).splitRatio -ne 0.3) { $failures += "tree reads splitRatio '$((Get-Node $state $id).splitRatio)'" }
    $panes = Get-Panes $window | Sort-Object { (Get-Rect $_).Left }
    if ($panes.Count -eq 2) {
        $left = Get-Rect $panes[0]; $right = Get-Rect $panes[1]
        $share = ($left.Right - $left.Left) / (($left.Right - $left.Left) + ($right.Right - $right.Left))
        if ([Math]::Abs($share - 0.3) -gt 0.03) { $failures += "the primary pane takes {0:N2} of the width, not 0.30" -f $share }
    }

    Note "focus and swap"
    Invoke-Ctl $state @("session", "focus", "left", "--target", $id) | Out-Null
    if ((Get-Node $state $id).splitFocused) { $failures += "focus left left the split focused" }
    $swap = Invoke-Ctl $state @("session", "swap", "--target", $id)
    if (-not $swap.ok) { $failures += "swap replied $($swap | ConvertTo-Json -Compress)" }
    if ((Get-PaneText $state $id "left") -notmatch "split-pane-ok") { $failures += "after swap the primary pane is not the split's terminal" }
    if (-not (Get-Node $state $id).splitFocused) { $failures += "focus did not follow its terminal across the swap" }

    Note "axis"
    Invoke-Ctl $state @("session", "split", "on", "--axis", "horizontal", "--target", $id) | Out-Null
    if ((Get-Node $state $id).splitAxis -ne "horizontal") { $failures += "the split did not turn top and bottom" }
    $panes = Get-Panes $window
    if ($panes.Count -eq 2 -and (Get-Rect $panes[0]).Top -eq (Get-Rect $panes[1]).Top) { $failures += "a top and bottom split's panes share a top edge" }
    Save-Snapshot $Shell "split-horizontal"

    Note "close the primary pane by its id: the other pane takes its place"
    # the tree names a pane only while a daemon or mail holds it, so the primary pane's shell reports its own id
    $file = Join-Path $state "pane-$id.txt"
    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "left", "`$env:AGTERM_PANE_ID | Set-Content -Encoding ascii '$file'`r") | Out-Null
    $left = Wait-Until { if (Test-Path $file) { "$(Get-Content $file -Raw)".Trim() } } 15
    $closed = if ($left) { Invoke-Ctl $state @("session", "split", "close", "--pane-id", $left, "--target", $id) }
    if (-not $left) { $failures += "the primary pane did not report its AGTERM_PANE_ID" }
    elseif (-not $closed.ok) { $failures += "split close --pane-id replied $($closed | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { -not (Get-Node $state $id).hasSplit } 10)) { $failures += "split close --pane-id of the primary left the split" }
    elseif ((Get-PaneText $state $id "left") -notmatch "bare-type-ok") { $failures += "the pane left after closing the primary is not the other terminal" }
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match ">" } 30)) { return $failures + "the new split's shell never showed a prompt" }

    Note "hide and close"
    Invoke-Ctl $state @("session", "split", "off", "--target", $id) | Out-Null
    $node = Get-Node $state $id
    if ($node.split -or -not $node.hasSplit) { $failures += "split off left split '$($node.split)' hasSplit '$($node.hasSplit)'" }
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 1 } 5)) { $failures += "a hidden split left $(@(Get-Panes $window).Count) terminals visible" }
    Invoke-Ctl $state @("session", "split", "close", "--target", $id) | Out-Null
    if ((Get-Node $state $id).hasSplit) { $failures += "split close left the split" }
    $none = Invoke-Ctl $state @("session", "focus", "--target", $id)
    if ($none.error -ne "session has no split") { $failures += "focus without a split replied $($none | ConvertTo-Json -Compress)" }
    $failures
}

# the title bar's split button, the scratch's control command, and the dashboard's chord, Esc and a click on a cell
$shellCases["panes-ui"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if ([AgtermWin32]::IsZoomed($window)) { [AgtermWin32]::ShowWindow($window, 9) | Out-Null }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $bar = Get-Bar $window

    Note "split button"
    Send-Click $window (Get-Centre $bar "split") $bar.Middle
    if (-not (Wait-Until { (Get-Node $state $id).split } 5)) { return @("the split button did not split the session") }
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 2 } 5)) { $failures += "the split button left $(@(Get-Panes $window).Count) terminal(s) visible" }
    Save-Snapshot $Shell "split-button"

    $terminal = Get-Panes $window | Select-Object -First 1
    [AgtermInput]::FocusOn($terminal)
    [AgtermInput]::SendChord($terminal, 0x31, $false)
    if ((Get-Node $state $id).splitFocused) { $failures += "Ctrl+1 did not focus the primary pane" }
    [AgtermInput]::SendChord($terminal, 0x32, $false)
    if (-not (Get-Node $state $id).splitFocused) { $failures += "Ctrl+2 did not focus the split pane" }
    [AgtermInput]::SendChord($terminal, 0x44, $true)
    if (-not (Wait-Until { -not (Get-Node $state $id).split } 5)) { $failures += "Ctrl+Shift+D did not hide the split" }
    [AgtermInput]::SendChord($terminal, 0x44, $true)
    if (-not (Wait-Until { (Get-Node $state $id).split } 5)) { $failures += "Ctrl+Shift+D did not restore the split" }

    Note "scratch control command"
    $terminal = Get-Panes $window | Select-Object -First 1
    [AgtermInput]::FocusOn($terminal)
    Invoke-Ctl $state @("session", "scratch", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).scratch } 5)) { $failures += "session scratch on did not show the scratch" }
    else {
        if (-not (Wait-Until { @(Get-Panes $window).Count -eq 1 } 5)) { $failures += "the scratch left $(@(Get-Panes $window).Count) terminals visible, not itself alone" }
        if (-not (Wait-Until { (Get-PaneText $state $id "scratch") -match ">" } 30)) { $failures += "the scratch's shell never showed a prompt" }
        Save-Snapshot $Shell "scratch"
        $scratch = Get-Panes $window | Select-Object -First 1
        [AgtermInput]::FocusOn($scratch)
        Invoke-Ctl $state @("session", "scratch", "off", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $id).scratch } 5)) { $failures += "session scratch off did not hide the scratch" }
        if (-not (Get-Node $state $id).scratchCwd) { $failures += "a hidden scratch's shell did not keep running" }
    }

    Note "dashboard chord"
    $terminal = Get-Panes $window | Select-Object -First 1
    [AgtermInput]::FocusOn($terminal)
    [AgtermInput]::SendChord($terminal, 0x4D, $true)
    $members = Wait-Until { $m = (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers; if ($m) { , $m } } 5
    if (@($members).Count -ne 2) { $failures += "Ctrl+Shift+M opened a dashboard of '$($members -join ', ')', not the split's two panes" }
    else {
        Save-Snapshot $Shell "dashboard"
        Send-Escape $window
        if (-not (Wait-Until { -not (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers } 5)) { $failures += "Esc did not close the dashboard" }
    }

    Note "dashboard click"
    Invoke-Ctl $state @("session", "focus", "left", "--target", $id) | Out-Null
    Invoke-Ctl $state @("dashboard", "--mru") | Out-Null
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($window, [ref]$client) | Out-Null
    $sidebar = [int][Math]::Round(240 * [AgtermWin32]::GetDpiForWindow($window) / 96)
    Send-Click $window ([int]($sidebar + 0.75 * ($client.Right - $sidebar))) ([int](($bar.Height + $client.Bottom) / 2))
    if (-not (Wait-Until { -not (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers } 5)) { $failures += "a click on a cell did not close the dashboard" }
    elseif (-not (Get-Node $state $id).splitFocused) { $failures += "a click on the split's cell did not focus the split" }

    Note "settings action"
    $settings = Open-Settings $Shell $window
    if (-not $settings) { $failures += "the settings action did not open Settings" }
    else {
        Save-Snapshot $Shell "settings-action"
        [AgtermWin32]::PostMessageW($settings, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    }
    $failures
}

# the quick terminal: one shell for the app in its own panel, kept while hidden, toggled by its title bar button
$shellCases["quick"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    $failures = @()
    $closed = Invoke-Ctl $state @("quick", "type", "echo no")
    if ($closed.error -ne "quick terminal not open") { $failures += "quick type before a show replied $($closed | ConvertTo-Json -Compress)" }

    Note "show"
    $show = Invoke-Ctl $state @("quick", "show")
    if (-not $show.ok) { return @("quick show replied $($show | ConvertTo-Json -Compress)") }
    if (-not (Invoke-Ctl $state @("tree")).result.tree.quickVisible) { $failures += "tree does not read quickVisible after quick show" }
    $panel = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "agterm-quick") | Select-Object -First 1 } 5
    if (-not $panel) { return $failures + "no quick terminal panel came up" }
    if (-not (Wait-Until { (Invoke-Ctl $state @("quick", "text")).result.text -match ">" } 30)) { return $failures + "the quick terminal's shell never showed a prompt" }
    Invoke-Ctl $state @("quick", "type", "echo quick-ok`r") | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("quick", "text")).result.text -match "quick-ok" })) { $failures += "the quick terminal did not run what was typed" }
    Save-ScreenSnapshot $Shell "quick"

    Note "hide keeps the shell"
    Invoke-Ctl $state @("quick", "hide") | Out-Null
    if ((Invoke-Ctl $state @("tree")).result.tree.quickVisible) { $failures += "quick hide left it visible" }
    if ([AgtermWin32]::IsWindowVisible($panel)) { $failures += "quick hide left the panel on screen" }
    Invoke-Ctl $state @("quick", "show") | Out-Null
    if ((Invoke-Ctl $state @("quick", "text")).result.text -notmatch "quick-ok") { $failures += "showing again started a new shell" }

    Note "title bar button"
    $bar = Get-Bar $window
    Send-Click $window (Get-Centre $bar "quick") $bar.Middle
    if (-not (Wait-Until { -not [AgtermWin32]::IsWindowVisible($panel) } 5)) { $failures += "the quick button did not hide a shown panel" }
    Start-Sleep -Milliseconds 600
    Send-Click $window (Get-Centre $bar "quick") $bar.Middle
    if (-not (Wait-Until { [AgtermWin32]::IsWindowVisible($panel) } 5)) { $failures += "the quick button did not show the panel" }
    Invoke-Ctl $state @("quick", "hide") | Out-Null
    $failures
}

# the dashboard from a script: named panes, the most recent sessions with a fixed font, and leaving by a selection
$shellCases["dashboard"] = {
    param($Shell)
    $state = $Shell.State
    $a = New-PowerShellSession $state
    $b = New-PowerShellSession $state @("--no-select")
    if (-not $a -or -not $b) { return @("session new failed") }
    $failures = @()
    Invoke-Ctl $state @("session", "split", "--target", $a) | Out-Null
    $reply = Invoke-Ctl $state @("dashboard", $a, "$($b):right")
    if (-not $reply.ok -or "$($reply.result.text)" -notmatch "unresolved: $($b):right") { $failures += "dashboard replied $($reply | ConvertTo-Json -Compress)" }
    $tree = (Invoke-Ctl $state @("tree")).result.tree
    if ((@($tree.dashboardMembers) -join ",") -ne "$($a):left,$($a):right") { $failures += "dashboardMembers are '$($tree.dashboardMembers -join ',')'" }
    # a session is recent once selected, as on a Mac; the dashboard opened above left the selection alone
    Invoke-Ctl $state @("session", "select", "--target", $b) | Out-Null
    Invoke-Ctl $state @("session", "select", "--target", $a) | Out-Null
    $mru = Invoke-Ctl $state @("dashboard", "--mru", "--font-size", "9")
    if (-not $mru.ok) { $failures += "dashboard --mru replied $($mru | ConvertTo-Json -Compress)" }
    $tree = (Invoke-Ctl $state @("tree")).result.tree
    if (@($tree.dashboardMembers).Count -ne 3) { $failures += "the most recent sessions made '$($tree.dashboardMembers -join ',')'" }
    if ($tree.dashboardFontSize -ne 9 -or $tree.dashboardFontMode -ne "fixed") { $failures += "font reads '$($tree.dashboardFontSize)' '$($tree.dashboardFontMode)'" }
    if (-not $tree.dashboardHighlighted) { $failures += "no cell is highlighted" }
    Save-Snapshot $Shell "dashboard-mru"
    if ((@($tree.dashboardMembers) | Select-Object -First 1) -ne "$($a):left") { $failures += "the most recent session is not first: '$($tree.dashboardMembers -join ',')'" }
    Invoke-Ctl $state @("session", "select", "--target", $b) | Out-Null
    if ((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers) { $failures += "selecting a session left the dashboard open" }
    $none = Invoke-Ctl $state @("dashboard", "--close")
    if (-not $none.ok) { $failures += "dashboard --close with none open replied $($none | ConvertTo-Json -Compress)" }
    # the MRU grid follows the flagged view (umputun/agterm#1238, #692): only the flagged session, then nothing
    Invoke-Ctl $state @("session", "flag", "on", "--target", $b) | Out-Null
    Invoke-Ctl $state @("sidebar", "mode", "flagged") | Out-Null
    $scoped = Invoke-Ctl $state @("dashboard", "--mru")
    $members = @((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers) -join ","
    if (-not $scoped.ok -or $members -ne "$($b):left") { $failures += "in the flagged view dashboard --mru showed '$members': $($scoped | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("dashboard", "--close") | Out-Null
    Invoke-Ctl $state @("session", "flag", "off", "--target", $b) | Out-Null
    $empty = Invoke-Ctl $state @("dashboard", "--mru")
    if ($empty.ok -or "$($empty.error)" -notmatch "no recent sessions") { $failures += "an empty flagged view's dashboard --mru replied $($empty | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("sidebar", "mode", "tree") | Out-Null
    $failures
}

# Get-OrangeCount counts the pixels of the default Blocked color (#FF9F0A) in a client rectangle of a window capture.
function Get-OrangeCount([IntPtr]$Window, [int]$Left, [int]$Top, [int]$Right, [int]$Bottom) {
    $rect = Get-Rect $Window
    $origin = Get-ScreenPoint $Window 0 0
    $bitmap = New-Object System.Drawing.Bitmap ([Math]::Max(1, $rect.Right - $rect.Left)), ([Math]::Max(1, $rect.Bottom - $rect.Top))
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $dc = $graphics.GetHdc()
    [AgtermSnapshot]::PrintWindow($Window, $dc, 2) | Out-Null
    $graphics.ReleaseHdc($dc)
    $graphics.Dispose()
    $dx = $origin.X - $rect.Left; $dy = $origin.Y - $rect.Top
    $count = 0
    for ($y = $Top; $y -lt $Bottom; $y += 2) {
        for ($x = $Left; $x -lt $Right; $x += 2) {
            if (($x + $dx) -ge $bitmap.Width -or ($y + $dy) -ge $bitmap.Height) { continue }
            $p = $bitmap.GetPixel($x + $dx, $y + $dy)
            if ($p.R -gt 230 -and $p.G -gt 130 -and $p.G -lt 175 -and $p.B -lt 50) { $count++ }
        }
    }
    $bitmap.Dispose()
    $count
}

# the dashboard as upstream draws it (#723): the window body with the sidebar hidden and a stripped title bar, a card per
# pane whose chip carries its session's status (active and blinking, blocked, idle, a split's two panes), the highlight
# moved by the arrows and a click that rings a card before entering it
$shellCases["dashboard-cards"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if ([AgtermWin32]::IsZoomed($window)) { [AgtermWin32]::ShowWindow($window, 9) | Out-Null }
    $a = New-PowerShellSession $state
    $b = New-PowerShellSession $state @("--no-select")
    $c = New-PowerShellSession $state @("--no-select")
    if (-not $a -or -not $b -or -not $c) { return @("session new failed") }
    foreach ($id in @($a, $b, $c)) { if (-not (Wait-Prompt $state $id)) { return @("a session never reached its prompt") } }
    $failures = @()
    Invoke-Ctl $state @("session", "split", "--target", $a) | Out-Null
    Invoke-Ctl $state @("session", "rename", "--target", $a, "agent-working") | Out-Null
    Invoke-Ctl $state @("session", "rename", "--target", $b, "agent-waiting-on-you") | Out-Null
    Invoke-Ctl $state @("session", "rename", "--target", $c, "idle-shell") | Out-Null
    Invoke-Ctl $state @("session", "status", "active", "--blink", "--target", $a) | Out-Null
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $b) | Out-Null

    Note "open"
    $reply = Invoke-Ctl $state @("dashboard", $a, $b, $c)
    if (-not $reply.ok) { return @("dashboard replied $($reply | ConvertTo-Json -Compress)") }
    $members = @((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers) -join ","
    if ($members -ne "$($a):left,$($a):right,$($b):left,$($c):left") { $failures += "dashboardMembers are '$members'" }
    if (-not (Wait-Until { -not (Get-Sidebar $window) } 5)) { $failures += "the sidebar stayed beside the grid" }
    if (@(Get-Panes $window).Count -ne 4) { $failures += "the grid shows $(@(Get-Panes $window).Count) terminals, not 4" }
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($window, [ref]$client) | Out-Null
    $bar = Get-Bar $window
    $middleX = [int]($client.Right / 2); $middleY = [int](($bar.Height + $client.Bottom) / 2)
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "dashboard-cards"
    # the blocked session's card is the grid's third, bottom left: its chip is filled with the Blocked color
    if ((Get-OrangeCount $window 0 $middleY $middleX $client.Bottom) -lt 10) { $failures += "the blocked session's chip is not in the Blocked color" }
    if ((Get-OrangeCount $window $middleX $middleY $client.Right $client.Bottom) -gt 0) { $failures += "the idle session's chip took the Blocked color" }
    Start-Sleep -Milliseconds 220
    Save-Snapshot $Shell "dashboard-cards-pulse"

    Note "highlight"
    $before = "$((Invoke-Ctl $state @("tree")).result.tree.dashboardHighlighted)"
    [AgtermWin32]::PostMessageW($window, 0x0100, [IntPtr]0x28, [IntPtr]::Zero) | Out-Null  # VK_DOWN
    if (-not (Wait-Until { "$((Invoke-Ctl $state @("tree")).result.tree.dashboardHighlighted)" -ne $before } 5)) { $failures += "Down did not move the highlight from '$before'" }
    Save-Snapshot $Shell "dashboard-cards-highlight"
    Invoke-Ctl $state @("session", "status", "idle", "--target", $b) | Out-Null
    if (-not (Wait-Until { (Get-OrangeCount $window 0 $middleY $middleX $client.Bottom) -lt 10 } 5)) { $failures += "the chip kept the Blocked color after the status cleared" }
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $b) | Out-Null
    if (-not (Wait-Until { (Get-OrangeCount $window 0 $middleY $middleX $client.Bottom) -ge 10 } 5)) { $failures += "the chip did not take a status set while the grid was open" }

    Note "click"
    # a tree read whose sample of the panes' programs is over 2 s old takes a new one first, longer than the ring shows
    Invoke-Ctl $state @("tree") | Out-Null
    Send-Click $window ([int]($client.Right / 4)) ([int](($middleY + $client.Bottom) / 2))
    Start-Sleep -Milliseconds 60
    if ("$((Invoke-Ctl $state @("tree")).result.tree.dashboardHighlighted)" -ne "$($b):left") { $failures += "a click did not ring the blocked session's card first" }
    Save-Snapshot $Shell "dashboard-cards-click"
    if (-not (Wait-Until { -not (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers } 5)) { $failures += "a click on a card did not enter it" }
    elseif (-not (Get-Node $state $b).active) { $failures += "a click on the blocked session's card did not select it" }
    if (-not (Wait-Until { Get-Sidebar $window } 5)) { $failures += "the sidebar did not come back" }
    Save-Snapshot $Shell "dashboard-cards-entered"
    Invoke-Ctl $state @("session", "status", "idle", "--target", $a) | Out-Null
    Invoke-Ctl $state @("session", "status", "idle", "--target", $b) | Out-Null

    Note "a titled page over the idle shell: its card's cover names the title, then the page's file dimmed"
    Invoke-Ctl $state @("session", "overlay", "open", "--html", (Join-Path $overlayFixtures "overlay-page.html"), "--target", $c) | Out-Null
    if (-not (Wait-Until { $p = (Get-Node $state $c).htmlOverlays; if ($p -and $p[0].title) { $p } } 30)) { $failures += "the page over the idle shell never reported its title" }
    else {
        Invoke-Ctl $state @("dashboard", $a, $b, $c) | Out-Null
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers } 5)) { $failures += "the dashboard with the page did not open" }
        else {
            Start-Sleep -Milliseconds 300
            Save-Snapshot $Shell "dashboard-cards-page"
        }
        Invoke-Ctl $state @("dashboard", "--close") | Out-Null
    }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $c) | Out-Null

    Note "a grid of a's split alone keeps its card when a's left pane exits and the split takes its place"
    Invoke-Ctl $state @("dashboard", "$($a):right") | Out-Null
    if (-not (Wait-Until { "$((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers)" -eq "$($a):right" } 5)) { $failures += "dashboard $($a):right did not open" }
    else {
        Invoke-Ctl $state @("session", "type", "--target", $a, "--pane", "left", "exit`r") | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $a).hasSplit } 15)) { $failures += "a's split did not take the left pane's place" }
        elseif (-not (Wait-Until { "$((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers)" -eq "$($a):left" } 5)) {
            $failures += "the promoted split's card left the grid: members '$((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers)'"
        }
        Invoke-Ctl $state @("dashboard", "--close") | Out-Null
    }
    $failures
}

function Get-Zoomed([string]$State) { "$((Invoke-Ctl $State @("tree")).result.tree.zoomedSurface)" }

function Get-Sidebar([IntPtr]$Window) { Get-SidebarView $Window }

# terminal zoom fills the window with one surface, by its chord, the title bar button and surface zoom: the sidebar
# and the other pane step aside, leaving puts the split back at its ratio, and closing the zoomed split ends the zoom
$shellCases["terminal-zoom"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if ([AgtermWin32]::IsZoomed($window)) { [AgtermWin32]::ShowWindow($window, 9) | Out-Null }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    Invoke-Ctl $state @("session", "split", "--target", $id) | Out-Null
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 2 } 5)) { return @("the split never showed") }
    Invoke-Ctl $state @("session", "resize", "--target", $id, "--split-ratio", "0.3") | Out-Null
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($window, [ref]$client) | Out-Null
    $bar = Get-Bar $window
    $origin = Get-ScreenPoint $window 0 0
    $left = "surface:$($id):left"; $right = "surface:$($id):right"
    $splitPane = Get-Panes $window | Sort-Object { (Get-Rect $_).Left } | Select-Object -Last 1

    Note "chord"
    [AgtermInput]::FocusOn($splitPane)
    [AgtermInput]::SendChord($splitPane, 0x0D, $true)
    if (-not (Wait-Until { (Get-Zoomed $state) -eq $right } 5)) { $failures += "Ctrl+Shift+Enter zoomed '$(Get-Zoomed $state)', not $right" }
    $panes = Wait-Until { $p = Get-Panes $window; if ($p.Count -eq 1) { , $p } } 5
    if (-not $panes) { $failures += "the zoom left $(@(Get-Panes $window).Count) terminals visible, not 1" }
    else {
        $r = Get-Rect $panes[0]
        if ($panes[0] -ne $splitPane) { $failures += "the zoom shows the primary pane, not the focused split" }
        if ($r.Left -ne $origin.X -or ($r.Right - $r.Left) -ne $client.Right) {
            $failures += "the zoomed pane spans $($r.Left - $origin.X)..$($r.Right - $origin.X), not the client's 0..$($client.Right)"
        }
    }
    if (Get-Sidebar $window) { $failures += "the sidebar stayed visible under the zoom" }
    if (-not (Get-Node $state $id).splitFocused) { $failures += "the zoom moved focus off the split" }
    Save-Snapshot $Shell "terminal-zoom"

    Note "the button leaves"
    Send-Click $window (Get-Centre $bar "zoom") $bar.Middle
    if (-not (Wait-Until { -not (Get-Zoomed $state) } 5)) { $failures += "the zoom button did not leave the zoom" }
    $panes = Wait-Until { $p = Get-Panes $window | Sort-Object { (Get-Rect $_).Left }; if ($p.Count -eq 2) { , $p } } 5
    if (-not $panes) { $failures += "leaving the zoom left $(@(Get-Panes $window).Count) terminals visible, not 2" }
    else {
        $a = Get-Rect $panes[0]; $b = Get-Rect $panes[1]
        $share = ($a.Right - $a.Left) / (($a.Right - $a.Left) + ($b.Right - $b.Left))
        if ([Math]::Abs($share - 0.3) -gt 0.03) { $failures += "after the zoom the primary pane takes {0:N2} of the width, not 0.30" -f $share }
    }
    if (-not (Wait-Until { Get-Sidebar $window } 5)) { $failures += "the sidebar did not come back" }
    Save-Snapshot $Shell "terminal-zoom-left"

    Note "surface zoom"
    $reply = Invoke-Ctl $state @("surface", "zoom", "show", "--target", $left)
    if ($reply.result.id -ne $left -or (Get-Zoomed $state) -ne $left) { $failures += "surface zoom show replied $($reply | ConvertTo-Json -Compress)" }
    $panes = Wait-Until { $p = Get-Panes $window; if ($p.Count -eq 1) { , $p } } 5
    if (-not $panes -or $panes[0] -eq $splitPane) { $failures += "surface zoom on the left pane did not show it alone" }
    $refused = Invoke-Ctl $state @("surface", "zoom", "show", "--target", "surface:$($id):scratch")
    if ($refused.error -ne "surface not available: surface:$($id):scratch") { $failures += "zooming a missing scratch replied $($refused | ConvertTo-Json -Compress)" }
    $quick = Invoke-Ctl $state @("surface", "zoom", "--target", "quick")
    if ($quick.error -ne "surface not available: quick") { $failures += "zooming quick replied $($quick | ConvertTo-Json -Compress)" }

    Note "closing the zoomed split ends it"
    Invoke-Ctl $state @("surface", "zoom", "show", "--target", $right) | Out-Null
    if ((Get-Zoomed $state) -ne $right) { $failures += "surface zoom did not move to the split" }
    Invoke-Ctl $state @("session", "split", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Zoomed $state) } 5)) { $failures += "closing the zoomed split left '$(Get-Zoomed $state)' zoomed" }
    if (-not (Wait-Until { Get-Sidebar $window } 5)) { $failures += "the sidebar did not come back after the split closed" }
    $failures
}

# Get-PanePeak is the brightest channel in the top band of a pane, where its prompt is, read off the window's shot: a
# muted pane's text is fainter, its background the same.
function Get-PanePeak([IntPtr]$Window, [IntPtr]$Pane) {
    $shot = Get-Shot $Window
    try {
        $outer = Get-Rect $Window; $rect = Get-Rect $Pane
        $width = [Math]::Min(360, $rect.Right - $rect.Left); $height = [Math]::Min(72, $rect.Bottom - $rect.Top)
        $peak = 0
        for ($y = 0; $y -lt $height; $y += 2) {
            for ($x = 0; $x -lt $width; $x++) {
                $c = $shot.Bitmap.GetPixel($rect.Left - $outer.Left + $x, $rect.Top - $outer.Top + $y)
                $peak = [Math]::Max($peak, [Math]::Max([int]$c.R, [Math]::Max([int]$c.G, [int]$c.B)))
            }
        }
        $peak
    } finally { $shot.Bitmap.Dispose() }
}

# Settings > Appearance > Inactive pane and backdrop mute (#813): the unfocused pane of a split, and both panes behind a
# floating overlay, fade toward their background by the strength native.json keeps as the Mac's inactivePaneMuteStrength.
$shellCases["pane-mute"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()

    Note "the unfocused pane of a split"
    Invoke-Ctl $state @("session", "split", "--target", $id) | Out-Null
    $panes = Wait-Until { $p = @(Get-Panes $window | Sort-Object { (Get-Rect $_).Left }); if ($p.Count -eq 2) { , $p } } 5
    if (-not $panes) { return @("the split did not show two panes") }
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match ">" } 30)) { return @("the split's shell never showed a prompt") }
    Start-Sleep -Milliseconds 300
    $left = Get-PanePeak $window $panes[0]; $right = Get-PanePeak $window $panes[1]
    if ($left -gt $right - 30) { $failures += "with the split focused the primary pane's text peaks at $left, the split's at $right" }
    Save-Snapshot $Shell "pane-mute-split"
    Invoke-Ctl $state @("session", "focus", "left", "--target", $id) | Out-Null
    Start-Sleep -Milliseconds 300
    $left = Get-PanePeak $window $panes[0]; $right = Get-PanePeak $window $panes[1]
    if ($right -gt $left - 30) { $failures += "with the primary pane focused the split's text peaks at $right, the primary's at $left" }

    Note "strength 0 turns it off"
    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return $failures + @("Settings did not open") }
    $shown = [int][AgtermSettings]::SendMessageW((Get-Control $settings "paneMuteArrows"), 0x0400 + 114, [IntPtr]::Zero, [IntPtr]::Zero)  # UDM_GETPOS32
    if ($shown -ne 5) { $failures += "the mute starts at $shown, not the Mac's 5" }
    Set-Arrows $settings "paneMuteArrows" 0
    Send-Notification $settings "paneMute" 0x0300  # EN_CHANGE
    Save-Snapshot $Shell "settings-pane-mute" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    if ((Get-Saved $state).appearance.inactivePaneMuteStrength -ne 0) { $failures += "native.json keeps inactivePaneMuteStrength '$((Get-Saved $state).appearance.inactivePaneMuteStrength)'" }
    Start-Sleep -Milliseconds 300
    $left = Get-PanePeak $window $panes[0]; $right = Get-PanePeak $window $panes[1]
    if ([Math]::Abs($left - $right) -gt 20) { $failures += "with the mute off the panes' text peaks at $left and $right" }
    Save-Snapshot $Shell "pane-mute-off"

    Note "a floating overlay mutes both panes at 10"
    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    Set-Arrows $settings "paneMuteArrows" 10
    Send-Notification $settings "paneMute" 0x0300
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings again") }
    $clear = Get-PanePeak $window $panes[0]
    Invoke-Ctl $state @("session", "overlay", "open", "ping -n 60 127.0.0.1", "--size-percent", "50", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).overlay } 10)) { $failures += "the overlay never opened" }
    Start-Sleep -Milliseconds 500
    $left = Get-PanePeak $window $panes[0]; $right = Get-PanePeak $window $panes[1]
    if ($left -gt $clear - 30 -or $right -gt $clear - 30) { $failures += "behind a floating overlay the panes' text peaks at $left and $right, $clear before it" }
    Save-Snapshot $Shell "pane-mute-backdrop"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}
