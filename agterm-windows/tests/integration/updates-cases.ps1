# Check for Updates (#92) against a local release feed on the zip channel: the scheduled check puts its find in the title
# bar and About (#347), whose Update button brings it up; `update check` finds it again, Remind Me Later keeps it, the
# menu checks again and Skip This Version silences it.
# Dot-sourced by shell-cases.ps1; it posts the menu command as settings-cases.ps1 does, with its $commandMessage.

$checkForUpdatesCommand = 82  # NativeMenu.Command.checkForUpdates
$aboutCommand = 45  # NativeMenu.Command.about

# a launch after the first with automatic checks on and none made yet checks 5 s after launch
$shellPreparations["updates"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"updates": {"launchedBefore": true, "automaticChecks": true}}'
    $feed = @{
        tag_name = "v999.0.0"; html_url = "https://github.com/andriyg76/agterm-win/releases/tag/v999.0.0"
        assets = @(@{ name = "agterm-win-999.0.0-x64-setup.exe"; browser_download_url = "https://example.invalid/setup.exe" })
    }
    Set-Content (Join-Path $state "feed.json") ($feed | ConvertTo-Json -Depth 4)
}
$shellLaunches["updates"] = @{
    Environment = {
        param($state)
        @{ AGTERM_WIN_UPDATE_CHANNEL = "zip"; AGTERM_WIN_UPDATE_FEED = ([Uri](Join-Path $state "feed.json")).AbsoluteUri }
    }
}

function Wait-UpdateDialog($Shell) {
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if ($dialog) { Start-Sleep -Milliseconds 500 }
    $dialog
}

# Close-UpdateDialog clicks the task dialog's button: 100 the channel action, 101 Remind Me Later, 102 Skip This Version
function Close-UpdateDialog($Shell, [IntPtr]$Dialog, [int]$Button) {
    [AgtermWin32]::PostMessageW($Dialog, 0x0400 + 102, [IntPtr]$Button, [IntPtr]::Zero) | Out-Null  # TDM_CLICK_BUTTON
    Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 } 5
}

