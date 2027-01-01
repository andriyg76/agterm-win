# Settings' cases: they open Settings as its menu item does and pick a tab as its arrow key does, set its controls with the controls' own messages, press
# OK or Cancel, then read native.json and what the window now does. Dot-sourced by shell-cases.ps1 after
# title-bar-cases.ps1, whose AgtermWin32 helpers they use; the ids mirror SettingsWindow.Control.

Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class AgtermSettings {
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr window, int id);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    // the system marshals the string of a message below WM_USER to the control's process
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wParam, string lParam);
    [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wParam, StringBuilder lParam);
    // GetWindowTextW does not read another process's edit box; WM_GETTEXT does
    public static string Text(IntPtr control) {
        var text = new StringBuilder(4096);
        SendMessageW(control, 0x000D, (IntPtr)text.Capacity, text);
        return text.ToString();
    }
}
'@

$settingsIds = @{
    theme = 101; follows = 102; darkTheme = 103; fontFamily = 104; size = 105; sizeArrows = 106
    banners = 107; sound = 108; unseenCount = 109; flash = 110
    directory = 111; customDirectory = 112; placement = 113; confirmClose = 114; rightClickPastes = 115; scrollLines = 116
    scrollArrows = 117; restoreMode = 118; installSkill = 120; blockedSound = 121; undoClose = 123; attentionIndicator = 124; clipboardWrite = 125
    sessionInfo = 126; quickSize = 127; activeColor = 128; blockedColor = 129; completedColor = 130; activeShape = 131
    blockedShape = 132; completedShape = 133; statusReset = 134; includesActive = 135; resetStatus = 136
    inputLayout = 137; configDirectory = 138; chooseConfig = 139; defaultConfig = 140; keymapDiagnostics = 141; reloadKeymap = 142
    inheritGhostty = 143; linkOpenMode = 144; confirmQuit = 145; sidebarDensity = 146
    sidebarFontSize = 147; sidebarFontArrows = 148; interfaceFontSize = 149; interfaceFontArrows = 150
    hooksDiagnostics = 151; reloadHooks = 152; alwaysDark = 153; dialogStyle = 154; serverUpdates = 155; appIcon = 156; inputLayoutMode = 157
    phonesSshd = 158; openSshSettings = 159; phonesList = 160; addPhone = 161; removePhone = 162; phonesNote = 163; phonesTheme = 172
    cursorStyle = 175; cursorBlink = 176; paneMute = 177; paneMuteArrows = 178; badgeReset = 179
    workspaceRowClick = 180; activeWindowOnly = 181; workspaceWeight = 182; sidebarTint = 183; snoozeWakeMode = 184
    acrossWindows = 185; autoFollow = 186; autoFollowAway = 187
    sshLinks = 189; sshLinkState = 190; sshDefaultApps = 191; sshRunIn = 192; sshContainer = 193; sshClientState = 194
    sshInstallClient = 195; sshAgentOffers = 196; sshAgentState = 197; sshEnableAgent = 198; sshInstallGuide = 199; sshAgentGuide = 200
    defaultTerminal = 201; defaultTerminalState = 202; defaultTerminalSettings = 203
    webPages = 204; webPagesClear = 205; webPagesState = 206
    # SettingsWindow.elementBase plus the element's index in InterfaceElement.allCases
    sessionName = 403; scratch = 409; overlayToggle = 411; newSession = 417; backForward = 401
}
# NativeMenu.Command's raw values, which the shell's command message (WM_APP + 21, Keys.swift) carries
$commandMessage = 0x8015; $newSessionCommand = 8; $settingsCommand = 19

function Get-Control([IntPtr]$Settings, [string]$Name) { [AgtermSettings]::GetDlgItem($Settings, $settingsIds[$Name]) }

# Open-Settings opens Settings as the menu item does, which shows General, an open one coming forward on it, then
# moves to `$Tab` with the tabs' arrow key.
function Open-Settings($Shell, [IntPtr]$Window, [string]$Tab) {
    [AgtermSettings]::PostMessageW($Window, $commandMessage, [IntPtr]$settingsCommand, [IntPtr]::Zero) | Out-Null
    $settings = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "agterm-settings") | Select-Object -First 1 } 10
    if (-not $settings) { return $null }
    # the menu item shows General first, also on an open Settings; wait for that before moving on
    if (-not (Wait-Until { [AgtermWin32]::IsWindowVisible((Get-Control $settings "directory")) } 5)) { return $null }
    $steps = [array]::IndexOf(@("general", "appearance", "interface", "language", "notifications", "agentStatus", "keyMapping", "phones", "ssh", "system"), $(if ($Tab) { $Tab } else { "general" }))
    for ($i = 0; $i -lt $steps; $i++) { Next-Tab $settings }
    $settings
}

# Send-Notification tells Settings a control changed, as the control itself does with WM_COMMAND.
function Send-Notification([IntPtr]$Settings, [string]$Name, [int]$Code) {
    $control = Get-Control $Settings $Name
    [AgtermSettings]::SendMessageW($Settings, 0x0111, [IntPtr](($Code -shl 16) -bor $settingsIds[$Name]), $control) | Out-Null
}

function Set-Row([IntPtr]$Settings, [string]$Name, [int]$Row) {
    [AgtermSettings]::SendMessageW((Get-Control $Settings $Name), 0x014E, [IntPtr]$Row, [IntPtr]::Zero) | Out-Null  # CB_SETCURSEL
    Send-Notification $Settings $Name 1  # CBN_SELCHANGE
}

function Set-Check([IntPtr]$Settings, [string]$Name, [bool]$On) {
    [AgtermSettings]::SendMessageW((Get-Control $Settings $Name), 0x00F1, [IntPtr][int]$On, [IntPtr]::Zero) | Out-Null  # BM_SETCHECK
    Send-Notification $Settings $Name 0  # BN_CLICKED
}

function Set-Text([IntPtr]$Settings, [string]$Name, [string]$Text) {
    [AgtermSettings]::SendMessageW((Get-Control $Settings $Name), 0x000C, [IntPtr]::Zero, $Text) | Out-Null  # WM_SETTEXT
}

function Set-Arrows([IntPtr]$Settings, [string]$Name, [int]$Value) {
    [AgtermSettings]::SendMessageW((Get-Control $Settings $Name), 0x0400 + 113, [IntPtr]::Zero, [IntPtr]$Value) | Out-Null  # UDM_SETPOS32
}

# Next-Tab moves to the next tab as its arrow key does, which tells Settings with TCN_SELCHANGE.
function Next-Tab([IntPtr]$Settings) {
    $tabs = [AgtermWin32]::VisibleChildren($Settings, "SysTabControl32") | Select-Object -First 1
    [AgtermSettings]::SendMessageW($tabs, 0x0100, [IntPtr]0x27, [IntPtr]::Zero) | Out-Null  # WM_KEYDOWN VK_RIGHT
    [AgtermSettings]::SendMessageW($tabs, 0x0101, [IntPtr]0x27, [IntPtr]::Zero) | Out-Null
}

# Close-Settings presses OK or Cancel and waits for the window to go.
function Close-Settings([IntPtr]$Settings, [bool]$Keep) {
    $button = if ($Keep) { 1 } else { 2 }
    [AgtermSettings]::PostMessageW($Settings, 0x0111, [IntPtr]$button, [IntPtr]::Zero) | Out-Null
    [bool](Wait-Until { -not [AgtermSettings]::IsWindow($Settings) } 10)
}

function Get-Saved([string]$State) { Get-Content (Join-Path $State "native.json") -Raw | ConvertFrom-Json }

function Find-ComboRow([IntPtr]$Settings, [string]$Name, [string]$Text) {
    [int][AgtermSettings]::SendMessageW((Get-Control $Settings $Name), 0x0158, [IntPtr]-1, $Text)  # CB_FINDSTRINGEXACT
}

