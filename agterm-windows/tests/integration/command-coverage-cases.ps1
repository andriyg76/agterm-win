# Command coverage: each agtermctl command that no other case calls runs once on the release build, its effect is
# read back from the tree (or the reply where the tree has no field), and the app is still answering afterwards.
# One quick case per group, no fixed sleeps. Dot-sourced by shell-cases.ps1 after pick-ask-cases.ps1 (Open-Pick),
# panes-cases.ps1 (Get-PaneText), restore-cases.ps1 and live-cases.ps1 (the Live preparation, teardown and
# Start-LiveCase).

function Get-CoverWorkspace([string]$State, [string]$Id) {
    (Invoke-Ctl $State @("tree")).result.tree.workspaces | ? { $_.id -eq $Id } | Select-Object -First 1
}

# Test-CoverAlive is the check every case ends on: the app still answers and its process is still running.
function Test-CoverAlive($Shell) {
    if ($Shell.Process.HasExited) { return "the app exited (code $($Shell.Process.ExitCode))" }
    if (-not (Invoke-Ctl $Shell.State @("tree")).ok) { return "the app stopped answering tree" }
}

# Get-CoverPaneId reads a pane's id from its own shell: msg --as takes SESSION:PANE-ID, and the tree carries no pane id here.
function Get-CoverPaneId([string]$State, [string]$Id) {
    $file = Join-Path $State "pane-$Id.txt"
    Invoke-Ctl $State @("session", "type", "--target", $Id, "`$env:AGTERM_PANE_ID | Set-Content -Encoding ascii '$file'`r") | Out-Null
    Wait-Until { if (Test-Path $file) { "$(Get-Content $file -Raw)".Trim() } } 15
}

# workspace rename, select, go, new --after/--before, move, flag, collapse, expand and delete
$shellCases["cover-workspace"] = {
    param($Shell)
    $state = $Shell.State
    $first = (Invoke-Ctl $state @("workspace", "new", "cover-a")).result.id
    $second = (Invoke-Ctl $state @("workspace", "new", "cover-b")).result.id
    if (-not $first -or -not $second) { return @("workspace new made no workspace") }
    $inFirst = New-PowerShellSession $state @("--workspace", $first)
    $inSecond = New-PowerShellSession $state @("--workspace", $second)
    if (-not $inFirst -or -not $inSecond) { return @("session new --workspace made no session") }
    $failures = @()

    Note "rename"
    Invoke-Ctl $state @("workspace", "rename", "cover-renamed", "--target", $first) | Out-Null
    if ((Get-CoverWorkspace $state $first).name -ne "cover-renamed") { $failures += "rename: tree reads '$((Get-CoverWorkspace $state $first).name)'" }

    Note "select and go"
    Invoke-Ctl $state @("workspace", "select", "--target", $first) | Out-Null
    if (-not (Get-CoverWorkspace $state $first).active) { $failures += "select: the workspace is not active" }
    Invoke-Ctl $state @("workspace", "go", "--to", "next") | Out-Null
    if ((Get-CoverWorkspace $state $first).active) { $failures += "go --to next: the selection stayed on the first workspace" }

    Note "new --after and --before"
    $between = (Invoke-Ctl $state @("workspace", "new", "cover-between", "--after", $first)).result.id
    $ahead = (Invoke-Ctl $state @("workspace", "new", "cover-ahead", "--before", $first)).result.id
    $placed = @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { -not $_.root } | % { $_.id })
    $at = [array]::IndexOf($placed, $first)
    if (-not $between -or -not $ahead -or $at -lt 1 -or $placed[$at - 1] -ne $ahead -or $placed[$at + 1] -ne $between) {
        $failures += "new --after/--before: the order around $first is $($placed -join ', ')"
    }
    foreach ($made in @($between, $ahead)) { if ($made) { Invoke-Ctl $state @("workspace", "delete", "--target", $made) | Out-Null } }

    Note "move"
    Invoke-Ctl $state @("workspace", "move", "--to", "top", "--target", $second) | Out-Null
    $order = @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { -not $_.root } | % { $_.id })
    if ($order[0] -ne $second) { $failures += "move --to top: the first workspace is $($order[0]), not $second" }

    Note "flag"
    Invoke-Ctl $state @("workspace", "flag", "on", "--target", $first) | Out-Null
    if (-not (Get-Node $state $inFirst).flagged) { $failures += "flag on: the workspace's session is not flagged" }
    Invoke-Ctl $state @("workspace", "flag", "off", "--target", $first) | Out-Null
    if ((Get-Node $state $inFirst).flagged) { $failures += "flag off: the session is still flagged" }

    Note "collapse and expand"
    Invoke-Ctl $state @("workspace", "collapse", "--target", $first) | Out-Null
    if (-not (Get-CoverWorkspace $state $first).collapsed) { $failures += "collapse: tree does not read collapsed" }
    Invoke-Ctl $state @("workspace", "expand", "--target", $first) | Out-Null
    if ((Get-CoverWorkspace $state $first).collapsed) { $failures += "expand: tree still reads collapsed" }

    Note "delete"
    $deleted = Invoke-Ctl $state @("workspace", "delete", "--target", $second)
    if (-not $deleted.ok) { $failures += "delete replied $($deleted | ConvertTo-Json -Compress)" }
    elseif (Wait-Until { Get-CoverWorkspace $state $second } 2) { $failures += "delete: the workspace is still in the tree" }
    Save-Snapshot $Shell "cover-workspace" (Get-ShellWindow $Shell)
    $failures + @(Test-CoverAlive $Shell)
}

