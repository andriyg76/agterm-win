# ghostty.conf: its background and font-size reach the terminals at launch, `config reload` applies an edit and counts
# what agterm-win cannot apply, and Settings > General's global-config box folds in ~/.config/ghostty/config (the
# isolated instance's agent-home); its cursor keys give way to Settings > Appearance's cursor. Dot-sourced by
# shell-cases.ps1 after $shellPreparations; uses settings-cases.ps1's helpers.

$shellPreparations["ghostty-conf"] = {
    param($state)
    New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
    Set-Content (Join-Path $state "config\ghostty.conf") "background = #102030`nfont-size = 15"
    $global = Join-Path $state "agent-home\.config\ghostty"
    New-Item -ItemType Directory -Force $global | Out-Null
    Set-Content (Join-Path $global "config") "background = #405060"
}

# Get-TerminalColor is the color of the window's client area right of its middle, empty terminal background.
function Get-TerminalColor([IntPtr]$Window) {
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($Window, [ref]$rect) | Out-Null
    $shot = Get-Shot $Window
    try { $c = $shot.Bitmap.GetPixel($rect.Right - 40 + $shot.X, [int]($rect.Bottom * 0.6) + $shot.Y) } finally { $shot.Bitmap.Dispose() }
    "#{0:X2}{1:X2}{2:X2}" -f $c.R, $c.G, $c.B
}

$shellCases["ghostty-conf"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    if (-not (New-PowerShellSession $state)) { return @("session new failed") }
    Start-Sleep -Milliseconds 500
    $color = Get-TerminalColor $window
    if ($color -ne "#102030") { $failures += "at launch the terminal is $color, not ghostty.conf's #102030" }
    $sizes = @((Get-SessionNodes $state).fontSize | Select-Object -Unique)
    if ($sizes.Count -ne 1 -or $sizes[0] -ne 15) { $failures += "at launch the font size is $($sizes -join ','), not ghostty.conf's 15" }
    Save-Snapshot $Shell "ghostty-conf-launch"

    Set-Content (Join-Path $state "config\ghostty.conf") "font-size = 15`nmacos-option-as-alt = true`nnot a setting"
    $reload = Invoke-Ctl $state @("config", "reload")
    if (-not $reload.ok -or $reload.result.count -ne 2) { $failures += "config reload replied $($reload | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 300
    $color = Get-TerminalColor $window
    if ($color -eq "#102030") { $failures += "after the reload the terminal keeps the removed background" }

    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return $failures + @("Settings did not open") }
    Set-Check $settings "inheritGhostty" $true
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    if ((Get-Saved $state).general.inheritGlobalGhosttyConfig -ne $true) { $failures += "native.json does not keep inheritGlobalGhosttyConfig" }
    Start-Sleep -Milliseconds 300
    $color = Get-TerminalColor $window
    if ($color -ne "#405060") { $failures += "with the global config folded in the terminal is $color, not #405060" }
    Save-Snapshot $Shell "ghostty-conf-global"
    $failures
}

# Settings > Appearance > Cursor shape and Cursor blink (#812): ghostty.conf's cursor keys apply while both stay at
# Default, a pick wins over them, and native.json keeps the Mac's cursorStyle and cursorBlink. Each shot is steady, so
# the blink never hides the cursor in it.
$shellPreparations["settings-cursor"] = {
    param($state)
    New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
    Set-Content (Join-Path $state "config\ghostty.conf") "cursor-style = underline`ncursor-style-blink = false"
}

$shellCases["settings-cursor"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $reload = Invoke-Ctl $state @("config", "reload")
    if (-not $reload.ok -or $reload.result.count -ne 0) { $failures += "ghostty.conf's cursor keys were reported: $($reload | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "cursor-conf-underline"

    $rows = { param($settings) @("cursorStyle", "cursorBlink" | % { [int][AgtermSettings]::SendMessageW((Get-Control $settings $_), 0x0147, [IntPtr]::Zero, [IntPtr]::Zero) }) }  # CB_GETCURSEL
    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return $failures + @("Settings did not open") }
    if (((& $rows $settings) -join ",") -ne "0,0") { $failures += "the cursor pickers start at rows $((& $rows $settings) -join ','), not Default" }
    Set-Row $settings "cursorStyle" 2  # Bar
    Set-Row $settings "cursorBlink" 2  # Steady
    Save-Snapshot $Shell "settings-cursor" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    $saved = (Get-Saved $state).appearance
    if ($saved.cursorStyle -ne "bar" -or $saved.cursorBlink -ne $false) { $failures += "native.json keeps cursorStyle '$($saved.cursorStyle)', cursorBlink '$($saved.cursorBlink)'" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "cursor-bar-steady"

    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    if (((& $rows $settings) -join ",") -ne "2,2") { $failures += "Settings reopened at cursor rows $((& $rows $settings) -join ','), not Bar and Steady" }
    Set-Row $settings "cursorStyle" 0
    Set-Row $settings "cursorBlink" 0
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings again") }
    $saved = (Get-Saved $state).appearance
    if ($null -ne $saved.cursorStyle -or $null -ne $saved.cursorBlink) { $failures += "Default kept cursorStyle '$($saved.cursorStyle)', cursorBlink '$($saved.cursorBlink)'" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "cursor-default-conf"
    $failures
}