# Get-TerminalBackground is the colour of the shown terminal near its bottom right, where a short session prints
# nothing, as rrggbb.
function Get-TerminalBackground([IntPtr]$Window) {
    $shot = Get-Shot $Window
    try {
        $client = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetClientRect($Window, [ref]$client) | Out-Null
        $c = $shot.Bitmap.GetPixel($shot.X + $client.Right - 40, $shot.Y + $client.Bottom - 20)
        "{0:x2}{1:x2}{2:x2}" -f $c.R, $c.G, $c.B
    } finally { $shot.Bitmap.Dispose() }
}

function Test-Colour([string]$Actual, [string]$Expected) {
    if ($Actual.Length -ne 6) { return $false }
    foreach ($i in 0, 2, 4) {
        if ([Math]::Abs([Convert]::ToInt32($Actual.Substring($i, 2), 16) - [Convert]::ToInt32($Expected.Substring($i, 2), 16)) -gt 2) { return $false }
    }
    $true
}

# Get-ControlColour is the colour Settings draws `$Dx`, `$Dy` pixels into one of its controls, as rrggbb.
function Get-ControlColour([IntPtr]$Settings, [IntPtr]$Control, [int]$Dx, [int]$Dy) {
    $shot = Get-Shot $Settings
    try {
        $window = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($Settings, [ref]$window) | Out-Null
        $rect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($Control, [ref]$rect) | Out-Null
        $c = $shot.Bitmap.GetPixel($rect.Left - $window.Left + $Dx, $rect.Top - $window.Top + $Dy)
        "{0:x2}{1:x2}{2:x2}" -f $c.R, $c.G, $c.B
    } finally { $shot.Bitmap.Dispose() }
}

# Get-PageColour is Settings' page beside Save, as rrggbb: solid in the palette, where the section list may sit on Mica.
function Get-PageColour([IntPtr]$Settings) {
    $save = [AgtermSettings]::GetDlgItem($Settings, 1)
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($save, [ref]$rect) | Out-Null
    Get-ControlColour $Settings $save -12 (($rect.Bottom - $rect.Top) / 2)
}

# Test-SettingsChrome checks Settings is drawn in the chrome palette: its page in `$Page`, and with `-Dark`
# Save in the accent and the folder field dark, where Windows draws its own controls light and grey.
function Test-SettingsChrome([IntPtr]$Settings, [string]$Page, [string]$Label, [switch]$Dark) {
    $colour = Get-PageColour $Settings
    if (-not (Test-Colour $colour $Page)) { "with $Label Settings' page is #$colour, not #$Page" }
    if (-not $Dark) { return }
    $channels = { param($c) @(0, 2, 4 | ForEach-Object { [Convert]::ToInt32($c.Substring($_, 2), 16) }) }
    $save = [AgtermSettings]::GetDlgItem($Settings, 1)
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($save, [ref]$rect) | Out-Null
    $colour = Get-ControlColour $Settings $save 12 (($rect.Bottom - $rect.Top) / 2)
    $rgb = & $channels $colour
    $spread = ($rgb | Measure-Object -Maximum).Maximum - ($rgb | Measure-Object -Minimum).Minimum
    if ($spread -lt 0x30) { "with $Label Save is drawn #$colour, not in an accent colour" }
    $field = Get-Control $Settings "customDirectory"
    [AgtermWin32]::GetWindowRect($field, [ref]$rect) | Out-Null
    $colour = Get-ControlColour $Settings $field 4 (($rect.Bottom - $rect.Top) / 2)
    if (((& $channels $colour) | Measure-Object -Average).Average -gt 0x60) { "with $Label the folder field is drawn #$colour" }
}

# Settings ▸ General's choices reach native.json and what New Session and notify do; each tab shows only its own
# controls; an appearance change previews, Cancel puts it back, OK keeps it.
$shellCases["settings"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $first = New-PowerShellSession $state
    $second = New-PowerShellSession $state @("--no-select")
    if (-not $first -or -not $second) { return @("session new failed") }
    Invoke-Ctl $state @("session", "select", "--target", $first) | Out-Null

    $settings = Open-Settings $Shell $window
    if (-not $settings) { return @("Settings did not open") }
    $failures = @()
    Save-Snapshot $Shell "settings-general" $settings
    # ChromePalette's title bar color: the default background, #0c0c0c, 42% toward black
    $failures += @(Test-SettingsChrome $settings "070707" "the default theme" -Dark)
    if ([AgtermSettings]::IsWindowEnabled((Get-Control $settings "customDirectory"))) { $failures += "the folder field is enabled before This folder" }
    Set-Row $settings "directory" 2
    if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "customDirectory"))) { $failures += "This folder left the folder field disabled" }
    Set-Text $settings "customDirectory" "C:\Windows"
    Set-Row $settings "placement" 1
    Set-Check $settings "confirmClose" $true
    Set-Check $settings "confirmQuit" $false
    Set-Check $settings "undoClose" $false
    Set-Check $settings "rightClickPastes" $true
    Set-Arrows $settings "scrollArrows" 7
    Next-Tab $settings
    $consolas = Find-ComboRow $settings "fontFamily" "Consolas"
    if ($consolas -lt 0) { $failures += "the font list lacks Consolas" } else { Set-Row $settings "fontFamily" $consolas }
    Set-Arrows $settings "sizeArrows" 14
    Send-Notification $settings "size" 0x0300  # EN_CHANGE
    Set-Row $settings "sidebarDensity" 1
    Set-Arrows $settings "sidebarFontArrows" 16
    Set-Arrows $settings "interfaceFontArrows" 15
    $appearanceShown = [AgtermWin32]::IsWindowVisible((Get-Control $settings "theme"))
    $generalHidden = -not [AgtermWin32]::IsWindowVisible((Get-Control $settings "directory"))
    if (-not ($appearanceShown -and $generalHidden)) { $failures += "the Appearance tab shows theme $appearanceShown, hides General $generalHidden" }
    Save-Snapshot $Shell "settings-appearance" $settings
    if ((Open-Settings $Shell $window "notifications") -ne $settings) { $failures += "Settings… on an open Settings opened another window" }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "banners"))) { $failures += "the Notifications tab is not shown" }
    if ([AgtermWin32]::IsWindowVisible((Get-Control $settings "theme"))) { $failures += "the Notifications tab left the Appearance tab shown" }
    Save-Snapshot $Shell "settings-notifications" $settings
    Set-Check $settings "banners" $false
    Set-Check $settings "attentionIndicator" $true
    if ([AgtermSettings]::IsWindowEnabled((Get-Control $settings "sound"))) { $failures += "turning banners off left the sound choice enabled" }
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }

    $saved = Get-Saved $state
    $general = $saved.general
    $expected = [ordered]@{ newSessionDirectory = "custom"; newSessionCustomDirectory = "C:\Windows"; newSessionPlacement = "afterCurrent"
                            confirmCloseSession = $true; confirmQuit = $false; undoClose = $false; rightClickPastes = $true
                            scrollLines = 7 }
    foreach ($key in $expected.Keys) {
        if ($general.$key -ne $expected[$key]) { $failures += "native.json general.$key is '$($general.$key)', not '$($expected[$key])'" }
    }
    if ($saved.interface.sidebarDensity -ne "compact") { $failures += "native.json keeps sidebarDensity '$($saved.interface.sidebarDensity)'" }
    $treeDensity = (Invoke-Ctl $state @("tree")).result.tree.sidebarDensity
    if ($treeDensity -ne "compact") { $failures += "tree reports sidebarDensity '$treeDensity'" }
    Save-Snapshot $Shell "sidebar-compact"
    if ((Invoke-Ctl $state @("sidebar", "density", "default")).result.text -ne "default") { $failures += "sidebar density default did not answer default" }
    if ((Get-Saved $state).interface.sidebarDensity) { $failures += "sidebar density default left native.json compact" }
    if ($saved.notifications.banners -ne $false) { $failures += "native.json keeps banners '$($saved.notifications.banners)'" }
    if ($saved.notifications.attentionIndicator -ne $true) { $failures += "native.json keeps attentionIndicator '$($saved.notifications.attentionIndicator)'" }
    Save-Snapshot $Shell "attention-indicator-idle"
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $first) | Out-Null
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "attention-indicator-blocked"
    Invoke-Ctl $state @("session", "status", "idle", "--target", $first) | Out-Null
    if ($saved.appearance.fontFamily -ne "Consolas" -or $saved.fontPoints -ne 14) {
        $failures += "native.json keeps font '$($saved.appearance.fontFamily)' at $($saved.fontPoints)"
    }
    if ($saved.appearance.sidebarFontSize -ne 16 -or $saved.appearance.interfaceFontSize -ne 15) {
        $failures += "native.json keeps sidebar font $($saved.appearance.sidebarFontSize) and palette font $($saved.appearance.interfaceFontSize)"
    }
    # macOS's sidebar row: the font size plus 15, in pixels at 96 DPI
    # an entry without an info line is one row
    $rowHeight = [int](@(Get-SidebarEntries (Get-SidebarView $window) | ? { -not $_.Info } | % { $_.Rect.Height } | Sort-Object)[0])
    $expectedRow = [int][Math]::Round(31 * [AgtermWin32]::GetDpiForWindow($window) / 96)
    if ([Math]::Abs($rowHeight - $expectedRow) -gt 1) { $failures += "a 16 px sidebar font left rows $rowHeight px high, not $expectedRow" }
    $sizes = @((Get-SessionNodes $state).fontSize | Select-Object -Unique)
    if ($sizes.Count -ne 1 -or $sizes[0] -ne 14) { $failures += "tree reports font sizes $($sizes -join ', ')" }

    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$newSessionCommand, [IntPtr]::Zero) | Out-Null
    $order = Wait-Until { $ids = @((Get-SessionNodes $state).id); if ($ids.Count -eq 3) { , $ids } } 15
    if (-not $order) {
        $failures += "New Session did not add a session"
    } else {
        $added = $order[1]
        if ($order[0] -ne $first -or $order[2] -ne $second) { $failures += "New Session did not land after the selected session: $($order -join ', ')" }
        elseif (-not (Wait-Until { (Get-Node $state $added).cwd -eq "/C:/Windows" } 30)) { $failures += "New Session started in '$((Get-Node $state $added).cwd)'" }
    }
    $note = Invoke-Ctl $state @("notify", "--target", $second, "built")
    if ("$($note.result.text)" -notmatch "is off") { $failures += "notify with banners off replied $($note | ConvertTo-Json -Compress)" }

    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return $failures + @("Settings… did not open Settings again") }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "theme"))) { $failures += "the Appearance tab is not shown" }
    $dracula = Find-ComboRow $settings "theme" "Dracula"
    if ($dracula -lt 0) { return $failures + @("the theme list lacks Dracula") }
    Set-Row $settings "theme" $dracula
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "settings-preview"
    # the preview recolors Settings too: Dracula's #282a36 42% toward black
    $failures += @(Test-SettingsChrome $settings "17181f" "Dracula previewed")
    Close-Settings $settings $false | Out-Null
    if ((Invoke-Ctl $state @("theme", "list")).result.theme -or (Get-Saved $state).appearance.theme) { $failures += "Cancel kept the previewed theme" }
    $settings = Open-Settings $Shell $window "appearance"
    Set-Row $settings "theme" (Find-ComboRow $settings "theme" "Dracula")
    Close-Settings $settings $true | Out-Null
    if ((Invoke-Ctl $state @("theme", "list")).result.theme -ne "Dracula") { $failures += "OK did not keep Dracula" }
    $background = Get-TerminalBackground $window
    if (-not (Test-Colour $background "282a36")) { $failures += "with Dracula kept the terminal is #$background, not #282a36" }
    Save-Snapshot $Shell "settings-kept"
    $failures
}

