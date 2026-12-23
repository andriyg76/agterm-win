# Live sessions end to end (#115): a relaunch reattaches each pane's daemon, the launch reap ends only what no saved
# pane claims, a window saved before pane identities gets them, an undoable close keeps its daemon, and
# `agtermctl clipboard set` reaches the clipboard from a Live pane. Dot-sourced by shell-cases.ps1 after restore-cases.ps1
# and live-reset-cases.ps1, whose preparation, Test-Pinging and teardown it uses, and after panes-cases.ps1 and
# sidebar-menu-cases.ps1 (Get-PaneText, Read-Clipboard).

# Get-Daemons names the daemons zmx lists in the app's socket directory, read without the app.
function Get-Daemons($Endpoint) {
    $env:ZMX_DIR = $Endpoint.socketDirectory
    try { @(& $Endpoint.executable list 2>$null | % { if ($_ -match 'name=([^\t]+)') { $Matches[1] } }) } finally { Remove-Item Env:ZMX_DIR }
}

function Get-ZmxEntries([string]$State, [string]$Id) {
    @((Invoke-Ctl $State @("zmx", "list")).result.zmx.entries | ? { $_.sessionID -eq $Id })
}

# Get-PaneLeaders maps a session's panes to their daemon's shell pid, once every pane has one.
function Get-PaneLeaders([string]$State, [string]$Id) {
    $leaders = @{}
    foreach ($entry in (Get-ZmxEntries $State $Id | ? { $_.leaderPID })) { $leaders[$entry.pane] = $entry.leaderPID }
    $leaders
}

# Start-LiveCase checks the launch is Live and records the zmx endpoint the teardown ends daemons through.
function Start-LiveCase($Shell) {
    if ((Invoke-Ctl $Shell.State @("restore", "mode")).result.restore.active -ne "live") { return "this launch is not Live: no zmx staged" }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $Shell.State @("zmx", "list")).result.zmx.endpoint
    if (-not $Shell.ZmxEndpoint) { return "zmx list reports no endpoint" }
}

function New-ReadySession([string]$State) {
    $id = New-PowerShellSession $State
    if ($id -and (Wait-Prompt $State $id)) { $id }
}

# Stop-Cleanly quits through WM_CLOSE, which leaves every Live daemon running.
function Stop-Cleanly($Shell) {
    $window = Get-ShellWindow $Shell
    if (-not $window) { return $false }
    [AgtermWin32]::PostMessageW($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE
    $Shell.Process.WaitForExit(15000)
}

# Start-Again relaunches the case's window on the same state directory; the caller stops it.
function Start-Again($Shell) {
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ CaseWaits = $true }
    if (Wait-Until { (Invoke-Ctl $Shell.State @("tree")).ok } 30) { return $again }
    Stop-Shell $again
}

# Edit-WindowFile rewrites the saved window through `$Edit`, which takes and changes the parsed file.
function Edit-WindowFile([string]$State, [scriptblock]$Edit) {
    $file = Get-ChildItem (Join-Path $State "windows") -Filter *.json | Select-Object -First 1
    $saved = Get-Content $file.FullName -Raw | ConvertFrom-Json
    & $Edit $saved
    [IO.File]::WriteAllText($file.FullName, ($saved | ConvertTo-Json -Depth 100))
}

$shellPreparations["live-reattach"] = $shellPreparations["restore-live"]
$shellPreparations["live-reap"] = $shellPreparations["restore-live"]
$shellPreparations["live-legacy-window"] = $shellPreparations["restore-live"]
$shellPreparations["live-undo-close"] = $shellPreparations["restore-live"]
$shellPreparations["live-clipboard-set"] = $shellPreparations["restore-live"]
$shellPreparations["live-restart-new"] = $shellPreparations["restore-live"]
$shellPreparations["live-restore-completion"] = $shellPreparations["restore-live"]
$shellPreparations["live-soft-wrap"] = $shellPreparations["restore-live"]
foreach ($name in @("live-soft-wrap", "live-reattach", "live-reap", "live-legacy-window", "live-undo-close", "live-clipboard-set", "live-restart-new", "live-restore-completion")) {
    $shellTeardowns[$name] = $shellTeardowns["live-reset"]
}
$shellCaseLimits["live-reap"] = 300
$shellCaseLimits["live-restart-new"] = 300
$shellCaseLimits["live-restore-completion"] = 300

