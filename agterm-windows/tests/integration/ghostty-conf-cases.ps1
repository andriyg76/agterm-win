# ghostty.conf: its background and font-size reach the terminals at launch, `config reload` applies an edit and counts
# what agterm-win cannot apply, and Settings > General's global-config box folds in ~/.config/ghostty/config (the
# isolated instance's agent-home). Dot-sourced by shell-cases.ps1 after $shellPreparations; uses settings-cases.ps1's
# helpers.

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