$personalize = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"

# Set-AppMode switches Windows' app mode and tells the window, as Windows does with WM_SETTINGCHANGE.
function Set-AppMode([IntPtr]$Window, [bool]$Light) {
    Set-ItemProperty $personalize -Name AppsUseLightTheme -Value ([int]$Light) -Type DWord
    [AgtermSettings]::SendMessageW($Window, 0x001A, [IntPtr]::Zero, "ImmersiveColorSet") | Out-Null
}

# With Follow Windows light and dark mode on, the dark theme draws while Windows is dark and the light one while it is
# light. It changes the desktop's app mode, so it runs on CI's runner only, putting the mode back after.
$shellCases["settings-system-theme"] = {
    param($Shell)
    if ($env:GITHUB_ACTIONS -ne "true") {
        Note "skipped: it switches Windows' app mode, which only CI's runner may have changed"
        return @()
    }
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session did not start") }
    $before = (Get-ItemProperty $personalize -Name AppsUseLightTheme -ErrorAction SilentlyContinue).AppsUseLightTheme
    $failures = @()
    try {
        Set-AppMode $window $true
        $settings = Open-Settings $Shell $window "appearance"
        if (-not $settings) { return @("Settings did not open") }
        Set-Row $settings "theme" (Find-ComboRow $settings "theme" "Dracula")
        Set-Check $settings "follows" $true
        if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "darkTheme"))) { $failures += "following left the dark theme list disabled" }
        Set-Row $settings "darkTheme" (Find-ComboRow $settings "darkTheme" "Nord")
        Close-Settings $settings $true | Out-Null
        $list = (Invoke-Ctl $state @("theme", "list")).result
        if (-not $list.sync -or $list.light -ne "Dracula" -or $list.dark -ne "Nord" -or $list.theme -ne "Dracula") {
            $failures += "in light mode theme list is $($list | Select-Object theme, light, dark, sync | ConvertTo-Json -Compress)"
        }
        $light = Get-TerminalBackground $window
        if (-not (Test-Colour $light "282a36")) { $failures += "in light mode the terminal is #$light, not Dracula's #282a36" }
        Save-Snapshot $Shell "system-light"
        Set-AppMode $window $false
        if (-not (Wait-Until { (Invoke-Ctl $state @("theme", "list")).result.theme -eq "Nord" } 10)) { $failures += "dark mode did not make Nord the theme" }
        Start-Sleep -Milliseconds 500
        $dark = Get-TerminalBackground $window
        if (-not (Test-Colour $dark "2e3440")) { $failures += "in dark mode the terminal is #$dark, not Nord's #2e3440" }
        Save-Snapshot $Shell "system-dark"
    } finally {
        if ($null -ne $before) { Set-AppMode $window ([bool]$before) } else { Remove-ItemProperty $personalize -Name AppsUseLightTheme -ErrorAction SilentlyContinue }
    }
    $failures
}

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermContrast {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct HighContrast { public int Size; public int Flags; public IntPtr Scheme; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool SystemParametersInfoW(uint action, uint size, ref HighContrast value, uint flags);
    [DllImport("user32.dll")] public static extern int GetSysColor(int index);
    public static bool On() {
        var value = new HighContrast { Size = Marshal.SizeOf(typeof(HighContrast)) };
        return SystemParametersInfoW(0x0042, (uint)value.Size, ref value, 0) && (value.Flags & 1) != 0;  // SPI_GETHIGHCONTRAST
    }
    // Set turns High Contrast on with Windows' own scheme or off, telling every window (SPIF_SENDCHANGE)
    public static bool Set(bool on) {
        var value = new HighContrast { Size = Marshal.SizeOf(typeof(HighContrast)), Flags = on ? 1 : 0 };
        return SystemParametersInfoW(0x0043, (uint)value.Size, ref value, 0x2);  // SPI_SETHIGHCONTRAST
    }
}
'@

# High Contrast's colors replace the palette in Settings, the palettes and the sidebar while it is on, and the palette
# comes back when it goes off (#285). It changes the desktop, so it runs on CI's runner only.
$shellCases["settings-high-contrast"] = {
    param($Shell)
    if ($env:GITHUB_ACTIONS -ne "true") {
        Note "skipped: it switches Windows' High Contrast, which only CI's runner may have changed"
        return @()
    }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    if ([AgtermContrast]::On()) { return @("High Contrast was already on") }
    $failures = @()
    try {
        [AgtermContrast]::Set($true) | Out-Null
        if (-not (Wait-Until { [AgtermContrast]::On() } 20)) {
            Note "skipped: the runner did not turn High Contrast on"
            return @()
        }
        Start-Sleep -Seconds 2
        $c = [AgtermContrast]::GetSysColor(5)  # COLOR_WINDOW, 0x00BBGGRR
        $window5 = "{0:x2}{1:x2}{2:x2}" -f ($c -band 0xFF), (($c -shr 8) -band 0xFF), (($c -shr 16) -band 0xFF)
        Note "High Contrast's window colour is #$window5"
        $settings = Open-Settings $Shell $window "appearance"
        if (-not $settings) { return @("Settings did not open under High Contrast") }
        $failures += Test-SettingsChrome $settings $window5 "High Contrast"
        Save-Snapshot $Shell "high-contrast-settings" $settings
        Save-Snapshot $Shell "high-contrast-window"
        Close-Settings $settings $false | Out-Null
    } finally {
        [AgtermContrast]::Set($false) | Out-Null
        Wait-Until { -not [AgtermContrast]::On() } 20 | Out-Null
    }
    Start-Sleep -Seconds 2
    $settings = Open-Settings $Shell $window "appearance"
    if ($settings) {
        if ((Get-PageColour $settings) -eq $window5) { $failures += "Settings kept High Contrast's #$window5 after it went off" }
        Save-Snapshot $Shell "high-contrast-off-settings" $settings
        Close-Settings $settings $false | Out-Null
    }
    $failures
}

# Get-Shade is how light a window's pixel is, 0 to 255: `$Dx`, `$Dy` from its client's top left. `-Screen` reads the
# desktop, for a menu, which PrintWindow does not draw.
function Get-Shade([IntPtr]$Window, [int]$Dx, [int]$Dy, [switch]$Screen) {
    if ($Screen) {
        $at = Get-ScreenPoint $Window $Dx $Dy
        $bitmap = New-Object System.Drawing.Bitmap 1, 1
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.CopyFromScreen($at.X, $at.Y, 0, 0, $bitmap.Size)
            $c = $bitmap.GetPixel(0, 0)
            return [int](($c.R + $c.G + $c.B) / 3)
        } finally { $graphics.Dispose(); $bitmap.Dispose() }
    }
    $shot = Get-Shot $Window
    try {
        $c = $shot.Bitmap.GetPixel($shot.X + $Dx, $shot.Y + $Dy)
        [int](($c.R + $c.G + $c.B) / 3)
    } finally { $shot.Bitmap.Dispose() }
}