# Get-WrapRows counts the screen rows a line printed between `$Start` and `$End` takes in a pane, 0 when it is not there.
function Get-WrapRows([string]$State, [string]$Id, [string]$Start, [string]$End) {
    $rows = @((Get-PaneText $State $Id "left") -split "`r?`n")
    $first = [array]::FindLastIndex($rows, [Predicate[string]] { param($r) $r.Contains($Start) })
    if ($first -lt 0) { return 0 }
    for ($i = $first; $i -lt $rows.Count; $i++) { if ($rows[$i].Contains($End)) { return $i - $first + 1 } }
    0
}

# a soft-wrapped line comes back whole when the pane is reattached (zmx-win 1.0.1.7, upstream #1334): copying it gives the
# URL in one piece, where a replay of one line per row breaks it at each row. Widening the pane cannot tell them apart
# on Windows, since ConPTY repaints the screen at the new width.
$shellCases["live-soft-wrap"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $windowID = (Invoke-Ctl $state @("window", "list")).result.windows[0].id
    Invoke-Ctl $state @("window", "resize", $windowID, "--width", "1000", "--height", "560") | Out-Null
    $id = New-ReadySession $state
    if (-not $id) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "PS " } 30)) { return @("the split never reached its prompt") }
    $url = "https://example.com/" + ("a" * 200) + "/end"
    # built from pieces so the typed command does not hold the URL whole
    Invoke-Ctl $state @("session", "type", "'https://exa' + 'mple.com/' + ('a' * 200) + '/e' + 'nd'`r", "--target", $id, "--pane", "left") | Out-Null
    if (-not (Wait-Until { (Get-WrapRows $state $id "https://example.com/" "/end") -gt 2 } 15)) {
        return @("the long line never wrapped in the narrow pane: $(Get-PaneText $state $id 'left')")
    }
    Invoke-Ctl $state @("session", "focus", "left", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "select-all", "--target", $id) | Out-Null
    $before = (Invoke-Ctl $state @("session", "copy", "--target", $id)).result.text
    if (-not $before -or -not $before.Contains($url)) { return @("before the relaunch the copied text does not hold the URL whole: $before") }
    Save-Snapshot $Shell "live-soft-wrap-before"

    Note "quit cleanly, relaunch on the same state, copy the reattached line"
    if (-not (Stop-Cleanly $Shell)) { return @("the app did not quit on WM_CLOSE") }
    $again = Start-Again $Shell
    if (-not $again) { return @("the relaunched app did not answer") }
    $failures = @()
    try {
        if (-not (Wait-Until { (Get-WrapRows $state $id "https://example.com/" "/end") -gt 2 } 20)) {
            return @("the reattached pane does not show the long line wrapped: $(Get-PaneText $state $id 'left')")
        }
        Invoke-Ctl $state @("session", "focus", "left", "--target", $id) | Out-Null
        Invoke-Ctl $state @("session", "select-all", "--target", $id) | Out-Null
        $after = (Invoke-Ctl $state @("session", "copy", "--target", $id)).result.text
        Save-Snapshot $again "live-soft-wrap-after"
        if (-not $after -or -not $after.Contains($url)) { $failures += "after the relaunch the copied text breaks the URL: $after" }
    } finally {
        Stop-Shell $again
    }
    $failures
}

