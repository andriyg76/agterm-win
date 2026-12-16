# remote-open-unanswered (#588): File > Open Remote Window... on a remote whose command never ends shows the probe in a HUD
# over the selected session, gives up after upstream's 15 s deadline, and opens the remote's window anyway, as upstream
# opens a host that does not answer; its "Checking ..." notice offers Stop, asks after 30 s whether to keep waiting, and
# agtermctl's --timeout gives up without asking. The deadline-scale hook cuts both waits to 0.3 of theirs (4.5 s, 9 s).
$remoteOpenName = "agterm-hang"
$remoteOpenScale = 0.3
$shellLaunches["remote-open-unanswered"] = @{ Environment = { @{ AGTERM_TEST_HOOKS = "deadline-scale"; AGTERM_DEADLINE_SCALE = "$remoteOpenScale" } } }
$shellPreparations["remote-open-unanswered"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    # a program that ignores the probe's words and never answers; a cmd or PowerShell record is commented out at launch (#630)
    $csc = @("Framework64", "Framework") | % { Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe" } | ? { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { throw "no csc.exe in the .NET Framework folders" }
    $source = Join-Path $state "hang.cs"
    $hang = Join-Path $state "hang.exe"
    [IO.File]::WriteAllText($source, "static class Hang { static int Main() { System.Threading.Thread.Sleep(60000); return 1; } }")
    $built = (& $csc /nologo /target:exe "/out:$hang" $source 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "csc exited $LASTEXITCODE`: $built" }
    [IO.File]::WriteAllText((Join-Path $config "remotes.conf"), "[remote.$remoteOpenName]`ncmd = '`"$hang`"'`n")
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
    if ($seconds -lt 15 * $remoteOpenScale - 1) { $failures += "the window opened after $([int]$seconds) s, before the probe's deadline" }
    if ((Get-Node $state $selected.id).hud.message -match "for its windows") { $failures += "the HUD stayed after the window opened" }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $bar = Wait-Until { $b = Get-NoticeBar $window; if ($b -and [AgtermWin32]::TextOf($b) -match "Checking") { $b } } 10
    if (-not $bar) { return $failures + "no 'Checking ...' notice in the remote window" }
    if (@(Get-BarButtons $window $bar).Count -ne 1) { $failures += "the progress notice does not offer Stop alone" }
    Save-Snapshot $Shell "checking-with-stop" $window

    Note "the unanswered server probe asks whether to keep waiting"
    $bar = Wait-Until { $b = Get-NoticeBar $window; if ($b -and [AgtermWin32]::TextOf($b) -match "has not answered for") { $b } } 45
    if (-not $bar) { return $failures + "the 'Checking ...' notice never asked whether to keep waiting" }
    $buttons = @(Get-BarButtons $window $bar)
    if ($buttons.Count -ne 3) { $failures += "the question offers $($buttons.Count) button(s), not Keep Waiting, Stop and Open Log" }
    if ((Get-RemoteWindow $state $remoteOpenName).remote.state -ne "connecting") { $failures += "window list does not read the waiting window connecting" }
    Save-Snapshot $Shell "keep-waiting" $window

    Note "Stop"
    if ($buttons.Count -eq 3) {
        $height = (Get-ScreenRect $bar).Bottom - (Get-ScreenRect $bar).Top
        Click-Bar $bar ([int](($buttons[1].Left + $buttons[1].Right) / 2)) ([int]($height / 2))
        $bar = Wait-Until { $b = Get-NoticeBar $window; if ($b -and [AgtermWin32]::TextOf($b) -match "stopped") { $b } } 15
        if (-not $bar) { $failures += "Stop did not end the connect" }
        elseif (@(Get-BarButtons $window $bar).Count -ne 2) { $failures += "the stopped connect does not offer Retry and Open Log" }
        else { Save-Snapshot $Shell "stopped" $window }
    }

    Note "agtermctl window remote open --timeout gives up without asking and says why"
    $info = New-Object Diagnostics.ProcessStartInfo $ctl
    $info.Arguments = "window remote open $remoteOpenName --timeout 5"
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.CreateNoWindow = $true
    $info.EnvironmentVariables["AGTERM_STATE_DIR"] = $state
    $process = [Diagnostics.Process]::Start($info)
    $errors = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(60000)) { $process.Kill(); return $failures + "window remote open --timeout 5 did not end within 60 s" }
    $said = $errors.Result.Trim()
    Note "agtermctl: $said"
    if ($process.ExitCode -ne 1 -or $said -notmatch "did not answer within 5 s; running .*; stderr: ") {
        $failures += "window remote open --timeout 5 exited $($process.ExitCode) saying '$said'"
    }
    $remote = (Get-RemoteWindow $state $remoteOpenName).remote
    if ($remote.state -ne "disconnected" -or $remote.reason -notmatch "did not answer within 5 s") {
        $failures += "window list reads $($remote | ConvertTo-Json -Compress), not the timeout"
    }
    Save-Snapshot $Shell "ctl-timeout" $window
    $failures
}