# Under a light theme menus, cards and the sidebar are light; Always dark terminal and title bar keeps the terminal and
# the title bar dark without changing them, and theme.set's --always-dark sets what theme list reads back (#286).
$shellCases["settings-always-dark"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $processId = $Shell.Process.Id
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session did not start") }
    $failures = @()
    $bar = Get-Bar $window
    $titleX = [int](($bar.Title[0] + $bar.Title[1]) / 2)

    # Test-Light opens Session and checks the menu is light, then the terminal and title bar are `$Dark` or not
    function Test-Light([string]$Label, [bool]$Dark) {
        $out = @()
        Send-Click $window (Get-Centre $bar "session") $bar.MenuMiddle
        $menu = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
        if (-not $menu) { return @("$Label Session opened no menu") }
        Save-ScreenSnapshot $Shell "always-dark-$Label-menu"
        $rect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($menu, [ref]$rect) | Out-Null
        $shade = Get-Shade $menu ([int](($rect.Right - $rect.Left) / 2)) 2 -Screen
        if ($shade -lt 0x90) { $out += "$Label the Session menu is dark ($shade) under a light theme" }
        Send-Escape $menu
        Wait-Until { [AgtermWin32]::Visible($processId, "#32768").Count -eq 0 } 5 | Out-Null
        $terminal = Get-TerminalBackground $window
        $terminalShade = ([Convert]::ToInt32($terminal.Substring(0, 2), 16) + [Convert]::ToInt32($terminal.Substring(2, 2), 16) + [Convert]::ToInt32($terminal.Substring(4, 2), 16)) / 3
        if (($terminalShade -lt 0x60) -ne $Dark) { $out += "$Label the terminal is #$terminal" }
        $title = Get-Shade $window $titleX 2
        if (($title -lt 0x60) -ne $Dark) { $out += "$Label the title bar is $title" }
        Save-Snapshot $Shell "always-dark-$Label-window"
        $out
    }

    try {
        Invoke-Ctl $state @("theme", "set", "Atom One Light", "--always-dark", "off") | Out-Null
        Start-Sleep -Milliseconds 500
        $failures += Test-Light "off" $false

        $settings = Open-Settings $Shell $window "appearance"
        if (-not $settings) { return $failures + @("Settings did not open") }
        if ([AgtermSettings]::IsWindowEnabled((Get-Control $settings "darkTheme"))) { $failures += "the dark theme list is enabled before either toggle" }
        Set-Check $settings "alwaysDark" $true
        if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "darkTheme"))) { $failures += "Always dark left the dark theme list disabled" }
        Set-Row $settings "darkTheme" (Find-ComboRow $settings "darkTheme" "Dracula")
        Start-Sleep -Milliseconds 300
        Save-Snapshot $Shell "always-dark-settings" $settings
        $page = Get-PageColour $settings
        if ((([Convert]::ToInt32($page.Substring(0, 2), 16) + [Convert]::ToInt32($page.Substring(2, 2), 16) + [Convert]::ToInt32($page.Substring(4, 2), 16)) / 3) -lt 0x90) {
            $failures += "under Always dark Settings' page is #$page, not the light theme's"
        }
        Close-Settings $settings $true | Out-Null

        $list = (Invoke-Ctl $state @("theme", "list")).result
        if ($list.alwaysDark -ne $true -or $list.theme -ne "Atom One Light" -or $list.dark -ne "Dracula") {
            $failures += "after Settings theme list is $($list | Select-Object theme, dark, alwaysDark | ConvertTo-Json -Compress)"
        }
        if (-not (Test-Colour (Get-TerminalBackground $window) "282a36")) { $failures += "Always dark did not draw the terminal in Dracula" }
        $failures += Test-Light "on" $true
        if ((Get-Saved $state).appearance.alwaysDark -ne $true) { $failures += "native.json does not keep alwaysDark" }

        $off = (Invoke-Ctl $state @("theme", "set", "--always-dark", "off")).result
        if ($off.alwaysDark -ne $false -or $off.light -ne "Atom One Light") { $failures += "--always-dark off read back $($off | ConvertTo-Json -Compress)" }
        Start-Sleep -Milliseconds 500
        $failures += Test-Light "off-again" $false
    } finally {
        Invoke-Ctl $state @("theme", "set", "--always-dark", "off") | Out-Null
        Invoke-Ctl $state @("theme", "set") | Out-Null
    }
    $failures
}

# Install-Skill presses Install Agent Skill… and returns the message box's text after closing it.
function Install-Skill($Shell, [IntPtr]$Settings) {
    # posted: the message box runs its own loop inside the click
    [AgtermSettings]::PostMessageW($Settings, 0x0111, [IntPtr]$settingsIds.installSkill, (Get-Control $Settings "installSkill")) | Out-Null
    $box = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $box) { return $null }
    $text = [AgtermWin32]::TextOf([AgtermSettings]::GetDlgItem($box, 0xFFFF))
    Save-Snapshot $Shell "skill-report" $box
    [AgtermWin32]::PostMessageW($box, 0x0111, [IntPtr]1, [IntPtr]::Zero) | Out-Null
    Wait-Until { -not [AgtermSettings]::IsWindow($box) } 5 | Out-Null
    $text
}