$shellCases["live-reattach"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $id = New-ReadySession $state
    if (-not $id) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "PS " } 30)) { return @("the split never reached its prompt") }
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.1`r", "--target", $id, "--pane", "left") | Out-Null
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.2`r", "--target", $id, "--pane", "right") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "Reply from 127.0.0.2" } 15)) { return @("the split's ping never answered") }
    $before = Wait-Until { $l = Get-PaneLeaders $state $id; if ($l.Count -eq 2) { $l } } 15
    if (-not $before) { return @("zmx list does not show both panes' daemons with a shell: $(Get-ZmxEntries $state $id | ConvertTo-Json -Compress)") }

    Note "quit cleanly and relaunch on the same state"
    if (-not (Stop-Cleanly $Shell)) { return @("the app did not quit on WM_CLOSE") }
    $again = Start-Again $Shell
    if (-not $again) { return @("the relaunched app did not answer") }
    $failures = @()
    try {
        $after = Wait-Until { $l = Get-PaneLeaders $state $id; if ($l.Count -eq 2) { $l } } 15
        foreach ($pane in @("left", "right")) {
            if (-not $after -or $after[$pane] -ne $before[$pane]) {
                $failures += "the $pane pane's daemon shell changed across the relaunch: $($before[$pane]), then $(if ($after) { $after[$pane] })"
            }
        }
        if (-not (Wait-Until { (Get-PaneText $state $id "left") -match "Reply from 127.0.0.1" } 20)) { $failures += "the main pane lost its ping after the relaunch" }
        if (-not (Wait-Until { (Get-PaneText $state $id "right") -match "Reply from 127.0.0.2" } 20)) { $failures += "the split lost its ping after the relaunch" }
        if (-not (Get-Node $state $id).backedByZmx) { $failures += "the relaunched session is not backed by zmx" }
        Save-Snapshot $again "live-reattach"

        Note "closing the split ends its daemon, closing the session ends the other"
        $daemons = @(Get-ZmxEntries $state $id | % { $_.daemon })
        Invoke-Ctl $state @("session", "split", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { $l = Get-PaneLeaders $state $id; $l.ContainsKey("left") -and -not $l.ContainsKey("right") } 20)) {
            $failures += "after split close zmx list reads $(Get-ZmxEntries $state $id | ConvertTo-Json -Compress)"
        }
        Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-Daemons $Shell.ZmxEndpoint | ? { $daemons -contains $_ }) } 20)) {
            $failures += "a daemon outlived its closed session: $((Get-Daemons $Shell.ZmxEndpoint) -join ', ')"
        }
    } finally {
        Stop-Shell $again
    }
    $failures
}

$shellCases["live-reap"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $kept = New-ReadySession $state
    $dropped = New-ReadySession $state
    if (-not $kept -or -not $dropped) { return @("the sessions never reached their prompts") }
    $keptDaemon = (Get-ZmxEntries $state $kept | Select-Object -First 1).daemon
    $droppedDaemon = (Get-ZmxEntries $state $dropped | Select-Object -First 1).daemon
    if (-not $keptDaemon -or -not $droppedDaemon) { return @("zmx list does not name both sessions' daemons") }
    if (-not (Stop-Cleanly $Shell)) { return @("the app did not quit on WM_CLOSE") }
    $failures = @()
    $left = Get-Daemons $Shell.ZmxEndpoint
    if (-not ($left -contains $keptDaemon -and $left -contains $droppedDaemon)) { return @("after the quit zmx list reads '$($left -join ', ')'") }

    Note "a Live launch ends the daemon no saved pane claims and keeps the claimed one"
    Edit-WindowFile $state { param($saved) foreach ($workspace in $saved.workspaces) { $workspace.sessions = @($workspace.sessions | ? { $_.id -ne $dropped }) } }
    $again = Start-Again $Shell
    if (-not $again) { return @("the first relaunch did not answer") }
    try {
        if (-not (Wait-Until { -not ((Get-Daemons $Shell.ZmxEndpoint) -contains $droppedDaemon) } 20)) { $failures += "the Live launch kept the unclaimed daemon" }
        if (-not ((Get-Daemons $Shell.ZmxEndpoint) -contains $keptDaemon)) { $failures += "the Live launch ended the claimed daemon" }
        if (-not (Stop-Cleanly $again)) { return $failures + @("the first relaunch did not quit on WM_CLOSE") }
    } finally { Stop-Shell $again }

    Note "an unreadable window file gives no inventory, so a Live launch ends nothing"
    $file = Get-ChildItem (Join-Path $state "windows") -Filter *.json | Select-Object -First 1
    [IO.File]::WriteAllText($file.FullName, '{"workspaces": [')
    $again = Start-Again $Shell
    if (-not $again) { return $failures + @("the relaunch on an unreadable window did not answer") }
    try {
        Start-Sleep -Seconds 5
        if (-not ((Get-Daemons $Shell.ZmxEndpoint) -contains $keptDaemon)) { $failures += "a Live launch with no inventory ended a daemon" }
        if (-not (Stop-Cleanly $again)) { return $failures + @("the relaunch on an unreadable window did not quit on WM_CLOSE") }
    } finally { Stop-Shell $again }

    Note "a Fresh shells launch ends every detached daemon"
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "none"}}'
    $again = Start-Again $Shell
    if (-not $again) { return $failures + @("the Fresh shells relaunch did not answer") }
    try {
        if (-not (Wait-Until { (Get-Daemons $Shell.ZmxEndpoint).Count -eq 0 } 20)) {
            $failures += "the Fresh shells launch left daemons: $((Get-Daemons $Shell.ZmxEndpoint) -join ', ')"
        }
    } finally { Stop-Shell $again }
    $failures
}

