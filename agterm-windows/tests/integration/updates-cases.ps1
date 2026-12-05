# Check for Updates (#92) against a local release feed on the zip channel: the scheduled check puts its find in the title
# bar, `update check` brings it up, Remind Me Later keeps it, the menu checks again and Skip This Version silences it.
# Dot-sourced by shell-cases.ps1; it posts the menu command as settings-cases.ps1 does, with its $commandMessage.

$checkForUpdatesCommand = 82  # NativeMenu.Command.checkForUpdates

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

    Note "update check brings the waiting find up; Remind Me Later keeps it"
    $reply = Invoke-Ctl $state @("update", "check")
    if (-not $reply.ok -or $reply.result.text -notmatch "^update window opened") { $failures += "update check over the waiting find replied $($reply | ConvertTo-Json -Compress)" }
    $dialog = Wait-UpdateDialog $Shell
    if (-not $dialog) { return $failures + @("update check showed no update dialog") }
    Save-Snapshot $Shell "updates-dialog" $dialog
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