$shellCases["agent-skill"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    # an isolated instance installs under its state folder, never the user's own agents
    $agents = Join-Path $Shell.State "agent-home"
    $mine = Join-Path $agents ".codex\skills\agterm\SKILL.md"
    New-Item -ItemType Directory -Force (Split-Path $mine), (Join-Path $agents ".claude") | Out-Null
    [IO.File]::WriteAllText($mine, "# mine")
    $settings = Open-Settings $Shell $window "agentStatus"
    if (-not $settings) { return @("Settings did not open on Agent Status") }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "installSkill"))) { return @("Agent Status shows no Install Agent Skill button") }
    Save-Snapshot $Shell "agent-status" $settings
    $failures = @()
    foreach ($run in @("first", "again")) {
        Note "install the skill ($run)"
        $text = Install-Skill $Shell $settings
        if (-not $text) { return $failures + @("the $run install showed no report") }
        $installed = Join-Path $agents ".claude\skills\agterm\SKILL.md"
        if (-not (Test-Path $installed) -or -not (Select-String -Quiet -SimpleMatch "<!-- agterm-skill -->" $installed)) {
            $failures += "the $run install left no marked SKILL.md for Claude Code"
        }
        if ($text -notmatch "Claude Code: .*\\\.claude\\skills\\agterm") { $failures += "the $run report names no Claude Code folder: $text" }
        if ($text -notmatch "Codex: a different 'agterm' skill") { $failures += "the $run report does not say the user's Codex skill was kept: $text" }
        if ((Get-Content -Raw $mine) -ne "# mine") { $failures += "the $run install changed the user's own Codex skill" }
    }
    if (-not (Close-Settings $settings $false)) { $failures += "Settings did not close" }
    $failures
}

# Settings ▸ Language lists Same as Windows then the bundled languages; a choice reaches native.json, and Same as Windows clears it
$shellCases["settings-language"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $settings = Open-Settings $Shell $window "language"
    if (-not $settings) { return @("Settings did not open on Language") }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "language"))) { return @("the Language tab shows no language list") }
    Save-Snapshot $Shell "settings-language" $settings
    $failures = @()
    $english = Find-ComboRow $settings "language" "English"
    if ($english -ne 1) { $failures += "English is row $english of the language list, not row 1 after Same as Windows" }
    Set-Row $settings "language" 1
    if (-not (Close-Settings $settings $true)) { return $failures + @("Save did not close Settings") }
    $language = (Get-Saved $Shell.State).general.language
    if ($language -ne "en") { $failures += "native.json keeps language '$language' after choosing English, not 'en'" }
    $settings = Open-Settings $Shell $window "language"
    if (-not $settings) { return $failures + @("Settings did not open on Language again") }
    Set-Row $settings "language" 0
    if (-not (Close-Settings $settings $true)) { return $failures + @("Save did not close Settings the second time") }
    $language = (Get-Saved $Shell.State).general.language
    if ($null -ne $language) { $failures += "native.json keeps language '$language' after Same as Windows" }
    $failures
}

# Get-SoundLines are the log's played status sounds.
function Get-SoundLines([string]$State) {
    @(Get-Content (Join-Path $State "agterm-win.log") -Encoding UTF8 -ErrorAction SilentlyContinue | ? { $_ -match " status sound " })
}

# Agent Status' Blocked sound reaches native.json, and a local session going blocked plays it once; a status's own
# sound plays as its Windows counterpart and an unknown one is refused (#157)
$shellCases["status-sound"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $settings = Open-Settings $Shell $window "agentStatus"
    if (-not $settings) { return @("Settings did not open on Agent Status") }
    $row = Find-ComboRow $settings "blockedSound" "Reminder"
    if ($row -lt 1) { return @("Blocked sound lists no Reminder") }
    Set-Row $settings "blockedSound" $row
    Save-Snapshot $Shell "blocked-sound" $settings
    if (-not (Close-Settings $settings $true)) { return @("Settings did not close") }
    $failures = @()
    if ((Get-Saved $state).blockedStatusSound -ne "Reminder") { $failures += "native.json keeps blockedStatusSound '$((Get-Saved $state).blockedStatusSound)'" }

    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return $failures + @("the session never reached its prompt") }
    $before = (Get-SoundLines $state).Count
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $id) | Out-Null
    $lines = @(Get-SoundLines $state | Select-Object -Skip $before)
    if ($lines.Count -ne 1 -or $lines[0] -notmatch "status sound Reminder as Notification\.Reminder from session\.status") {
        $failures += "going blocked twice logged: $($lines -join ' | ')"
    }
    Invoke-Ctl $state @("session", "status", "completed", "--sound", "Glass", "--target", $id) | Out-Null
    if (-not (Wait-Until { Get-SoundLines $state | ? { $_ -match "status sound Glass as Notification\.Default from session\.status" } } 5)) {
        $failures += "a macOS sound name logged no Windows sound: $((Get-SoundLines $state) -join ' | ')"
    }
    $refused = Invoke-Ctl $state @("session", "status", "active", "--sound", "Gong", "--target", $id)
    if ($refused.ok -or $refused.error -notmatch "^unknown sound: Gong .*Reminder") { $failures += "an unknown sound replied $($refused | ConvertTo-Json -Compress)" }
    if ((Get-Node $state $id).status -ne "completed") { $failures += "the refused sound changed the status to $((Get-Node $state $id).status)" }
    $failures
}

# Settings ▸ Notifications ▸ Notification sound and Badge reset (#815): the sound picker lists None, Default and Windows'
# toast sounds and native.json keeps the Mac's notificationSoundName and badgeReset. With On Enter a key typed into a
# session leaves its unseen count and Enter clears it; `session type` clears nothing, as on a Mac. Settings in front
# puts the window behind, so a note to the session in view counts.
$shellCases["settings-badge-reset"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $rowOf = { param($settings, $name) [int][AgtermSettings]::SendMessageW((Get-Control $settings $name), 0x0147, [IntPtr]::Zero, [IntPtr]::Zero) }  # CB_GETCURSEL
    $settings = Open-Settings $Shell $window "notifications"
    if (-not $settings) { return @("Settings did not open") }
    if ((& $rowOf $settings "sound") -ne 1) { $failures += "the sound picker starts at row $(& $rowOf $settings 'sound'), not Default" }
    if ((& $rowOf $settings "badgeReset") -ne 0) { $failures += "Badge reset starts at row $(& $rowOf $settings 'badgeReset'), not On first key" }
    if ((Find-ComboRow $settings "sound" "None") -ne 0) { $failures += "the sound picker's first row is not None" }
    $mail = Find-ComboRow $settings "sound" "Mail"
    if ($mail -lt 2) { $failures += "the sound picker lacks Mail" } else { Set-Row $settings "sound" $mail }
    Set-Row $settings "badgeReset" 1  # On Enter
    Save-Snapshot $Shell "settings-notification-sound" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    $saved = (Get-Saved $state).notifications
    if ($saved.notificationSoundName -ne "Mail" -or $saved.badgeReset -ne "enter" -or $saved.sound -ne $true) {
        $failures += "native.json keeps sound $($saved.sound) '$($saved.notificationSoundName)', badgeReset '$($saved.badgeReset)'"
    }

    $settings = Open-Settings $Shell $window "notifications"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    Invoke-Ctl $state @("notify", "--target", $id, "behind") | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).unseen -eq 1 } 5)) { $failures += "a note with Settings in front left unseen '$((Get-Node $state $id).unseen)'" }
    Close-Settings $settings $false | Out-Null
    $pane = [AgtermWin32]::VisibleChildren($window, "agterm-native") | Select-Object -First 1
    if (-not $pane) { return $failures + @("no shown pane") }
    # a comment, so the line Enter runs prints nothing
    Invoke-Ctl $state @("session", "type", "--target", $id, "#") | Out-Null
    [AgtermSettings]::PostMessageW($pane, 0x0102, [IntPtr][int][char]'#', [IntPtr]1) | Out-Null  # WM_CHAR
    Start-Sleep -Milliseconds 500
    if ((Get-Node $state $id).unseen -ne 1) { $failures += "a typed key under On Enter left unseen '$((Get-Node $state $id).unseen)', not 1" }
    Save-Snapshot $Shell "badge-reset-key-kept"
    [AgtermSettings]::PostMessageW($pane, 0x0102, [IntPtr]0x0D, [IntPtr]1) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).unseen } 5)) { $failures += "Enter under On Enter left unseen '$((Get-Node $state $id).unseen)'" }
    Save-Snapshot $Shell "badge-reset-enter-cleared"
    $failures
}

