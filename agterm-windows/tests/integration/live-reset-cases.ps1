# Edit > Preferences > Reset Live Sessions... and `zmx reset --force` reset a Live session whose daemon predates the recorded zmx change:
# the app quits, relaunches itself, and the next launch kills the outdated daemon before the session attaches a new one.
# Dot-sourced by shell-cases.ps1; it posts the menu command as settings-cases.ps1 does, with its $commandMessage.

$resetLiveCommand = 72  # NativeMenu.Command.resetLiveSessions

# a build record dated tomorrow for the staged zmx makes every daemon this case starts predate the change
$shellPreparations["live-reset"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
    $current = Join-Path (Split-Path $exe) "zmx\current"
    if (Test-Path $current) {
        $id = (Get-Content $current | Select-Object -First 1).Trim()
        $tomorrow = [DateTimeOffset]::UtcNow.AddDays(1).ToUnixTimeSeconds()
        Set-Content (Join-Path $state "zmx-build.json") "{`"id`": `"$id`", `"changedAt`": $tomorrow}"
    }
}

function Get-ZmxEntry([string]$State, [string]$Id) {
    $list = Invoke-Ctl $State @("zmx", "list")
    if ($list.ok) { $list.result.zmx.entries | ? { $_.sessionID -eq $Id } | Select-Object -First 1 }
}

$shellCases["live-reset"] = {
    param($Shell)
    $state = $Shell.State
    if (-not (Test-Path (Join-Path $state "zmx-build.json"))) { return @("the staged app has no zmx\current to date a build record from") }
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the session showed no prompt") }
    $before = Wait-Until { Get-ZmxEntry $state $id | ? { $_.leaderPID } } 15
    if (-not $before) { return @("zmx list shows no daemon for the session") }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint
    $failures = @()
    if (-not $before.outdated) { $failures += "zmx list does not mark the session's daemon outdated" }

    Note "the menu asks first; Cancel keeps everything"
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$resetLiveCommand, [IntPtr]::Zero) | Out-Null
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $dialog) { return $failures + @("Reset Live Sessions... showed no confirmation") }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "live-reset-confirm" $dialog
    [AgtermWin32]::PostMessageW($dialog, 0x0400 + 102, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # TDM_CLICK_BUTTON Cancel
    if (-not (Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 } 5)) { return $failures + @("the confirmation stayed open after Cancel") }
    if ($Shell.Process.HasExited) { return $failures + @("Cancel quit the app") }

    Note "zmx reset --force quits and relaunches"
    $old = $Shell.Process
    $reply = Invoke-Ctl $state @("zmx", "reset", "--force")
    if (-not $reply.ok) { return $failures + @("zmx reset --force failed: $($reply.error)") }
    if ($reply.result.liveReset.sessions -ne 1 -or -not $reply.result.liveReset.pending) { $failures += "zmx reset replied $($reply.result.liveReset | ConvertTo-Json -Compress)" }
    $relaunched = Wait-Until { Get-CimInstance Win32_Process -Filter "ParentProcessId=$($old.Id) AND Name='agterm.exe'" | Select-Object -First 1 } 15
    if (-not $old.WaitForExit(20000)) { return $failures + @("the app did not quit after zmx reset") }
    if (-not $relaunched) { return $failures + @("the app did not relaunch itself") }
    $Shell.Process = Get-Process -Id $relaunched.ProcessId
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 40)) { return $failures + @("the relaunched app did not answer") }

    $last = (Invoke-Ctl $state @("tree")).result.tree.liveReset.last
    if ($last.panes.killed -ne 1) { $failures += "tree liveReset.last is $($last | ConvertTo-Json -Compress -Depth 4)" }
    if (-not (Get-Node $state $id)) { $failures += "the session did not restore" }
    $after = Wait-Until { Get-ZmxEntry $state $id | ? { $_.leaderPID -and $_.leaderPID -ne $before.leaderPID } } 20
    if (-not $after) { $failures += "the session did not attach a new daemon" }
    if (Get-Process -Id $before.leaderPID -ErrorAction SilentlyContinue) { $failures += "the outdated daemon's shell $($before.leaderPID) still runs" }
    if (-not (Wait-Prompt $state $id)) { $failures += "the restored session showed no prompt" }
    Save-Snapshot $Shell "live-reset-after"
    $failures
}

# Stop-LiveDaemons ends every daemon in the case's socket directory, since Live daemons outlive the window, and logs
# what it found and any daemon still listed afterwards.
function Stop-LiveDaemons($Shell) {
    $endpoint = $Shell.ZmxEndpoint
    if (-not $endpoint) { return }
    $ErrorActionPreference = "Continue"
    $env:ZMX_DIR = $endpoint.socketDirectory
    try {
        $names = @(& $endpoint.executable list 2>$null | % { if ($_ -match 'name=([^\t]+)') { $Matches[1] } })
        Note "teardown kills $($names.Count) daemon(s): $($names -join ', ')"
        foreach ($name in $names) { & $endpoint.executable kill $name --force 2>&1 | % { Note "  kill ${name}: $_" } }
        $left = @()
        for ($i = 0; $i -lt 10; $i++) {
            $left = @(& $endpoint.executable list 2>$null | ? { $_ -match 'name=' })
            if ($left.Count -eq 0) { break }
            Start-Sleep -Milliseconds 500
        }
        foreach ($line in $left) { Note "teardown left: $line" }
    } finally { Remove-Item Env:ZMX_DIR }
}

$shellTeardowns["live-reset"] = { param($Shell) Stop-LiveDaemons $Shell }
