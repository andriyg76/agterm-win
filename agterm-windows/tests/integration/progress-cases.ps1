# OSC 9;4 progress (#400): a pane's report reads back as the session's `progress`, emits `progress` events and draws a bar
# under the session's name; ghostty.conf's `progress-style = false` clears it and drops later reports, and Settings >
# Interface's Session progress hides only the bar. A program overlay's report counts for the session it covers (#401).
# `agtermctl session progress` writes the same bar (#402). Dot-sourced by shell-cases.ps1.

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

# Get-OverlayProgressCommand is a program overlay's command line that prints an OSC 9;4 report, then keeps running
# unless `$Exit`; it holds no double quote, which agtermctl's argument would have to carry through PowerShell 5.1.
function Get-OverlayProgressCommand([string]$Report, [switch]$Exit) {
    "powershell -NoProfile -Command [Console]::Write([char]27+']9;4;$Report'+[char]7)" + $(if ($Exit) { "" } else { ";Start-Sleep 60" })
}

# a program overlay reports under its own `overlay` slot and its report is the row's while it is on top; closing it or
# its held exit clears it, and a silent overlay on top shows no bar while the pane beneath still reports
$shellCases["progress-overlay"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the shell never reached its prompt") }
    $failures = @()
    $out = Join-Path $Shell.Dir "overlay-progress-events.jsonl"
    $env:AGTERM_STATE_DIR = $state
    try {
        $stream = Start-Process -FilePath $ctl -ArgumentList @("events", "--kind", "progress", "--json") -NoNewWindow -PassThru `
            -RedirectStandardOutput $out
    } finally { Remove-Item Env:AGTERM_STATE_DIR }
    Start-Sleep -Seconds 1

    Note "the pane reports beneath"
    Send-Progress $state $id "1;20"
    if (-not (Wait-Until { (Get-Progress $state $id) -eq "left:set:20" } 10)) { $failures += "the pane's 9;4;1;20 reads '$(Get-Progress $state $id)'" }

    Note "an overlay's report reads back under its own slot and draws the row's bar"
    Invoke-Ctl $state @("session", "overlay", "open", (Get-OverlayProgressCommand "1;64"), "--target", $id) | Out-Null
    $read = Wait-Until { $p = Get-Progress $state $id; if ($p -match "overlay:") { $p } } 15
    if ($read -ne "left:set:20,overlay:set:64") { $failures += "with the overlay reporting progress reads '$read', not left:set:20,overlay:set:64" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "progress-overlay"

    Note "closing the overlay clears its report and leaves the pane's"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Progress $state $id) -eq "left:set:20" } 10)) { $failures += "after overlay close progress reads '$(Get-Progress $state $id)'" }

    Note "a held --wait overlay's exit clears its report"
    Invoke-Ctl $state @("session", "overlay", "open", (Get-OverlayProgressCommand "1;50" -Exit), "--wait", "--target", $id) | Out-Null
    $held = Wait-Until { (Invoke-Ctl $state @("session", "overlay", "text", "--target", $id)).result.text -match "Press any key" } 15
    if (-not $held) { $failures += "the --wait overlay never held its exit" }
    elseif ((Get-Progress $state $id) -ne "left:set:20") { $failures += "after the held exit progress reads '$(Get-Progress $state $id)'" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null

    Note "a silent overlay on top shows no bar"
    Invoke-Ctl $state @("session", "overlay", "open", "ping -n 60 127.0.0.1", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).overlay } 10)) { $failures += "the silent overlay never opened" }
    Start-Sleep -Milliseconds 800
    Save-Snapshot $Shell "progress-overlay-silent"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null

    $events = Wait-Until { if (Test-Path $out) { $t = Get-Content $out -Raw; if ($t -match '"exited"') { $t } } } 10
    foreach ($want in @('"pane":"overlay"', '"reason":"closed"', '"reason":"exited"')) {
        if ("$events" -notmatch [regex]::Escape($want)) { $failures += "the progress events lack $want`: $events" }
    }
    Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue
    $failures
}

# Set-Progress runs `agtermctl session progress` on session `$Id` and returns its reply.
function Set-Progress([string]$State, [string]$Id, [string[]]$Words) {
    Invoke-Ctl $State (@("session", "progress") + $Words + @("--target", $Id))
}