# Get-HexBrightness sums an rrggbb colour's channels; wsl-cases.ps1 has its own Get-Brightness for a Color
function Get-HexBrightness([string]$Colour) { (0, 2, 4 | % { [Convert]::ToInt32($Colour.Substring($_, 2), 16) } | Measure-Object -Sum).Sum }

# Get-SidebarColour is the drawn sidebar's background near its bottom left, below the last entry, as rrggbb.
function Get-SidebarColour([IntPtr]$Window) {
    $view = Get-SidebarView $Window
    if (-not $view) { return "" }
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($view, [ref]$rect) | Out-Null
    Get-ControlColour $Window $view 6 ($rect.Bottom - $rect.Top - 6)
}

# Settings ▸ Appearance ▸ Workspace name weight and Sidebar tint (#816): native.json keeps the Mac's
# sidebarWorkspaceWeight and sidebarBackgroundShift, Darker 3 darkens the sidebar, and the defaults store nothing.
$shellCases["settings-sidebar-look"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $dev = (Invoke-Ctl $state @("workspace", "new", "dev")).result.id
    if (-not $dev -or -not (New-PowerShellSession $state @("--workspace", $dev))) { return @("the case's workspace and session were not made") }
    Start-Sleep -Milliseconds 500
    $before = Get-SidebarColour $window
    Save-Snapshot $Shell "sidebar-look-default"
    $rowOf = { param($settings, $name) [int][AgtermSettings]::SendMessageW((Get-Control $settings $name), 0x0147, [IntPtr]::Zero, [IntPtr]::Zero) }  # CB_GETCURSEL
    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return @("Settings did not open") }
    if ((& $rowOf $settings "workspaceWeight") -ne 2) { $failures += "Workspace name weight starts at row $(& $rowOf $settings 'workspaceWeight'), not Medium" }
    if ((& $rowOf $settings "sidebarTint") -ne 5) { $failures += "Sidebar tint starts at row $(& $rowOf $settings 'sidebarTint'), not None" }
    if ((Find-ComboRow $settings "sidebarTint" "Darker 3") -ne 8) { $failures += "Sidebar tint does not list Darker 3 at row 8" }
    Set-Row $settings "workspaceWeight" 4  # Bold
    Set-Row $settings "sidebarTint" 8      # Darker 3
    Save-Snapshot $Shell "settings-workspace-weight-tint" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    $saved = (Get-Saved $state).appearance
    if ($saved.sidebarWorkspaceWeight -ne "bold" -or $saved.sidebarBackgroundShift -ne 8) {
        $failures += "native.json keeps sidebarWorkspaceWeight '$($saved.sidebarWorkspaceWeight)', sidebarBackgroundShift '$($saved.sidebarBackgroundShift)'"
    }
    Start-Sleep -Milliseconds 500
    $after = Get-SidebarColour $window
    if (-not $before -or -not $after -or (Get-HexBrightness $after) -ge (Get-HexBrightness $before)) { $failures += "Darker 3 left the sidebar #$after, from #$before" }
    Save-Snapshot $Shell "sidebar-look-bold-darker"

    $settings = Open-Settings $Shell $window "appearance"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    if ((& $rowOf $settings "workspaceWeight") -ne 4 -or (& $rowOf $settings "sidebarTint") -ne 8) { $failures += "Settings reopened without Bold and Darker 3" }
    Set-Row $settings "workspaceWeight" 2
    Set-Row $settings "sidebarTint" 5
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings again") }
    $saved = (Get-Saved $state).appearance
    if ($null -ne $saved.sidebarWorkspaceWeight -or $null -ne $saved.sidebarBackgroundShift) { $failures += "the defaults kept '$($saved.sidebarWorkspaceWeight)', '$($saved.sidebarBackgroundShift)'" }
    Start-Sleep -Milliseconds 500
    $reset = Get-SidebarColour $window
    if (-not (Test-Colour $reset $before)) { $failures += "None left the sidebar #$reset, not #$before" }

    # agtermctl sidebar workspace-weight is the same setting from the control socket, read back by tree
    $set = Invoke-Ctl $state @("sidebar", "workspace-weight", "semibold")
    if (-not $set.ok -or $set.result.text -ne "semibold") { $failures += "sidebar workspace-weight replied $($set | ConvertTo-Json -Compress)" }
    if ((Invoke-Ctl $state @("tree")).result.tree.sidebarWorkspaceWeight -ne "semibold") { $failures += "tree does not read back semibold" }
    if ((Get-Saved $state).appearance.sidebarWorkspaceWeight -ne "semibold") { $failures += "native.json did not keep the socket's semibold" }
    Invoke-Ctl $state @("sidebar", "workspace-weight", "medium") | Out-Null
    $failures
}

# Settings ▸ General ▸ Click a workspace row to expand or collapse (#816): on by default, as on macOS, a click on a
# workspace's name folds it once the double-click time passes and another unfolds it; off, the click only takes the
# keyboard, and native.json keeps the Mac's workspaceRowClickExpands false.
$shellCases["settings-workspace-row-click"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $dev = (Invoke-Ctl $state @("workspace", "new", "dev")).result.id
    if (-not $dev -or -not (New-PowerShellSession $state @("--workspace", $dev))) { return @("the case's workspace and session were not made") }
    Start-Sleep -Milliseconds 500
    $collapsed = { [bool]@((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $dev })[0].collapsed }
    $clickDev = {
        $view = Get-SidebarView $window
        $entry = @(Get-SidebarEntries $view | ? { $_.Name -eq "dev" -or $_.Name -like "*dev" })[0]
        if (-not $entry) { return $false }
        $point = [AgtermSidebarKeys]::ToClient($view, [int]($entry.Rect.X + 60), [int]($entry.Rect.Y + $entry.Rect.Height / 2))
        Click-Bar $view $point.X $point.Y
        $true
    }
    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return @("Settings did not open") }
    if (-not [AgtermSettings]::SendMessageW((Get-Control $settings "workspaceRowClick"), 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero).ToInt32()) {  # BM_GETCHECK
        $failures += "Click a workspace row starts off"
    }
    Save-Snapshot $Shell "settings-workspace-row-click" $settings
    Close-Settings $settings $false | Out-Null

    if (-not (& $clickDev)) { return $failures + @("the sidebar lists no dev row") }
    if (-not (Wait-Until { & $collapsed } 3)) { $failures += "a click on dev's row did not fold it" }
    Save-Snapshot $Shell "row-click-folded"
    & $clickDev | Out-Null
    if (-not (Wait-Until { -not (& $collapsed) } 3)) { $failures += "a second click on dev's row did not unfold it" }

    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    Set-Check $settings "workspaceRowClick" $false
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    if ((Get-Saved $state).general.workspaceRowClickExpands -ne $false) { $failures += "native.json keeps workspaceRowClickExpands '$((Get-Saved $state).general.workspaceRowClickExpands)'" }
    & $clickDev | Out-Null
    Start-Sleep -Milliseconds 1500
    if (& $collapsed) { $failures += "with the setting off a click on dev's row folded it" }
    Save-Snapshot $Shell "row-click-off-kept"
    $failures
}

