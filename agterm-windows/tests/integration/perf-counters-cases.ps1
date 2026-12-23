# perf-counters (#892): the command palette's Start Performance Counters switches agterm-win's counters on, its row then reads Stop,
# and stopping writes perf\agterm-win-*.json in the state directory with the kinds the window's work produced, named
# in a notice; agtermctl debug counters switches and reads them too, and a second start changes nothing.
# server-perf-counters: agterm-server's own counters, switched on its socket, written to its own state directory.

# Invoke-CounterRow opens Ctrl+Shift+P, filters it to the counters' row and checks it reads Title, snapshots it, then
# runs it with Enter; a failure line, or nothing.
function Invoke-CounterRow($Shell, [IntPtr]$Window, [string]$Title, [string]$Snapshot) {
    $script:InFront = Bring-Front $Window
    $palette = Open-Palette $Window $true
    if (-not $palette) { return "Ctrl+Shift+P opened no palette" }
    [AgtermInput]::SetText($palette.Edit, "performance counters")
    if (-not (Wait-Until { ((Get-Rows $palette) -join "|") -eq $Title } 5)) {
        $rows = (Get-Rows $palette) -join "|"
        Send-Key $palette.Edit 0x1B
        return "the palette filtered to '$rows', not '$Title'"
    }
    Save-ScreenSnapshot $Shell $Snapshot
    Send-Key $palette.Edit 0x0D
    if (-not (Wait-Until { -not (Get-Palette $Window) } 5)) { return "Enter left the palette open" }
}

# Read-PerfFile reads a counters file, a failure line when it is missing or not JSON.
function Read-PerfFile([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{ Failure = "no counters file at '$Path'" } }
    try { [pscustomobject]@{ Report = (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json); Failure = $null } }
    catch { [pscustomobject]@{ Failure = "the counters file is not JSON: $_" } }
}

# Test-PerfKinds is a failure line per kind missing from the report's durations or totals.
function Test-PerfKinds($Report, [string[]]$Durations, [string[]]$Totals, [string]$Side) {
    $failures = @()
    if ($Report.format -ne 1) { $failures += "$Side counters file has format $($Report.format)" }
    if ($Report.side -ne $Side) { $failures += "the counters file says side '$($Report.side)'" }
    $have = @($Report.durations.PSObject.Properties.Name)
    foreach ($kind in $Durations) { if ($have -notcontains $kind) { $failures += "$Side counters lack '$kind' (have: $($have -join ', '))" } }
    $counted = @($Report.totals.PSObject.Properties.Name)
    foreach ($kind in $Totals) { if ($counted -notcontains $kind) { $failures += "$Side counters count no '$kind' (have: $($counted -join ', '))" } }
    if (@($Report.timeline.rows).Count -lt 1) { $failures += "$Side counters have no timeline rows" }
    $failures
}