# session.progress (#402): a write reads back and draws the bar like a program's report, on a pane, the scratch or an
# overlay; bad arguments, a missing terminal and an unknown pane id are refused, and progress-style = false refuses it
$shellCases["progress-command"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the shell never reached its prompt") }
    $failures = @()

    Note "set, pause, error, indeterminate and clear read back"
    $set = Set-Progress $state $id @("set", "42")
    if (-not $set.ok -or $set.result.pane -ne "left") { $failures += "set 42 replied $($set | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Get-Progress $state $id) -eq "left:set:42" } 10)) { $failures += "after set 42 progress reads '$(Get-Progress $state $id)'" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "progress-command"
    foreach ($step in @(@(@("pause", "30"), "left:pause:30"), @(@("error"), "left:error:"), @(@("indeterminate"), "left:indeterminate:"))) {
        Set-Progress $state $id $step[0] | Out-Null
        if (-not (Wait-Until { (Get-Progress $state $id) -eq $step[1] } 10)) { $failures += "after $($step[0] -join ' ') progress reads '$(Get-Progress $state $id)', not $($step[1])" }
    }
    Set-Progress $state $id @("clear") | Out-Null
    if (-not (Wait-Until { -not (Get-Progress $state $id) } 10)) { $failures += "clear left '$(Get-Progress $state $id)'" }

    Note "refusals"
    $refusals = @(
        @(@("set"), "session.progress: set requires a percent"),
        @(@("set", "101"), "session.progress: percent must be 0...100"),
        @(@("done"), "session.progress: invalid mode: done (set|pause|error|indeterminate|clear)"),
        @(@("set", "5", "--pane", "scratch"), "no running terminal in scratch"),
        @(@("set", "5", "--pane-id", "00000000-0000-0000-0000-0000000000aa"), "unknown pane id: 00000000-0000-0000-0000-0000000000aa")
    )
    foreach ($refusal in $refusals) {
        $reply = Set-Progress $state $id $refusal[0]
        if ($reply.ok -or $reply.error -ne $refusal[1]) { $failures += "$($refusal[0] -join ' ') replied $($reply | ConvertTo-Json -Compress), not '$($refusal[1])'" }
    }

    Note "a write to the scratch and to a program overlay"
    Invoke-Ctl $state @("session", "scratch", "on", "--target", $id) | Out-Null
    if (Wait-Until { (Get-Node $state $id).scratch } 10) {
        Start-Sleep -Seconds 1
        $scratch = Set-Progress $state $id @("set", "15", "--pane", "scratch")
        if (-not $scratch.ok -or -not (Wait-Until { (Get-Progress $state $id) -match "scratch:set:15" } 10)) {
            $failures += "a scratch write replied $($scratch | ConvertTo-Json -Compress), progress '$(Get-Progress $state $id)'"
        }
        Set-Progress $state $id @("clear", "--pane", "scratch") | Out-Null
        Invoke-Ctl $state @("session", "scratch", "off", "--target", $id) | Out-Null
    } else { $failures += "the scratch never opened" }
    Invoke-Ctl $state @("session", "overlay", "open", "ping -n 60 127.0.0.1", "--target", $id) | Out-Null
    if (Wait-Until { (Get-Node $state $id).overlay } 10) {
        Start-Sleep -Seconds 1
        $overlay = Set-Progress $state $id @("set", "10", "--pane", "overlay")
        if (-not $overlay.ok -or -not (Wait-Until { (Get-Progress $state $id) -match "overlay:set:10" } 10)) {
            $failures += "an overlay write replied $($overlay | ConvertTo-Json -Compress), progress '$(Get-Progress $state $id)'"
        }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { (Get-Progress $state $id) -notmatch "overlay:" } 10)) { $failures += "closing the overlay left '$(Get-Progress $state $id)'" }
    } else { $failures += "the overlay never opened" }

    Note "progress-style = false refuses a write"
    New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
    Set-Content (Join-Path $state "config\ghostty.conf") "progress-style = false"
    Invoke-Ctl $state @("config", "reload") | Out-Null
    $off = Set-Progress $state $id @("set", "50")
    if ($off.ok -or $off.error -ne "progress bars are off (progress-style = false)") { $failures += "with progress-style = false set replied $($off | ConvertTo-Json -Compress)" }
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