# Settings ▸ Interface ▸ Sidebar ▸ Active window only (#816): with two windows open only the frontmost shows its sidebar,
# activating the other moves it there, and native.json keeps the Mac's autoHideSidebarInactiveWindows.
$shellCases["settings-active-window-only"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $settings = Open-Settings $Shell $window "interface"
    if (-not $settings) { return @("Settings did not open") }
    Set-Check $settings "activeWindowOnly" $true
    Save-Snapshot $Shell "settings-active-window-only" $settings
    if (-not (Close-Settings $settings $true)) { return @("OK did not close Settings") }
    if ((Get-Saved $state).interface.autoHideSidebarInactiveWindows -ne $true) {
        $failures += "native.json keeps autoHideSidebarInactiveWindows '$((Get-Saved $state).interface.autoHideSidebarInactiveWindows)'"
    }
    if (-not (Get-SidebarView $window)) { $failures += "a lone window hid its sidebar" }

    $made = Invoke-Ctl $state @("window", "new", "second")
    if (-not $made.ok) { return $failures + @("window new replied $($made | ConvertTo-Json -Compress)") }
    $second = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "agterm-shell") | ? { $_ -ne $window } | Select-Object -First 1 } 10
    if (-not $second) { return $failures + @("window new put no second window on screen") }
    if (-not (Wait-Until { (Get-SidebarView $second) -and -not (Get-SidebarView $window) } 5)) {
        $failures += "with the second window in front the sidebars show: first $([bool](Get-SidebarView $window)), second $([bool](Get-SidebarView $second))"
    }
    Save-Snapshot $Shell "active-only-second-front" $second
    Save-Snapshot $Shell "active-only-first-behind" $window

    Invoke-Ctl $state @("window", "select", "window 1") | Out-Null
    if (-not (Wait-Until { (Get-SidebarView $window) -and -not (Get-SidebarView $second) } 5)) {
        Bring-Front $window | Out-Null
        if (-not (Wait-Until { (Get-SidebarView $window) -and -not (Get-SidebarView $second) } 5)) {
            $failures += "with the first window in front the sidebars show: first $([bool](Get-SidebarView $window)), second $([bool](Get-SidebarView $second))"
        }
    }
    Save-Snapshot $Shell "active-only-first-front" $window
    Invoke-Ctl $state @("window", "close", $made.result.id) | Out-Null
    if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($second) } 10)) { $failures += "the second window did not close" }
    if (-not (Get-SidebarView $window)) { $failures += "the window left alone did not show its sidebar" }
    $failures
}

# Settings ▸ Interface hides title-bar and sidebar elements, as macOS's tab does, and keeps the choices in native.json
$shellCases["settings-interface"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $footerNew = [AgtermSettings]::GetDlgItem($window, $newSessionCommand)
    if (-not [AgtermWin32]::IsWindowVisible($footerNew)) { $failures += "the sidebar's New Session button is hidden before Settings" }
    $settings = Open-Settings $Shell $window "interface"
    if (-not $settings) { return $failures + @("Settings did not open") }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "scratch"))) { $failures += "the Interface tab is not shown" }
    $checked = { param($name) [int][AgtermSettings]::SendMessageW((Get-Control $settings $name), 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero) -eq 1 }  # BM_GETCHECK
    if (-not (& $checked "scratch") -or (& $checked "overlayToggle")) { $failures += "the toggles do not start at macOS's defaults" }
    Save-Snapshot $Shell "settings-interface" $settings
    Set-Check $settings "scratch" $false
    Set-Check $settings "sessionName" $false
    Set-Check $settings "newSession" $false
    Set-Check $settings "overlayToggle" $true
    Set-Row $settings "sessionInfo" 2
    Set-Row $settings "quickSize" 1
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }

    $interface = (Get-Saved $state).interface
    if ((@($interface.hiddenInterfaceElements) -join ",") -ne "newSession,scratch,sessionName") {
        $failures += "native.json hides '$(@($interface.hiddenInterfaceElements) -join ",")'"
    }
    if ((@($interface.shownInterfaceElements) -join ",") -ne "overlayToggle") { $failures += "native.json shows '$(@($interface.shownInterfaceElements) -join ",")'" }
    if ($interface.sessionInfoDisplay -ne "off") { $failures += "native.json keeps session info '$($interface.sessionInfoDisplay)'" }
    if (-not $interface.quickTerminalSizePercent) { $failures += "native.json keeps no quick terminal size" }
    if (-not (Wait-Until { -not [AgtermWin32]::IsWindowVisible($footerNew) } 5)) { $failures += "the sidebar's New Session button is still shown" }
    Save-Snapshot $Shell "interface-applied"
    $failures
}

# Settings ▸ Agent Status sets each glyph's shape, the keystroke reset, whether attention navigation stops on active sessions,
# and auto-follow (#810), which then selects the blocked session once the window has had no input for its time
$shellCases["settings-agent-status"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $first = New-PowerShellSession $state
    $running = New-PowerShellSession $state @("--no-select")
    if (-not $first -or -not $running) { return @("session new failed") }
    Invoke-Ctl $state @("session", "status", "active", "--target", $running) | Out-Null
    Invoke-Ctl $state @("session", "select", "--target", $first) | Out-Null
    $failures = @()
    $before = Invoke-Ctl $state @("session", "go", "--to", "next-attention")
    if ($before.result.id -ne $first) { $failures += "attention navigation stopped on an active session by default" }

    $settings = Open-Settings $Shell $window "agentStatus"
    if (-not $settings) { return $failures + @("Settings did not open") }
    $blocked = [AgtermWin32]::TextOf((Get-Control $settings "blockedColor"))
    if ($blocked -ne "#FF9F0A") { $failures += "the blocked color reads '$blocked', not macOS's default #FF9F0A" }
    Set-Row $settings "blockedShape" 8
    Set-Row $settings "statusReset" 1
    Set-Check $settings "includesActive" $true
    if ([AgtermSettings]::IsWindowEnabled((Get-Control $settings "autoFollowAway"))) { $failures += "Auto-follow away from a running session is enabled while auto-follow is Disabled" }
    Set-Row $settings "autoFollow" 1
    if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "autoFollowAway"))) { $failures += "picking 5 sec idle left Auto-follow away from a running session disabled" }
    Set-Check $settings "acrossWindows" $true
    Save-Snapshot $Shell "settings-agent-status" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }

    $saved = (Get-Saved $state).agentStatus
    if ($saved.blockedStatusShape -ne "star") { $failures += "native.json keeps blocked shape '$($saved.blockedStatusShape)'" }
    if ($saved.statusReset -ne "enter") { $failures += "native.json keeps status reset '$($saved.statusReset)'" }
    if ($saved.attentionIncludesActive -ne $true) { $failures += "native.json keeps attentionIncludesActive '$($saved.attentionIncludesActive)'" }
    if ($saved.autoFollowAttention -ne "s5") { $failures += "native.json keeps autoFollowAttention '$($saved.autoFollowAttention)'" }
    if ($saved.attentionNavigationAcrossWindows -ne $true) { $failures += "native.json keeps attentionNavigationAcrossWindows '$($saved.attentionNavigationAcrossWindows)'" }
    if ((Invoke-Ctl $state @("tree")).result.tree.autoFollowMs -ne 5000) { $failures += "tree reads autoFollowMs '$((Invoke-Ctl $state @("tree")).result.tree.autoFollowMs)', not 5000" }
    $after = Invoke-Ctl $state @("session", "go", "--to", "next-attention")
    if ($after.result.id -ne $running) { $failures += "with active sessions included, next-attention went to '$($after.result.id)', not the active one" }
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $first) | Out-Null
    # nothing types or clicks in the window now, so after 5 s it selects the blocked session over the running one
    $followed = Wait-Until { (Get-SessionNodes $state | ? { $_.active }).id -eq $first } 15
    if (-not $followed) { $failures += "auto-follow did not select the blocked session: the selection is '$((Get-SessionNodes $state | ? { $_.active }).id)'" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "agent-status-applied"
    $failures
}