$shellCases["updates"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()

    Note "the scheduled check finds 999.0.0 and shows it in the title bar"
    $checked = Wait-Until { (Invoke-Ctl $state @("version")).result.updates.lastCheck } 20
    if (-not $checked) { return @("no scheduled check ran: version reports $((Invoke-Ctl $state @("version")).result.updates | ConvertTo-Json -Compress)") }
    if ([AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -ne 0) { $failures += "the scheduled find opened a dialog over a title bar that shows the button" }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "updates-title-bar"

    Note "About offers the waiting find; its Update button brings the update dialog up"
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$aboutCommand, [IntPtr]::Zero) | Out-Null
    $about = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Where-Object { [AgtermWin32]::TextOf($_) -eq "About agterm" } | Select-Object -First 1 } 10
    if (-not $about) { return $failures + @("Help > About opened no About dialog") }
    Start-Sleep -Milliseconds 500
    $text = ([AgtermWin32]::VisibleChildren($about, "Static") | ForEach-Object { [AgtermWin32]::TextOf($_) }) -join "`n"
    if ($text -notmatch '(?m)^Portable zip$' -or $text -notmatch '(?m)^agterm-win 999\.0\.0 is available$') { $failures += "About reads: $text" }
    $buttons = @([AgtermWin32]::VisibleChildren($about, "Button") | ForEach-Object { [AgtermWin32]::TextOf($_) })
    if (($buttons -join ",") -ne "Website,GitHub,Release,Licenses,Update to 999.0.0…,Close") { $failures += "About has the buttons $($buttons -join ',')" }
    Save-Snapshot $Shell "updates-about" $about
    [AgtermWin32]::PostMessageW($about, 0x0111, [IntPtr]100, [IntPtr]::Zero) | Out-Null   # WM_COMMAND: the card's Update button
    if (-not (Wait-Until { -not ([AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Where-Object { $_ -eq $about }) } 5)) { return $failures + @("About stayed open after Update") }
    $dialog = Wait-UpdateDialog $Shell
    if (-not $dialog) { return $failures + @("About's Update button showed no update dialog") }
    Save-Snapshot $Shell "updates-dialog" $dialog
    if (-not (Close-UpdateDialog $Shell $dialog 101)) { return $failures + @("the dialog stayed open after Remind Me Later") }

    Note "update check finds it again; Remind Me Later keeps it"
    $reply = Invoke-Ctl $state @("update", "check")
    if (-not $reply.ok -or $reply.result.text -notmatch "999\.0\.0 is available on .*opening the update window") { $failures += "update check replied $($reply | ConvertTo-Json -Compress)" }
    $dialog = Wait-UpdateDialog $Shell
    if (-not $dialog) { return $failures + @("update check showed no update dialog") }
    if (-not (Close-UpdateDialog $Shell $dialog 101)) { return $failures + @("the dialog stayed open after Remind Me Later") }

    Note "Check for Updates... asks again; Skip This Version silences 999.0.0"
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$checkForUpdatesCommand, [IntPtr]::Zero) | Out-Null
    $dialog = Wait-UpdateDialog $Shell
    if (-not $dialog) { return $failures + @("Check for Updates... showed no update dialog") }
    if (-not (Close-UpdateDialog $Shell $dialog 102)) { return $failures + @("the dialog stayed open after Skip This Version") }
    $reply = Invoke-Ctl $state @("update", "check")
    if (-not $reply.ok -or $reply.result.text -notmatch "^no update offered") { $failures += "update check after the skip replied $($reply | ConvertTo-Json -Compress)" }
    if ([AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -ne 0) { $failures += "update check opened the skipped version" }

    $settings = Get-Content (Join-Path $state "native.json") -Raw | ConvertFrom-Json
    if ($settings.updates.skippedVersion -ne "999.0.0") { $failures += "native.json updates are $($settings.updates | ConvertTo-Json -Compress)" }
    $status = (Invoke-Ctl $state @("version")).result.updates
    if ($status.automaticChecks -ne $true -or $status.channel -ne "zip") { $failures += "version reports updates $($status | ConvertTo-Json -Compress)" }
    $failures
}

# #363: a running agterm-win checks again once a day has passed, without a relaunch. The last check is seeded 20 s short
# of a day, so the launch check finds nothing due and the shortened schedule tick makes the check.
$shellPreparations["updates-tick"] = {
    param($state)
    $last = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 24 * 60 * 60 + 20
    & $shellPreparations["updates"] $state
    Set-Content (Join-Path $state "native.json") "{`"updates`": {`"launchedBefore`": true, `"automaticChecks`": true, `"lastCheck`": $last}}"
}
$shellLaunches["updates-tick"] = @{
    Environment = {
        param($state)
        @{ AGTERM_WIN_UPDATE_CHANNEL = "zip"; AGTERM_WIN_UPDATE_FEED = ([Uri](Join-Path $state "feed.json")).AbsoluteUri; AGTERM_WIN_UPDATE_TICK = "2" }
    }
}

$shellCases["updates-tick"] = {
    param($Shell)
    $state = $Shell.State
    $seeded = (Get-Content (Join-Path $state "native.json") -Raw | ConvertFrom-Json).updates.lastCheck
    $log = Join-Path $state "agterm-win.log"
    Note "the schedule tick makes the check once it falls due"
    $checked = Wait-Until { $last = (Invoke-Ctl $state @("version")).result.updates.lastCheck; if ($last -and $last -gt $seeded) { $last } } 45
    if (-not $checked) { return @("no check ran after the seeded one: version reports $((Invoke-Ctl $state @("version")).result.updates | ConvertTo-Json -Compress)") }
    if (-not (Get-Content $log -Encoding UTF8 | ? { $_ -match "a check fell due on the schedule tick" })) { return @("the check did not come from the schedule tick") }
    @()
}
