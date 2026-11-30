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
    if (-not $pinging -or -not $denied -or -not (Wait-Prompt $state $pinging) -or -not (Wait-Prompt $state $denied)) {
        return $failures + @("the sessions never reached their prompts")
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