# Settings' navigation list: a real click on any row, and the arrow keys, show that row's section and light that row alone.
$shellCases["settings-navigation"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $settings = Open-Settings $Shell $window
    if (-not $settings) { return @("Settings did not open") }
    $tabs = [AgtermWin32]::VisibleChildren($settings, "SysTabControl32") | Select-Object -First 1
    $frame = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($tabs, [ref]$frame) | Out-Null
    $scale = ($frame.Right - $frame.Left) / 148.0  # SettingsWindow.navigationWidth + 4
    $scaled = { param($value) [int][Math]::Round($value * $scale) }
    # NativeSkin's rowsTop and rowHeight
    $rowTop = { param($row) (& $scaled 4) + $row * (& $scaled 36) }
    $titles = @("General", "Appearance", "Interface", "Language", "Notifications", "Agent Status", "Key Mapping")
    $markers = @("directory", "theme", "scratch", "language", "banners", "activeShape", "inputLayout")
    $aside = Get-ScreenPoint $settings (& $scaled 400) (& $scaled 20)

    $check = {
        param([int]$Row, [string]$How)
        $found = @()
        if (-not (Wait-Until { [int][AgtermSettings]::SendMessageW($tabs, 0x130B, [IntPtr]::Zero, [IntPtr]::Zero) -eq $Row } 3)) {  # TCM_GETCURSEL
            $found += "$How left $($titles[[int][AgtermSettings]::SendMessageW($tabs, 0x130B, [IntPtr]::Zero, [IntPtr]::Zero)]) selected"
        }
        if (-not (Wait-Until { [AgtermWin32]::IsWindowVisible((Get-Control $settings $markers[$Row])) } 3)) { $found += "$How did not show $($titles[$Row])" }
        Start-Sleep -Milliseconds 300
        $shot = Get-Shot $settings
        try {
            $outer = New-Object AgtermWin32+Rect
            [AgtermWin32]::GetWindowRect($settings, [ref]$outer) | Out-Null
            $colour = {
                param($x, $y)
                $c = $shot.Bitmap.GetPixel($frame.Left - $outer.Left + $x, $frame.Top - $outer.Top + $y)
                "{0:x2}{1:x2}{2:x2}" -f $c.R, $c.G, $c.B
            }
            for ($i = 0; $i -lt $titles.Count; $i++) {
                # above the label, left of it the column's own page
                $y = (& $rowTop $i) + (& $scaled 4)
                $page = & $colour (& $scaled 4) $y
                $fill = & $colour (& $scaled 80) $y
                $lit = -not (Test-Colour $fill $page)
                if ($lit -ne ($i -eq $Row)) { $found += "after $How the $($titles[$i]) row is drawn #$fill on #$page" }
            }
        } finally { $shot.Bitmap.Dispose() }
        Save-Snapshot $Shell ("settings-navigation-" + ($How -replace '[^a-z0-9]+', '-')) $settings
        $found
    }

    $failures = @()
    if (-not [AgtermInput]::Front($settings, $aside.X, $aside.Y)) { $failures += "Settings did not come to the front" }
    foreach ($row in 3, 1, 6, 0, 5, 4, 2) {
        $at = Get-ScreenPoint $tabs (& $scaled 60) ((& $rowTop $row) + (& $scaled 16))
        [AgtermInput]::Click($at.X, $at.Y)
        $how = "click on $($titles[$row])".ToLower()
        $failures += @(& $check $row $how)
    }
    # away from the list, so no row is lit as hovered
    [AgtermWin32]::SetCursorPos($aside.X, $aside.Y) | Out-Null
    foreach ($step in @(@(0x28, 3, "down"), @(0x28, 4, "down again"), @(0x26, 3, "up"))) {
        [AgtermInput]::Stroke([byte]$step[0], $false)
        $failures += @(& $check $step[1] "key $($step[2])")
    }
    if (-not (Close-Settings $settings $false)) { $failures += "Cancel did not close Settings" }
    $failures
}

# Settings ▸ System's "Web pages opened by agents and scripts" picks the store a --url page opens on, read back app-wide
# as the tree's webPageProfile (#862)
$shellCases["settings-web-pages"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    $settings = Open-Settings $Shell $window "system"
    if (-not $settings) { return @("Settings did not open") }
    $failures = @()
    $box = Get-Control $settings "webPages"
    if (-not [AgtermWin32]::IsWindowVisible($box)) { $failures += "the web pages choice is not shown on System" }
    Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "settings-web-pages-separate" $settings
    Set-Row $settings "webPages" 1
    Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "settings-web-pages-shared" $settings
    Close-Settings $settings $true | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.webPageProfile -eq "shared" } 10)) {
        $failures += "choosing saved sign-ins left webPageProfile $((Invoke-Ctl $state @("tree")).result.tree.webPageProfile)"
    }
    # Clear Saved Data names the page to close while one uses the saved data
    $id = New-PowerShellSession $state
    $page = Join-Path $Shell.Dir "saved.html"
    Set-Content -Encoding utf8 $page "<!doctype html><title>saved</title><p>a page on the saved data</p>"
    Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--target", $id) | Out-Null
    Wait-Until { (Get-Node $state $id).htmlOverlays[0].state -eq "loaded" } 30 | Out-Null
    $settings = Open-Settings $Shell $window "system"
    if (-not $settings) { return $failures + @("Settings did not open over a shared page") }
    Send-Notification $settings "webPagesClear" 0
    $refusal = Wait-Until { $t = [AgtermSettings]::Text((Get-Control $settings "webPagesState")); if ($t -like "Not cleared*") { $t } } 10
    Start-Sleep -Milliseconds 300; Save-Snapshot $Shell "settings-web-pages-refused" $settings
    if ($refusal -ne "Not cleared: close the 1 page that uses saved data first.") { $failures += "Clear Saved Data beside a shared page shows '$refusal'" }
    Close-Settings $settings $false | Out-Null
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $settings = Open-Settings $Shell $window "system"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    Set-Row $settings "webPages" 0
    Close-Settings $settings $true | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.webPageProfile -eq "separate" } 10)) { $failures += "choosing separate did not read back" }
    $failures
}

# settings-wsl-agents (#890): Settings ▸ System's switch for agents in local WSL sessions starts off, and a kept change
# reaches native.json
$settingsIds["wslAgentTarget"] = 207
$settingsIds["language"] = 208
$shellCases["settings-wsl-agents"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $settings = Open-Settings $Shell $window "system"
    if (-not $settings) { return @("Settings did not open") }
    $failures = @()
    $box = Get-Control $settings "wslAgentTarget"
    if (-not [AgtermWin32]::IsWindowVisible($box)) { return @("the System tab shows no switch for agents in WSL sessions") }
    if ([AgtermSettings]::SendMessageW($box, 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero) -ne 0) { $failures += "the switch starts on" }  # BM_GETCHECK
    Save-Snapshot $Shell "settings-wsl-agents-off" $settings
    Set-Check $settings "wslAgentTarget" $true
    Save-Snapshot $Shell "settings-wsl-agents-on" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + "Settings did not close" }
    $saved = Wait-Until { $t = Get-Content (Join-Path $Shell.State "native.json") -Raw -ErrorAction SilentlyContinue; if ($t -match '"wslAgentTarget"\s*:\s*true') { $t } } 10
    if (-not $saved) { $failures += "native.json has no wslAgentTarget true after OK" }
    $failures
}
