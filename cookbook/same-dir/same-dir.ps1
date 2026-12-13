# same-dir.ps1 - sync the working directory of the active pane into the opposite split pane.
#
# takes no arguments: it runs as a keymap custom command, and the runner exports the session, window,
# pane and socket as $env:AGT_* variables and starts the process in the session's directory.

$ErrorActionPreference = 'Stop'
$AgtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false

# carry the socket when the session names one, so the recipe also works in a second instance
function Invoke-Agt {
    if ($env:AGT_SOCKET) {
        & $AgtermCtl @args --socket $env:AGT_SOCKET
    } else {
        & $AgtermCtl @args
    }
}

# a keybinding runs with stdout and stderr discarded, so anything the reader must see is a banner
function Show-Failure([string]$Message) {
    try { Invoke-Agt notify $Message --title 'Same Directory' *> $null } catch { $null = $_ }
    exit 1
}

try {
    $tree = Invoke-Agt tree --json | Out-String | ConvertFrom-Json
} catch {
    Show-Failure 'failed to read session tree'
}
if ($LASTEXITCODE -ne 0 -or $null -eq $tree) { Show-Failure 'failed to read session tree' }

$session = $null
foreach ($ws in $tree.result.tree.workspaces) {
    foreach ($s in $ws.sessions) {
        if ($s.active -and $null -eq $session) { $session = $s }
    }
}
if ($null -eq $session) { Show-Failure 'no active session' }

# .split is "currently shown", not "has a split": session split off hides the pane while
# keeping its shell alive, so a hidden split still has a surface that may be running a TUI.
$busy = ''
$needShow = $false
if ($session.split -eq $false) {
    $pane = 'right'
    if ($null -ne $session.splitForeground) { $busy = @($session.splitForeground)[0] } else { $needShow = $true }
} elseif ($session.splitFocused -eq $true) {
    $pane = 'left'
    if ($null -ne $session.foreground) { $busy = @($session.foreground)[0] }
} else {
    $pane = 'right'
    if ($null -ne $session.splitForeground) { $busy = @($session.splitForeground)[0] }
}

if ($busy) { Show-Failure "Target pane is busy running $busy" }

$cwd = if ($env:AGT_SESSION_PWD) { $env:AGT_SESSION_PWD } else { $PWD.Path }
$target = if ($env:AGT_SESSION_ID) { $env:AGT_SESSION_ID } else { 'active' }

# show the split if it is hidden or does not exist yet
if ($needShow) {
    Invoke-Agt session split on --target $target | Out-Null
}

# single quotes with doubled ' read the same in PowerShell; CR is the Enter key in a Windows pty
$text = "cd '" + $cwd.Replace("'", "''") + "'`r"

# the split surface is created lazily after session split on, and session type --pane right fails
# fast until it is realized, so retry a few times to let the layout pass complete
$ErrorActionPreference = 'Continue'
$tries = 0
while ($tries -lt 10) {
    Invoke-Agt session type $text --target $target --pane $pane *> $null
    if ($LASTEXITCODE -eq 0) { exit 0 }
    Start-Sleep -Milliseconds 100
    $tries++
}

Show-Failure "could not type into the $pane pane after $tries attempts"