$shellCases["live-legacy-window"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $id = New-ReadySession $state
    if (-not $id) { return @("the session never reached its prompt") }
    $daemon = (Get-ZmxEntries $state $id | Select-Object -First 1).daemon
    if (-not (Stop-Cleanly $Shell)) { return @("the app did not quit on WM_CLOSE") }

    Note "a window saved before pane identities, with no daemon left"
    $env:ZMX_DIR = $Shell.ZmxEndpoint.socketDirectory
    try { & $Shell.ZmxEndpoint.executable kill $daemon --force 2>&1 | Out-Null } finally { Remove-Item Env:ZMX_DIR }
    Edit-WindowFile $state {
        param($saved)
        foreach ($session in ($saved.workspaces | % { $_.sessions })) {
            foreach ($key in @("paneIdentity", "splitPaneIdentity")) { $session.PSObject.Properties.Remove($key) }
        }
    }
    $file = (Get-ChildItem (Join-Path $state "windows") -Filter *.json | Select-Object -First 1).FullName
    if ((Get-Content $file -Raw) -match "paneIdentity") { return @("the window file still names a pane identity") }
    $again = Start-Again $Shell
    if (-not $again) { return @("the relaunched app did not answer") }
    $failures = @()
    try {
        if (-not (Wait-Until { (Get-Content $file -Raw) -match '"paneIdentity"' } 15)) { $failures += "the launch did not save the pane identities it gave" }
        if (-not (Wait-Until { (Get-PaneLeaders $state $id).ContainsKey("left") } 20)) { $failures += "the restored session has no daemon with a shell" }
        if (-not (Get-Node $state $id).backedByZmx) { $failures += "the restored session is not backed by zmx" }
        if ((Get-ZmxEntries $state $id | Select-Object -First 1).daemon -eq $daemon) { $failures += "the restored session reused the identity the file lost" }
    } finally { Stop-Shell $again }
    $failures
}

