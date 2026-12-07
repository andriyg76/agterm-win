# OSC 9;4 progress (#400): a pane's report reads back as the session's `progress`, emits `progress` events and draws a bar
# under the session's name; ghostty.conf's `progress-style = false` clears it and drops later reports, and Settings >
# Interface's Session progress hides only the bar. Dot-sourced by shell-cases.ps1.

# Send-Progress prints an OSC 9;4 report from session `$Id`'s PowerShell: `$Report` is what follows `9;4;`.
function Send-Progress([string]$State, [string]$Id, [string]$Report) {
    Invoke-Ctl $State @("session", "type", "--target", $Id, ('[Console]::Write("$([char]27)]9;4;' + $Report + '$([char]7)")' + "`r")) | Out-Null
}

# Get-Progress is session `$Id`'s `progress` read-back as "pane:state:percent" lines, empty when it reports none.
function Get-Progress([string]$State, [string]$Id) {
    @((Get-Node $State $Id).progress | Where-Object { $_ } | ForEach-Object { "$($_.pane):$($_.state):$($_.percent)" }) -join ","
}

$shellCases["progress-osc"] = {
    param($Shell)
    $state = $Shell.State
    $idle = New-PowerShellSession $state
    $id = New-PowerShellSession $state
    if (-not $idle -or -not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the shell never reached its prompt") }
    $failures = @()
    $out = Join-Path $Shell.Dir "progress-events.jsonl"
    $env:AGTERM_STATE_DIR = $state
    try {
        $stream = Start-Process -FilePath $ctl -ArgumentList @("events", "--kind", "progress", "--json") -NoNewWindow -PassThru `
            -RedirectStandardOutput $out
    } finally { Remove-Item Env:AGTERM_STATE_DIR }
    Start-Sleep -Seconds 1

    Note "a percent report reads back, emits started and draws the bar"
    Send-Progress $state $id "1;42"
    $read = Wait-Until { $p = Get-Progress $state $id; if ($p) { $p } } 10
    if ($read -ne "left:set:42") { $failures += "after 9;4;1;42 progress reads '$read', not left:set:42" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "progress-percent"

    Note "an error, a pause and an indeterminate report each read back"
    foreach ($step in @(@("2;70", "left:error:70", "progress-error"), @("4;55", "left:pause:55", "progress-pause"), @("3", "left:indeterminate:", "progress-indeterminate"))) {
        Send-Progress $state $id $step[0]
        $read = Wait-Until { $p = Get-Progress $state $id; if ($p -eq $step[1]) { $p } } 10
        if (-not $read) { $failures += "after 9;4;$($step[0]) progress reads '$(Get-Progress $state $id)', not $($step[1])" }
        Start-Sleep -Milliseconds 300
        Save-Snapshot $Shell $step[2]
    }

    Note "a remove report clears it"
    Send-Progress $state $id "0"
    if (-not (Wait-Until { -not (Get-Progress $state $id) } 10)) { $failures += "after 9;4;0 progress still reads '$(Get-Progress $state $id)'" }
    Save-Snapshot $Shell "progress-cleared"

    $events = Wait-Until { if (Test-Path $out) { $t = Get-Content $out -Raw; if ($t -match '"cleared"') { $t } } } 10
    foreach ($transition in @("started", "error", "paused", "resumed", "cleared")) {
        if ("$events" -notmatch "`"$transition`"") { $failures += "the progress events lack '$transition': $events" }
    }
    Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue

    Note "progress-style = false clears a shown report and drops later ones"
    Send-Progress $state $id "1;30"
    if (-not (Wait-Until { (Get-Progress $state $id) -eq "left:set:30" } 10)) { $failures += "9;4;1;30 never read back: '$(Get-Progress $state $id)'" }
    New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
    Set-Content (Join-Path $state "config\ghostty.conf") "progress-style = false"
    $reload = Invoke-Ctl $state @("config", "reload")
    if (-not $reload.ok -or $reload.result.count -ne 0) { $failures += "config reload replied $($reload | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Progress $state $id) } 5)) { $failures += "progress-style = false left '$(Get-Progress $state $id)'" }
    Send-Progress $state $id "1;60"
    Start-Sleep -Seconds 2
    if (Get-Progress $state $id) { $failures += "with progress-style = false a report still reads '$(Get-Progress $state $id)'" }
    $failures
}

$shellPreparations["progress-hidden"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"interface": {"hiddenInterfaceElements": ["sessionProgress"]}}'
}

# Settings > Interface's Session progress off hides the bar and leaves the read-back
$shellCases["progress-hidden"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the shell never reached its prompt") }
    Send-Progress $state $id "1;80"
    $read = Wait-Until { $p = Get-Progress $state $id; if ($p) { $p } } 10
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "progress-hidden"
    if ($read -ne "left:set:80") { @("with the bar hidden progress reads '$read', not left:set:80") }
}
