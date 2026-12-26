# Re-run commands: `restore.capture` saves what each pane runs, and the next launch on the same state runs it again unless
# restore-denylist.conf names it. Live sessions: a clean quit saves the same, and a daemon that did not survive runs it again.
# Dot-sourced by shell-cases.ps1 after $shellPreparations, which it fills; uses title-bar-cases.ps1's Get-ShellWindow.

$restoreGitBash = Join-Path $env:ProgramFiles "Git\bin\bash.exe"

$shellPreparations["restore-rerun"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "rerun"}}'
    New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
    Set-Content (Join-Path $state "config\restore-denylist.conf") "# not re-run`ntimeout"
}

$shellPreparations["restore-live"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
}

function Test-Pinging([string]$State, [string]$Id, [int]$Seconds) {
    Wait-Until { (Invoke-Ctl $State @("session", "text", "--target", $Id)).result.text -match "Reply from" } $Seconds
}

$shellCases["restore-rerun"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $mode = (Invoke-Ctl $state @("restore", "mode")).result.restore
    if ($mode.configured -ne "rerun" -or $mode.active -ne "rerun") { $failures += "restore mode reads $($mode | ConvertTo-Json -Compress)" }
    $pinging = New-PowerShellSession $state
    $denied = New-PowerShellSession $state
    $pinned = New-PowerShellSession $state
    if (-not $pinging -or -not $denied -or -not $pinned -or -not (Wait-Prompt $state $pinging) -or -not (Wait-Prompt $state $denied) -or
        -not (Wait-Prompt $state $pinned)) {
        return $failures + @("the sessions never reached their prompts")
    }
    # a pin is written through session.restore, which the release build once crashed on
    $pin = Invoke-Ctl $state @("session", "restore", "ping.exe -n 600 127.0.0.1", "--target", $pinned)
    $node = (Invoke-Ctl $state @("tree")).result.tree.workspaces.sessions | Where-Object { $_.id -eq $pinned }
    if (-not $pin.ok -or $node.restoreCommand -ne "ping.exe -n 600 127.0.0.1") {
        return $failures + @("session restore replied $($pin | ConvertTo-Json -Compress), the tree reads '$($node.restoreCommand)'")
    }
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.1`r", "--target", $pinging) | Out-Null
    Invoke-Ctl $state @("session", "type", "timeout.exe /t 600`r", "--target", $denied) | Out-Null
    $bash = $null
    if (Test-Path $restoreGitBash) {
        $bash = (Invoke-Ctl $state @("session", "new", "--command", "`"$restoreGitBash`" --login -i")).result.id
        if (-not $bash -or -not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $bash)).result.text -match "\$\s*$" } 30)) {
            return $failures + @("the Git Bash session never reached its prompt")
        }
        Invoke-Ctl $state @("session", "type", "ping -n 600 127.0.0.1`r", "--target", $bash) | Out-Null
    } else {
        Note "no Git Bash at $restoreGitBash; its pane is not checked"
    }
    $expected = if ($bash) { 3 } else { 2 }
    if (-not (Test-Pinging $state $pinging 15) -or ($bash -and -not (Test-Pinging $state $bash 15))) {
        return $failures + @("ping never answered in the first launch")
    }
    $capture = Wait-Until { $c = Invoke-Ctl $state @("restore", "capture"); if ($c.ok -and $c.result.count -ge $expected) { $c } } 10
    if (-not $capture) { return $failures + @("restore capture replied $((Invoke-Ctl $state @("restore", "capture")) | ConvertTo-Json -Compress)") }

    Note "relaunch on the same state"
    Stop-Shell $Shell
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ CaseWaits = $true }
    try {
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the relaunched app did not answer") }
        if (-not (Test-Pinging $state $pinging 20)) {
            $failures += "the relaunch did not re-run ping: '$((Invoke-Ctl $state @("session", "text", "--target", $pinging)).result.text)'"
        }
        if (-not (Test-Pinging $state $pinned 20)) {
            $failures += "the relaunch did not run the pinned line: '$((Invoke-Ctl $state @("session", "text", "--target", $pinned)).result.text)'"
        }
        if (-not (Invoke-Ctl $state @("session", "restore", "--clear", "--target", $pinned)).ok) { $failures += "session restore --clear failed" }
        if ($bash -and -not (Test-Pinging $state $bash 20)) {
            $failures += "the relaunch did not re-run ping in Git Bash: '$((Invoke-Ctl $state @("session", "text", "--target", $bash)).result.text)'"
        }
        Save-Snapshot $again "rerun"
        if (-not (Wait-Prompt $state $denied)) { $failures += "the denylisted pane did not come back at a plain prompt" }
        if ((Invoke-Ctl $state @("session", "text", "--target", $denied)).result.text -match "Waiting for") {
            $failures += "the relaunch re-ran a denylisted program"
        }
        if (-not (Invoke-Ctl $state @("restore", "clear")).ok) { $failures += "restore clear failed" }
    } finally {
        Stop-Shell $again
    }
    $failures
}

$shellPreparations["restore-reopen-pin"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "rerun"}}'
}

