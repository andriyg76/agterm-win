# Re-run commands: `restore.capture` saves what each pane runs, and the next launch on the same state runs it again unless
# restore-denylist.conf names it. Dot-sourced by shell-cases.ps1 after $shellPreparations, which it fills.

$shellPreparations["restore-rerun"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "rerun"}}'
    New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
    Set-Content (Join-Path $state "config\restore-denylist.conf") "# not re-run`ntimeout"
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
    if (-not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $pinging)).result.text -match "Reply from" } 15)) {
        return $failures + @("ping never answered in the first launch")
    }
    $capture = Wait-Until { $c = Invoke-Ctl $state @("restore", "capture"); if ($c.ok -and $c.result.count -ge 2) { $c } } 10
    if (-not $capture) { return $failures + @("restore capture replied $((Invoke-Ctl $state @("restore", "capture")) | ConvertTo-Json -Compress)") }

    Note "relaunch on the same state"
    Stop-Shell $Shell
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ CaseWaits = $true }
    try {
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the relaunched app did not answer") }
        if (-not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $pinging)).result.text -match "Reply from" } 20)) {
            $failures += "the relaunch did not re-run ping: '$((Invoke-Ctl $state @("session", "text", "--target", $pinging)).result.text)'"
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