# session move (to a workspace, to the top level, under a parent), seen, collapse, expand and convert --companion
$shellCases["cover-session-move"] = {
    param($Shell)
    $state = $Shell.State
    $workspace = (Invoke-Ctl $state @("workspace", "new", "cover-move")).result.id
    $parent = New-PowerShellSession $state
    $moved = New-PowerShellSession $state
    if (-not $workspace -or -not $parent -or -not $moved) { return @("could not make the workspace and sessions") }
    $failures = @()

    Note "move to a workspace and back to the top level"
    Invoke-Ctl $state @("session", "move", $workspace, "--target", $moved) | Out-Null
    if (-not (@((Get-CoverWorkspace $state $workspace).sessions | % { $_.id }) -contains $moved)) { $failures += "move <workspace>: the session is not in it" }
    Invoke-Ctl $state @("session", "move", "root", "--target", $moved) | Out-Null
    $root = (Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.root } | Select-Object -First 1
    if (-not (@($root.sessions | % { $_.id }) -contains $moved)) { $failures += "move root: the session is not top-level" }

    Note "move under a parent, collapse, expand"
    Invoke-Ctl $state @("session", "move", "--parent", $parent, "--target", $moved) | Out-Null
    if ((Get-Node $state $moved).parent -ne $parent) { $failures += "move --parent: parent reads '$((Get-Node $state $moved).parent)'" }
    Invoke-Ctl $state @("session", "collapse", "--target", $parent) | Out-Null
    if (-not (Get-Node $state $parent).collapsed) { $failures += "collapse: the parent does not read collapsed" }
    Invoke-Ctl $state @("session", "expand", "--target", $parent) | Out-Null
    if ((Get-Node $state $parent).collapsed) { $failures += "expand: the parent still reads collapsed" }

    Note "seen"
    Invoke-Ctl $state @("notify", "cover", "--target", $parent) | Out-Null
    if (Wait-Until { (Get-Node $state $parent).unseen } 5) {
        Invoke-Ctl $state @("session", "seen", "--target", $parent) | Out-Null
        if ((Get-Node $state $parent).unseen) { $failures += "seen: unseen still reads $((Get-Node $state $parent).unseen)" }
    } else { Skip-Step "notify raised no unseen badge on a session of the focused window, so seen has nothing to clear" }

    Note "convert --companion"
    $converted = Invoke-Ctl $state @("session", "convert", "--companion", "--target", $parent)
    if (-not $converted.ok) { $failures += "convert --companion replied $($converted | ConvertTo-Json -Compress)" }
    elseif ((Get-Node $state $parent).parent -eq $null) { $failures += "convert --companion: the session is not a companion of the new shell" }
    Save-Snapshot $Shell "cover-session-move" (Get-ShellWindow $Shell)
    $failures + @(Test-CoverAlive $Shell)
}