# upstream d8067a258: a session reopened from Recent Closed runs its pane's `session restore` pin, as a launch does; one
# with no pin comes back at a plain prompt and never replays what it ran
$shellCases["restore-reopen-pin"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $pinned = New-PowerShellSession $state @("--name", "pinned")
    $plain = New-PowerShellSession $state @("--name", "plain")
    if (-not $pinned -or -not $plain -or -not (Wait-Prompt $state $pinned) -or -not (Wait-Prompt $state $plain)) {
        return @("the sessions never reached their prompts")
    }
    $pin = Invoke-Ctl $state @("session", "restore", "ping.exe -n 600 127.0.0.1", "--target", $pinned)
    if (-not $pin.ok) { return @("session restore replied $($pin | ConvertTo-Json -Compress)") }
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.1`r", "--target", $plain) | Out-Null
    if (-not (Test-Pinging $state $plain 15)) { return @("ping never answered in the plain session") }
    if (Test-Pinging $state $pinned 3) { $failures += "the pin ran in the session it was written for" }

    foreach ($id in $pinned, $plain) {
        Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { if (@(Get-SessionNodes $state | % { $_.id }) -notcontains $id) { $true } } 10)) { $failures += "session close left $id open" }
        $open = Invoke-Ctl $state @("recent", "open")
        if (-not $open.ok) { $failures += "recent open failed: $($open.error)"; continue }
        if (-not (Wait-Until { Get-SessionNodes $state | ? { $_.id -eq $id } } 10)) { $failures += "recent open did not bring $id back"; continue }
    }
    if (-not (Test-Pinging $state $pinned 20)) {
        $failures += "the reopened session did not run its pin: '$((Invoke-Ctl $state @("session", "text", "--target", $pinned)).result.text)'"
    }
    if (-not (Wait-Prompt $state $plain)) { $failures += "the reopened plain session did not come back at a prompt" }
    elseif (Test-Pinging $state $plain 5) { $failures += "the reopened plain session replayed its captured ping" }
    $node = (Invoke-Ctl $state @("tree")).result.tree.workspaces.sessions | Where-Object { $_.id -eq $pinned }
    if ($node.restoreCommand -ne "ping.exe -n 600 127.0.0.1") { $failures += "the reopened session lost its pin: '$($node.restoreCommand)'" }
    Save-Snapshot $Shell "reopened"
    $failures
}

$shellCases["restore-live"] = {
    param($Shell)
    $state = $Shell.State
    if ((Invoke-Ctl $state @("restore", "mode")).result.restore.active -ne "live") { return @("this launch is not Live: no zmx staged") }
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.1`r", "--target", $id) | Out-Null
    if (-not (Test-Pinging $state $id 15)) { return @("ping never answered in the first launch") }
    $leader = (Wait-Until { Get-ZmxEntry $state $id | ? { $_.leaderPID } } 15).leaderPID
    if (-not $leader) { return @("zmx list shows no shell for the session's daemon") }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint

    Note "quit cleanly: a Live pane keeps running, so nothing asks"
    [AgtermWin32]::PostMessageW($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE
    if (-not $Shell.Process.WaitForExit(15000)) { return @("the app did not quit on WM_CLOSE") }
    $failures = @()
    $saved = Get-Content (Join-Path $state "windows\*.json") -Raw
    if ($saved -notmatch "ping") { $failures += "the clean quit saved no foreground command" }

    Note "end the daemon's shell, so the relaunch finds no daemon to attach to"
    & taskkill.exe /PID $leader /T /F 2>&1 | Out-Null
    if (-not (Wait-Until { -not (Get-ZmxEntry $state $id) } 15)) { $failures += "the daemon outlived its shell" }
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ CaseWaits = $true }
    try {
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the relaunched app did not answer") }
        if (-not (Test-Pinging $state $id 20)) {
            $failures += "the new daemon did not re-run ping: '$((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)'"
        }
        Save-Snapshot $again "live-rerun"
    } finally {
        Stop-Shell $again
    }
    $failures
}

