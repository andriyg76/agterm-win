# remote-open-unanswered (#588): File > Open Remote Window... on a remote whose command never ends shows the probe in a HUD
# over the selected session, gives up after upstream's 15 s deadline, and opens the remote's window anyway, as upstream
# opens a host that does not answer; its "Checking ..." notice offers Stop and turns into an error after the server probe's
# own deadline.
$remoteOpenName = "agterm-hang"
$shellPreparations["remote-open-unanswered"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    # PowerShell joins every argument into one script, so the trailing # comments out the probe's own words
    [IO.File]::WriteAllText((Join-Path $config "remotes.conf"),
        "[remote.$remoteOpenName]`ncmd = 'powershell -NoProfile -Command Start-Sleep 60; exit 1 #'`n")
}
$shellCaseLimits["remote-open-unanswered"] = 240
$shellCases["remote-open-unanswered"] = {
    param($Shell)
    $state = $Shell.State
    $openRemoteWindowCommand = 88  # NativeMenu.Command
    $local = [AgtermWin32]::Owned($Shell.Process.Id, "agterm-shell", $false) | Select-Object -First 1
    if (-not $local) { return @("no local window") }
    # the HUD goes over the selected session, which a fresh state has none of
    $made = Invoke-Ctl $state @("session", "new", "--name", "hud-host", "--command", "cmd.exe /d /k")
    if (-not $made.ok) { return @("session new replied $($made | ConvertTo-Json -Compress)") }
    $selected = [pscustomobject]@{ id = $made.result.id }
    $failures = @()

    Note "Open Remote Window on $remoteOpenName"
    $started = Get-Date
    [AgtermSettings]::PostMessageW($local, $commandMessage, [IntPtr]$openRemoteWindowCommand, [IntPtr]::Zero) | Out-Null
    $hud = Wait-Until { $h = (Get-Node $state $selected.id).hud; if ($h.message -match "for its windows") { $h } } 10
    if (-not $hud) { $failures += "no 'asking ... for its windows' HUD over the selected session" } else { Save-Snapshot $Shell "asking-hud" $local }

    $window = Get-ServerShellWindow $Shell 40
    $seconds = ((Get-Date) - $started).TotalSeconds
    if (-not $window) { return $failures + "no remote window within 40 s" }
    if ($seconds -lt 12) { $failures += "the window opened after $([int]$seconds) s, before the probe's deadline" }
    if ((Get-Node $state $selected.id).hud.message -match "for its windows") { $failures += "the HUD stayed after the window opened" }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $bar = Wait-Until { $b = Get-NoticeBar $window; if ($b -and [AgtermWin32]::TextOf($b) -match "Checking") { $b } } 10
    if (-not $bar) { return $failures + "no 'Checking ...' notice in the remote window" }
    if (@(Get-BarButtons $window $bar).Count -ne 1) { $failures += "the progress notice does not offer Stop alone" }
    Save-Snapshot $Shell "checking-with-stop" $window

    Note "the server probe gives up after its deadline"
    $bar = Wait-Until { $b = Get-NoticeBar $window; if ($b -and [AgtermWin32]::TextOf($b) -match "did not answer within") { $b } } 45
    if (-not $bar) { return $failures + "the 'Checking ...' notice never turned into an error" }
    if (@(Get-BarButtons $window $bar).Count -ne 2) { $failures += "the error does not offer Retry and Open Log" }
    $remote = (Get-RemoteWindow $state $remoteOpenName).remote
    if ($remote.state -ne "disconnected" -or $remote.reason -notmatch "did not answer within") {
        $failures += "window list reads $($remote | ConvertTo-Json -Compress), not the error"
    }
    Save-Snapshot $Shell "probe-deadline-error" $window
    $failures
}