# split visibility, quick visibility, sidebar visibility, overlay toggle and overlay copy
$shellCases["cover-visibility"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("no session at a prompt") }
    $failures = @()

    Note "split visibility"
    Invoke-Ctl $state @("session", "split", "visibility", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).split } 10)) { $failures += "split visibility on: the split is not shown" }
    Invoke-Ctl $state @("session", "split", "visibility", "off", "--target", $id) | Out-Null
    $node = Get-Node $state $id
    if ($node.split -or -not $node.hasSplit) { $failures += "split visibility off: split=$($node.split) hasSplit=$($node.hasSplit), not a hidden live split" }

    Note "sidebar and quick visibility"
    Invoke-Ctl $state @("sidebar", "visibility", "hide") | Out-Null
    if ((Invoke-Ctl $state @("tree")).result.tree.sidebarVisible -ne $false) { $failures += "sidebar visibility hide: sidebarVisible is not false" }
    Invoke-Ctl $state @("sidebar", "visibility", "show") | Out-Null
    if ((Invoke-Ctl $state @("tree")).result.tree.sidebarVisible -ne $true) { $failures += "sidebar visibility show: sidebarVisible is not true" }
    # act runs a menu action by name, as a key press would (upstream action.run)
    if (-not (Invoke-Ctl $state @("act", "toggle_sidebar")).ok) { $failures += "act toggle_sidebar was refused" }
    elseif (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.sidebarVisible -eq $false } 5)) { $failures += "act toggle_sidebar did not hide the sidebar" }
    Invoke-Ctl $state @("act", "toggle_sidebar") | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.sidebarVisible -eq $true } 5)) { $failures += "a second act toggle_sidebar did not show the sidebar" }
    $unmapped = Invoke-Ctl $state @("act", "select_theme")
    if ($unmapped.ok -or $unmapped.error -notmatch "select_theme") { $failures += "act select_theme replied $($unmapped | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("quick", "visibility", "show") | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.quickVisible } 10)) { $failures += "quick visibility show: quickVisible is not true" }
    Invoke-Ctl $state @("quick", "visibility", "hide") | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.quickVisible -eq $false } 10)) { $failures += "quick visibility hide: quickVisible is not false" }

    Note "overlay toggle and copy"
    $opened = Invoke-Ctl $state @("session", "overlay", "open", "ping -n 30 127.0.0.1", "--target", $id)
    if (-not $opened.ok) { return $failures + "overlay open replied $($opened | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "toggle", "--target", $id) | Out-Null
    if (-not (@((Get-Node $state $id).hiddenOverlays) -contains "session")) { $failures += "overlay toggle: the overlay is not hidden" }
    Invoke-Ctl $state @("session", "overlay", "toggle", "--target", $id) | Out-Null
    if (@((Get-Node $state $id).hiddenOverlays) -contains "session") { $failures += "overlay toggle again: the overlay is still hidden" }
    $copy = Invoke-Ctl $state @("session", "overlay", "copy", "--target", $id)
    if (-not $copy.ok -and $copy.error -notmatch "no selection") { $failures += "overlay copy replied $($copy | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    Save-Snapshot $Shell "cover-visibility" (Get-ShellWindow $Shell)
    $failures + @(Test-CoverAlive $Shell)
}

# font inc, dec and reset; session background image, text, color and clear
$shellCases["cover-font-background"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("no session at a prompt") }
    $failures = @()

    Note "font"
    $start = (Get-Node $state $id).fontSize
    Invoke-Ctl $state @("font", "inc", "--target", $id) | Out-Null
    $grown = (Get-Node $state $id).fontSize
    if (-not ($grown -gt $start)) { $failures += "font inc: $start -> $grown" }
    Invoke-Ctl $state @("font", "dec", "--target", $id) | Out-Null
    Invoke-Ctl $state @("font", "dec", "--target", $id) | Out-Null
    if (-not ((Get-Node $state $id).fontSize -lt $start)) { $failures += "font dec: $start -> $((Get-Node $state $id).fontSize)" }
    Invoke-Ctl $state @("font", "reset", "--target", $id) | Out-Null
    if ((Get-Node $state $id).fontSize -ne $start) { $failures += "font reset: $((Get-Node $state $id).fontSize), not $start" }

    Note "background"
    $png = Join-Path $state "cover.png"
    $bitmap = New-Object System.Drawing.Bitmap 8, 8
    try { $bitmap.Save($png, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
    Invoke-Ctl $state @("session", "background", "color", "#203040", "--target", $id) | Out-Null
    if ("$((Get-Node $state $id).background | ConvertTo-Json -Compress)" -notmatch "203040") { $failures += "background color: tree reads $((Get-Node $state $id).background | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "background", "image", $png, "--fit", "cover", "--target", $id) | Out-Null
    if ("$((Get-Node $state $id).background | ConvertTo-Json -Compress)" -notmatch "cover\.png") { $failures += "background image: tree reads $((Get-Node $state $id).background | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "background", "text", "COVER", "--color", "#ff0000", "--opacity", "0.3", "--target", $id) | Out-Null
    if ("$((Get-Node $state $id).background | ConvertTo-Json -Compress)" -cnotmatch "COVER") { $failures += "background text: tree reads $((Get-Node $state $id).background | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "cover-background" (Get-ShellWindow $Shell)
    Invoke-Ctl $state @("session", "background", "clear", "--target", $id) | Out-Null
    if ((Get-Node $state $id).background) { $failures += "background clear: tree still reads $((Get-Node $state $id).background | ConvertTo-Json -Compress)" }
    $failures + @(Test-CoverAlive $Shell)
}

# msg send, read and ack between two panes, with agtermctl outside them acting for a pane by --as; pick open and cancel
$shellCases["cover-msg-pick"] = {
    param($Shell)
    $state = $Shell.State
    $sender = New-PowerShellSession $state
    $receiver = New-PowerShellSession $state
    if (-not $sender -or -not $receiver -or -not (Wait-Prompt $state $sender) -or -not (Wait-Prompt $state $receiver)) { return @("no sessions at a prompt") }
    $from = Get-CoverPaneId $state $sender
    $to = Get-CoverPaneId $state $receiver
    if (-not $from -or -not $to) { return @("a pane did not report its AGTERM_PANE_ID") }
    $as = "${receiver}:$to"
    $failures = @()

    Note "msg read, then ack"
    $sent = Invoke-Ctl $state @("msg", "send", "cover message", "--to", "${receiver}:left", "--as", "${sender}:$from")
    if (-not $sent.ok) { return @("msg send replied $($sent | ConvertTo-Json -Compress)") }
    $read = Invoke-Ctl $state @("msg", "read", "--as", $as)
    $message = @($read.result.messages) | ? { $_.body -eq "cover message" } | Select-Object -First 1
    if (-not $message) { $failures += "msg read did not return the message: $($read | ConvertTo-Json -Compress -Depth 6)" }
    else {
        $again = Invoke-Ctl $state @("msg", "read", "--as", $as)
        if (-not (@($again.result.messages) | ? { $_.id -eq $message.id })) { $failures += "a read without --ack dropped the message" }
        $acked = Invoke-Ctl $state @("msg", "ack", $message.id, "--as", $as)
        if (-not $acked.ok) { $failures += "msg ack replied $($acked | ConvertTo-Json -Compress)" }
        $after = Invoke-Ctl $state @("msg", "read", "--as", $as)
        if (@($after.result.messages) | ? { $_.id -eq $message.id }) { $failures += "msg ack left the message unread" }
    }

    Note "pick open"
    $pick = Open-Pick $state @("one", "two") @("open", "--prompt", "cover")
    if (-not $pick.id) { $failures += "pick open replied $($pick | ConvertTo-Json -Compress)" }
    else {
        if ((Invoke-Ctl $state @("tree")).result.tree.pickPending -ne $pick.id) { $failures += "pick open: the tree's pickPending is not the pick" }
        Invoke-Ctl $state @("pick", "cancel", $pick.id) | Out-Null
        if (-not (Wait-Until { -not (Invoke-Ctl $state @("tree")).result.tree.pickPending } 5)) { $failures += "pick cancel left the pick pending" }
    }
    $failures + @(Test-CoverAlive $Shell)
}

# zmx screen, kill and prune on a Live launch
$shellCases["cover-zmx"] = {
    param($Shell)
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("no session at a prompt") }
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo cover-zmx-mark`r") | Out-Null
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    $entries = Wait-Until { $e = @(Get-ZmxEntries $state $id); if ($e.Count -ge 2) { $e } } 30
    if (-not $entries) { return @("zmx list shows no daemon for both panes: $(Get-ZmxEntries $state $id | ConvertTo-Json -Compress)") }
    $failures = @()

    Note "screen"
    $left = $entries | ? { $_.pane -eq "left" } | Select-Object -First 1
    $screen = Wait-Until { $s = Invoke-Ctl $state @("zmx", "screen", $left.daemon); if ($s.ok -and "$($s.result.text)" -match "cover-zmx-mark") { $s } } 10
    if (-not $screen) { $failures += "zmx screen $($left.daemon) never showed the typed mark: $(Invoke-Ctl $state @("zmx", "screen", $left.daemon) | ConvertTo-Json -Compress)" }

    Note "kill the split's daemon"
    $killed = Invoke-Ctl $state @("zmx", "kill", "--pane", "right", "--force", "--target", $id)
    if (-not $killed.ok) { $failures += "zmx kill replied $($killed | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { -not (@(Get-ZmxEntries $state $id) | ? { $_.pane -eq "right" }) } 15)) { $failures += "zmx kill: the split's daemon is still listed" }

    Note "prune"
    $pruned = Invoke-Ctl $state @("zmx", "prune")
    if (-not $pruned.ok) { $failures += "zmx prune replied $($pruned | ConvertTo-Json -Compress)" }
    if (-not (@(Get-ZmxEntries $state $id) | ? { $_.pane -eq "left" })) { $failures += "zmx prune ended the live main pane's daemon" }
    $failures + @(Test-CoverAlive $Shell)
}
$shellPreparations["cover-zmx"] = $shellPreparations["restore-live"]
$shellTeardowns["cover-zmx"] = $shellTeardowns["live-reset"]
