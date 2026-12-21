# An unreadable native.json is never replaced by its stand-in defaults: the notice bar says so, a Settings save without a
# restore mode leaves the file alone, and picking one keeps the original as native.json.bak before saving (#832).
# Dot-sourced by shell-cases.ps1 after settings-cases.ps1, whose Settings helpers it drives, and $shellPreparations.

$unreadableSettings = '{"general": {"restoreMode": "live"'

$shellPreparations["unreadable-settings"] = {
    param($state)
    [IO.File]::WriteAllText((Join-Path $state "native.json"), $unreadableSettings)
}

$shellCases["unreadable-settings"] = {
    param($Shell)
    $state = $Shell.State
    $file = Join-Path $state "native.json"
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $notice = Wait-Until { $bar = Get-NoticeBar $window; if ($bar -and ((@([AgtermWin32]::TextOf($bar)) -join " ") -match "could not be read")) { $bar } } 10
    if ($notice) { Save-Snapshot $Shell "unreadable-notice" $window } else { $failures += "the notice bar never said native.json could not be read" }

    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return $failures + @("Settings never opened") }
    if ([int][AgtermSettings]::SendMessageW((Get-Control $settings "restoreMode"), 0x0147, [IntPtr]::Zero, [IntPtr]::Zero) -ne -1) {  # CB_GETCURSEL
        $failures += "Restore sessions showed a mode for an unreadable file"
    }
    Save-Snapshot $Shell "unreadable-general" $settings
    Set-Check $settings "confirmClose" $false
    if (-not (Close-Settings $settings $true)) { return $failures + @("Settings did not close on Save") }
    if ((Get-Content -Raw $file) -ne $unreadableSettings) { $failures += "a save without a restore mode replaced native.json" }

    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return $failures + @("Settings never reopened") }
    Set-Row $settings "restoreMode" 2
    if (-not (Close-Settings $settings $true)) { return $failures + @("Settings did not close on the second Save") }
    if ((Get-Content -Raw "$file.bak" -ErrorAction SilentlyContinue) -ne $unreadableSettings) { $failures += "native.json.bak does not hold the original" }
    $saved = try { Get-Saved $state } catch { $null }
    if (-not $saved -or $saved.general.restoreMode -ne "live") { $failures += "picking Live did not save native.json" }
    if (-not (Wait-Until { -not (Get-NoticeBar $window) } 5)) { $failures += "the notice stayed after the recovery" }
    $failures
}
