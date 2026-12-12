# remote-open-unanswered (#588): File > Open Remote Window... on a remote whose command never ends shows the probe in a HUD
# over the selected session, gives up after upstream's 15 s deadline, and opens the remote's window anyway, as upstream
# opens a host that does not answer.
$remoteOpenName = "agterm-hang"
$shellPreparations["remote-open-unanswered"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    # PowerShell joins every argument into one script, so the trailing # comments out the probe's own words
    [IO.File]::WriteAllText((Join-Path $config "remotes.conf"),
        "[remote.$remoteOpenName]`ncmd = 'powershell -NoProfile -Command Start-Sleep 60; exit 1 #'`n")
}
$shellCaseLimits["remote-open-unanswered"] = 180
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
    Start-Sleep -Seconds 1
    Save-Snapshot $Shell "unanswered-window" $window
    $failures
}
