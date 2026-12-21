# Settings ▸ Appearance ▸ Toolbar (#809). Dot-sourced by shell-cases.ps1 after settings-cases.ps1, whose helpers it uses.

$settingsIds.toolbarMode = 188

# Get-TerminalTop is where the shown terminal starts below the client's top, which is the title bar's height.
function Get-TerminalTop([IntPtr]$Window) {
    $terminal = [AgtermWin32]::VisibleChildren($Window, "agterm-native") | Select-Object -First 1
    if (-not $terminal) { return -1 }
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($terminal, [ref]$rect) | Out-Null
    $origin = New-Object AgtermWin32+Point
    [AgtermWin32]::ClientToScreen($Window, [ref]$origin) | Out-Null
    $rect.Top - $origin.Y
}

# Set-ToolbarMode picks Toolbar's row (Normal, Compact, Hidden) and keeps it with Save.
function Set-ToolbarMode($Shell, [IntPtr]$Window, [int]$Row, [string]$Snapshot) {
    $settings = Open-Settings $Shell $Window "appearance"
    if (-not $settings) { return "Settings did not open" }
    Set-Row $settings "toolbarMode" $Row
    if ($Snapshot) { Save-Snapshot $Shell $Snapshot $settings }
    if (-not (Close-Settings $settings $true)) { return "Save did not close Settings" }
}

$shellCases["toolbar-mode"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    if (-not (New-PowerShellSession $state @("--cwd", "C:\Windows"))) { return @("session new failed") }
    $scale = [AgtermWin32]::GetDpiForWindow($window) / 96.0
    $failures = @()

    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return @("Settings did not open") }
    $shown = [int][AgtermSettings]::SendMessageW((Get-Control $settings "toolbarMode"), 0x0147, [IntPtr]::Zero, [IntPtr]::Zero)  # CB_GETCURSEL
    if ($shown -ne 1) { $failures += "Toolbar shows row $shown, not Compact" }
    if (-not (Close-Settings $settings $false)) { return $failures + @("Cancel did not close Settings") }
    if ((Get-TerminalTop $window) -ne [int][Math]::Round(40 * $scale)) { $failures += "the compact bar is $(Get-TerminalTop $window) px" }
    Save-Snapshot $Shell "toolbar-compact"

    $problem = Set-ToolbarMode $Shell $window 0 "toolbar-settings"
    if ($problem) { return $failures + @($problem) }
    # the bar changes after Save writes native.json; reading it sooner can make that write fail (ERROR_SHARING_VIOLATION)
    $normal = [int][Math]::Round(52 * $scale)
    if (-not (Wait-Until { (Get-TerminalTop $window) -eq $normal } 5)) { $failures += "the normal bar is $(Get-TerminalTop $window) px, not $normal" }
    if ((Get-Saved $state).interface.toolbarMode -ne "normal") { $failures += "native.json keeps toolbarMode '$((Get-Saved $state).interface.toolbarMode)'" }
    Save-Snapshot $Shell "toolbar-normal"

    $problem = Set-ToolbarMode $Shell $window 2
    if ($problem) { return $failures + @($problem) }
    $strip = [int][Math]::Round(4 * $scale)
    if (-not (Wait-Until { (Get-TerminalTop $window) -eq $strip } 5)) { $failures += "the hidden bar leaves $(Get-TerminalTop $window) px, not $strip" }
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($window, [ref]$client) | Out-Null
    $edge = if ([AgtermWin32]::IsZoomed($window)) { $hitCaption } else { $hitTop }
    $hit = Get-Hit $window ($client.Right / 2) 1
    if ($hit -ne $edge) { $failures += "the hidden bar's strip hits $hit, not $edge" }
    # where the close button was, the terminal now takes the click
    $hit = Get-Hit $window ($client.Right - [int](20 * $scale)) ([int](20 * $scale))
    if ($hit -ne $hitClient) { $failures += "the hidden bar's close button still hits $hit" }
    Save-Snapshot $Shell "toolbar-hidden"

    $problem = Set-ToolbarMode $Shell $window 1
    if ($problem) { return $failures + @($problem) }
    if (-not (Wait-Until { (Get-TerminalTop $window) -eq [int][Math]::Round(40 * $scale) } 5)) { $failures += "Compact did not put the bar back" }
    if ((Get-Saved $state).interface.toolbarMode) { $failures += "Compact left toolbarMode '$((Get-Saved $state).interface.toolbarMode)' in native.json" }
    $failures
}