$shellTeardowns["restore-live"] = $shellTeardowns["live-reset"]

# Re-run commands with no clean quit and no `restore capture`: the window's own autosave (every 5 minutes, 3 s here)
# records what each pane runs, so a killed app brings it back; a pane whose folder was deleted comes back at a prompt.
$shellPreparations["restore-autosave"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "rerun"}}'
}
$shellLaunches["restore-autosave"] = @{ Environment = { param($state) @{ AGTERM_WIN_FOREGROUND_AUTOSAVE_SECONDS = "3" } } }

$shellCases["restore-autosave"] = {
    param($Shell)
    $state = $Shell.State
    $gone = Join-Path $Shell.Dir "gone-folder"
    New-Item -ItemType Directory -Force $gone | Out-Null
    $kept = New-PowerShellSession $state
    $moved = New-PowerShellSession $state @("--cwd", $gone)
    if (-not $kept -or -not $moved -or -not (Wait-Prompt $state $kept) -or -not (Wait-Prompt $state $moved)) {
        return @("the sessions never reached their prompts")
    }
    Invoke-Ctl $state @("session", "type", "ping.exe -n 600 127.0.0.1`r", "--target", $kept) | Out-Null
    Invoke-Ctl $state @("session", "type", "ping.exe -n 601 127.0.0.1`r", "--target", $moved) | Out-Null
    if (-not (Test-Pinging $state $kept 15) -or -not (Test-Pinging $state $moved 15)) { return @("ping never answered in the first launch") }
    # recipes and the skill read what a pane runs from `tree`, which reports the last sample of at most a few seconds ago
    $running = Wait-Until { $node = Get-Node $state $kept; if (($node.foreground -join " ") -match "ping.*600") { $node } } 10
    if (-not $running) { return @("tree never reported the running ping: foreground '$((Get-Node $state $kept).foreground -join " ")'") }

    Note "wait for the autosave to write both pings, with no restore capture and no quit"
    $saved = Wait-Until { $text = Get-Content (Join-Path $state "windows\*.json") -Raw; if ($text -match "(?s)-n.{0,40}600" -and $text -match "(?s)-n.{0,40}601") { $text } } 20
    if (-not $saved) { return @("the autosave never saved the running pings: $(Get-Content (Join-Path $state "windows\*.json") -Raw)") }

    Note "kill the app, delete one pane's folder, relaunch"
    Stop-Shell $Shell
    # A killed app leaves its panes' processes behind: the ping running in the folder, and the shell that started it,
    # hold it open, so stop them before deleting it, as a reboot would.
    Get-CimInstance Win32_Process -Filter "Name = 'PING.EXE'" | Where-Object { $_.CommandLine -match "-n 60[01] 127" } | ForEach-Object {
        Stop-Process -Id $_.ParentProcessId -Force -ErrorAction SilentlyContinue
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if (-not (Wait-Until { Remove-Item -Recurse -Force $gone -ErrorAction SilentlyContinue; -not (Test-Path $gone) } 15)) {
        return @("the deleted pane's folder stayed in use after the app was killed")
    }
    $failures = @()
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null (@{ CaseWaits = $true } + $shellLaunches["restore-autosave"])
    try {
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return @("the relaunched app did not answer") }
        if (-not (Test-Pinging $state $kept 20)) {
            $failures += "the relaunch did not re-run the autosaved ping: '$((Invoke-Ctl $state @("session", "text", "--target", $kept)).result.text)'"
        }
        Start-Sleep -Seconds 3
        if ((Invoke-Ctl $state @("session", "text", "--target", $moved)).result.text -match "Reply from|Pinging") {
            $failures += "the relaunch re-ran a command whose folder is gone"
        }
        Save-Snapshot $again "autosave-rerun"
    } finally {
        Stop-Shell $again
    }
    $failures
}