$shellCaseLimits["perf-counters"] = 240
$shellCases["perf-counters"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    if ((Invoke-Ctl $state @("debug", "counters", "status")).result.text -ne "off") { $failures += "the counters were not off at launch" }

    Note "palette ▸ Start Performance Counters"
    $failed = Invoke-CounterRow $Shell $window "Start Performance Counters" "perf-counters-palette-start"
    if ($failed) { return $failures + $failed }
    $status = (Invoke-Ctl $state @("debug", "counters", "status")).result.text
    if ($status -notmatch '^on since ') { return $failures + "after Start the counters read '$status'" }
    if ((Invoke-Ctl $state @("debug", "counters", "start")).result.text -ne "already on") { $failures += "a second start did not say already on" }

    Note "work for the counters: a session, its prompt, switches"
    # two sessions of the case's own: a fresh window's first session may sit outside every workspace in the tree
    $other = New-PowerShellSession $state
    $id = New-PowerShellSession $state
    if (-not $other -or -not $id -or -not (Wait-Prompt $state $other) -or -not (Wait-Prompt $state $id)) {
        return $failures + "the case's sessions never reached their prompts"
    }
    Invoke-Ctl $state @("session", "type", "--target", $id, "Write-Output perf-892`r") | Out-Null
    foreach ($i in 1..3) {
        Invoke-Ctl $state @("session", "select", "--target", $other) | Out-Null
        Start-Sleep -Milliseconds 300
        Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
        Start-Sleep -Milliseconds 300
    }

    Note "palette ▸ Stop Performance Counters names the file"
    $failed = Invoke-CounterRow $Shell $window "Stop Performance Counters" "perf-counters-palette-stop"
    if ($failed) { return $failures + $failed }
    $notice = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    $path = $null
    if (-not $notice) { $failures += "Stop showed no notice" }
    else {
        Start-Sleep -Milliseconds 500
        Save-ScreenSnapshot $Shell "perf-counters-written"
        $text = ([AgtermWin32]::VisibleChildren($notice, "Static") | % { [AgtermWin32]::TextOf($_) }) -join "`n"
        $path = ($text -split "`n" | ? { $_ -match 'agterm-win-\d{8}-\d{6}(-\d+)?\.json$' } | Select-Object -First 1)
        if ($path) { $path = $path.Trim() } else { $failures += "the notice names no counters file: $text" }
        [AgtermWin32]::PostMessageW($notice, 0x0111, [IntPtr]2, [IntPtr]::Zero) | Out-Null
    }
    if (-not $path) { $path = Get-ChildItem (Join-Path $state "perf") -Filter "agterm-win-*.json" -EA 0 | Sort-Object LastWriteTime | Select-Object -Last 1 -Expand FullName }
    if ((Invoke-Ctl $state @("debug", "counters", "status")).result.text -ne "off") { $failures += "the counters were still on after Stop" }
    $read = Read-PerfFile $path
    if ($read.Failure) { return $failures + $read.Failure }
    # kept with the case's results, since the state directory goes with the run
    Copy-Item -LiteralPath $path -Destination $Shell.Dir -EA 0
    $failures += Test-PerfKinds $read.Report -Side "agterm-win" `
        -Durations @("control request queued", "control request run", "control request reply", "parse output", "paint", "session switch to next paint", "pane start to first output") `
        -Totals @("bytes read", "paints", "control requests")
    $switches = $read.Report.durations."session switch to next paint".count
    if ($switches -lt 6) { $failures += "the counters timed $switches session switches of the case's 6 or more" }
    $starts = @($read.Report.totals.PSObject.Properties.Name | ? { $_ -like "child *" })
    if (-not $starts) { $failures += "the counters counted no child process start" }
    $raw = Get-Content -LiteralPath $path -Raw
    if ($raw -match 'perf-892|Write-Output|powershell') { $failures += "the counters file holds terminal text or a command line" }
    Note "agtermctl debug counters start/stop prints the file"
    Invoke-Ctl $state @("debug", "counters", "start") | Out-Null
    $stopped = Invoke-Ctl $state @("debug", "counters", "stop")
    if (-not $stopped.ok -or -not (Test-Path -LiteralPath "$($stopped.result.text)")) { $failures += "debug counters stop replied $($stopped | ConvertTo-Json -Compress)" }
    if ((Invoke-Ctl $state @("debug", "counters", "stop")).ok) { $failures += "a stop while off did not fail" }
    $failures
}

$shellPreparations["server-perf-counters"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-perf-counters"] = $localServerLaunch
$shellCaseLimits["server-perf-counters"] = 300
$shellTeardowns["server-perf-counters"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-perf-counters"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $failures = @()
    $started = Invoke-LocalServerCtl @("debug", "counters", "start")
    if ($started.Code -ne 0 -or $started.Out -notmatch '\bon\b') { return @("the server did not switch its counters on: $($started.Out)") }
    Note "work for the server's counters: its window, a session on it"
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $made = Invoke-LocalServerCtl @("session", "new")
    if ($made.Code -ne 0) { $failures += "session new on the server: $($made.Out)" }
    Start-Sleep -Seconds 6
    $stopped = Invoke-LocalServerCtl @("debug", "counters", "stop", "--json")
    $reply = try { $stopped.Out | ConvertFrom-Json } catch { $null }
    $path = $reply.result.text
    if (-not $reply.ok) { return $failures + "the server's stop replied: $($stopped.Out)" }
    if ($path -notlike "*agterm-server-*.json") { $failures += "the server wrote '$path'" }
    $read = Read-PerfFile $path
    if ($read.Failure) { return $failures + $read.Failure }
    Copy-Item -LiteralPath $path -Destination $Shell.Dir -EA 0
    $failures += Test-PerfKinds $read.Report -Side "agterm-server" `
        -Durations @("control request queued", "control request run", "control request reply", "catalog snapshot", "zmx list") `
        -Totals @("control requests", "zmx daemons listed")
    Save-Snapshot $Shell "server-perf-counters" $open.Window
    $failures
}