$shellCases["live-undo-close"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $id = New-ReadySession $state
    if (-not $id) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.1`r", "--target", $id) | Out-Null
    if (-not (Test-Pinging $state $id 15)) { return @("ping never answered") }
    $entry = Wait-Until { Get-ZmxEntries $state $id | ? { $_.leaderPID } | Select-Object -First 1 } 15
    if (-not $entry) { return @("zmx list shows no shell for the session's daemon") }
    $failures = @()

    Note "an undoable close keeps the daemon, claimed as pending close"
    $closed = Invoke-Ctl $state @("session", "close", "--target", $id, "--undoable")
    if (-not $closed.result.undoID) { return @("the undoable close replied $($closed | ConvertTo-Json -Compress)") }
    $row = (Invoke-Ctl $state @("zmx", "list")).result.zmx.entries | ? { $_.daemon -eq $entry.daemon } | Select-Object -First 1
    if ($row.state -ne "pendingClose") { $failures += "during the grace zmx list reads the daemon as $($row | ConvertTo-Json -Compress)" }
    $undone = Invoke-Ctl $state @("session", "undo", "--target", $closed.result.undoID)
    if (-not $undone.ok) { return $failures + @("session undo replied $($undone | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { Get-Node $state $id } 10)) { return $failures + @("the undone session did not come back") }
    $back = Get-ZmxEntries $state $id | Select-Object -First 1
    if ($back.leaderPID -ne $entry.leaderPID -or $back.state -ne "claimed") { $failures += "after undo zmx list reads $($back | ConvertTo-Json -Compress)" }
    if (-not (Test-Pinging $state $id 10)) { $failures += "the undone session lost its ping" }

    Note "past the grace the daemon ends"
    $closed = Invoke-Ctl $state @("session", "close", "--target", $id, "--undoable")
    if (-not (Wait-Until { -not ((Get-Daemons $Shell.ZmxEndpoint) -contains $entry.daemon) } 20)) { $failures += "the daemon outlived the grace" }
    $failures
}

$shellCases["live-clipboard-set"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $id = New-ReadySession $state
    if (-not $id) { return @("the session never reached its prompt") }
    Set-Clipboard -Value "before"
    Invoke-Ctl $state @("session", "type", "--target", $id, "& '$ctl' clipboard set live-clip-115; `"exit=`$LASTEXITCODE`"`r") | Out-Null
    $failures = @()
    if (-not (Wait-Until { (Get-PaneText $state $id "left") -match "exit=\d" } 15)) { return @("clipboard set never finished: '$(Get-PaneText $state $id "left")'") }
    if ((Get-PaneText $state $id "left") -notmatch "exit=0") { $failures += "clipboard set failed: '$(Get-PaneText $state $id "left")'" }
    if (-not (Wait-Until { (Read-Clipboard) -eq "live-clip-115" } 10)) { $failures += "the clipboard reads '$(Read-Clipboard)', not 'live-clip-115'" }
    $failures
}

# upstream #1286: a restart sent right after `session new`, before the pane's first attach, runs its line in the new
# shell (#798). The default shell, as a shell given options cannot take a line at all.
$shellCases["live-restart-new"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $failures = @()
    foreach ($try in 1..6) {
        $made = Invoke-Ctl $state @("session", "new", "--name", "restart-new-$try")
        if (-not $made.ok) { $failures += "session new $try replied $($made | ConvertTo-Json -Compress)"; continue }
        $id = $made.result.id
        $restart = Invoke-Ctl $state @("session", "restart", "--command", "echo restart-mark-$try", "--pane", "left", "--target", $id)
        $mark = Wait-Until { $t = Get-PaneText $state $id "left"; if ($t -match "(?m)^restart-mark-$try") { $t } } 15
        Note "try ${try}: restart ok=$($restart.ok) error=$($restart.error) newPid=$($restart.result.restart.newPid) mark=$([bool]$mark)"
        if (-not $restart.ok) {
            $failures += "try ${try}: the restart was refused: $($restart.error)"
        } elseif (-not $mark) {
            $failures += "try ${try}: the restart reported success but the pane never ran its line: $(Get-PaneText $state $id "left")"
        }
        Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    }
    $failures
}

# upstream #1290: a completion nobody cleared comes back after a relaunch while the pane's daemon still runs the same
# shell, and is dropped once that daemon is gone (#800).
$shellCases["live-restore-completion"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $id = New-ReadySession $state
    if (-not $id) { return @("the session never reached its prompt") }
    if (-not (Wait-Until { (Get-PaneLeaders $state $id).ContainsKey("left") } 15)) {
        return @("zmx list shows no shell for the pane's daemon: $(Get-ZmxEntries $state $id | ConvertTo-Json -Compress)")
    }
    Invoke-Ctl $state @("session", "status", "completed", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).status -eq "completed" } 5)) { return @("the session never showed completed") }

    Note "quit cleanly and relaunch: the daemon still runs, so the completion stays"
    if (-not (Stop-Cleanly $Shell)) { return @("the app did not quit on WM_CLOSE") }
    $again = Start-Again $Shell
    if (-not $again) { return @("the relaunched app did not answer") }
    $failures = @()
    try {
        if (-not (Wait-Until { (Get-Node $state $id).status -eq "completed" } 15)) {
            $failures += "the completion did not survive the relaunch: status '$((Get-Node $state $id).status)'"
        }
        Save-Snapshot $again "live-restore-completion"
        $daemons = @(Get-ZmxEntries $state $id | % { $_.daemon })
    } finally {
        # a clean quit saves the window as the third launch reads it
        Stop-Cleanly $again | Out-Null
        Stop-Shell $again
    }
    if ($failures) { return $failures }

    Note "end the pane's daemon while the app is closed: the next launch drops the completion"
    $env:ZMX_DIR = $Shell.ZmxEndpoint.socketDirectory
    try { foreach ($name in $daemons) { & $Shell.ZmxEndpoint.executable kill $name --force 2>&1 | % { Note "  kill ${name}: $_" } } } finally { Remove-Item Env:ZMX_DIR }
    if (-not (Wait-Until { -not (Get-Daemons $Shell.ZmxEndpoint | ? { $daemons -contains $_ }) } 15)) { return @("zmx kill left the daemon running") }
    $third = Start-Again $Shell
    if (-not $third) { return @("the third launch did not answer") }
    try {
        Start-Sleep -Seconds 3
        $status = (Get-Node $state $id).status
        if ($status -eq "completed") { $failures += "a completion whose daemon was gone came back" }
    } finally {
        Stop-Shell $third
    }
    $failures
}
