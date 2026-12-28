# ask-front-*: a question or pick that comes while agterm's window is behind takes the keyboard when the window comes
# forward. Windows sends a window it already counts active (agterm activated at launch while the desktop or another app
# kept the front) no WM_ACTIVATE and no WM_SETFOCUS when it comes forward, only WM_NCACTIVATE, on which the shell acts.
#   ask-front-desktop         the desktop in front, a terminal-style question, a click on the title bar
#   ask-front-classic         a window of the case's own in front, a classic question, a click on the title bar
#   ask-front-terminal        the same with a terminal-style question
#   ask-front-alt-tab         a window of the case's own in front, a question, Alt+Tab back to agterm
#   ask-front-click-terminal  a question over the left pane of a split, a click into the right pane: that terminal
#                             keeps the keyboard
#   pick-front                a pick, a click on the title bar: its filter has the keyboard
Add-Type -Namespace AgtermAskFront -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr FindWindowW([MarshalAs(UnmanagedType.LPWStr)] string cls, [MarshalAs(UnmanagedType.LPWStr)] string name);
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
[DllImport("user32.dll")] public static extern uint MapVirtualKeyW(uint code, uint type);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr window, System.Text.StringBuilder text, int count);
'@

# Click-At clicks `Window` at (`X`, `Y`) points from its top right when `X` is negative, else from its top left, as the
# window's DPI makes them, and reports where it clicked
function Click-At([IntPtr]$Window, [double]$X, [double]$Y) {
    $old = [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4))
    try {
        $r = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($Window, [ref]$r) | Out-Null
        $scale = [AgtermWin32]::GetDpiForWindow($Window) / 96.0
        $px = if ($X -lt 0) { $r.Right + [int]($X * $scale) } else { $r.Left + [int]($X * $scale) }
        $py = $r.Top + [int]($Y * $scale)
        [AgtermInput]::Click($px, $py)
        "($px, $py) in ($($r.Left), $($r.Top))-($($r.Right), $($r.Bottom)) at $([int]($scale * 100))%"
    } finally {
        [AgtermWin32]::SetThreadDpiAwarenessContext($old) | Out-Null
    }
}

# Click-TitleBar clicks the title bar's empty stretch between the menus and the caption buttons
function Click-TitleBar([IntPtr]$Window) { Click-At $Window -450 10 }

function Get-FrontScale([IntPtr]$Window) { "$([int]([AgtermWin32]::GetDpiForWindow($Window) * 100 / 96))%" }

# Push-Behind puts something else in front of agterm's window: the desktop with -Desktop, else a window of the case's
# own, which it returns to close once agterm is back in front. A desktop that does not take the front (a hosted CI
# runner's) gets the case's own window in its place, which brings agterm the same WM_NCACTIVATE-only return.
function Push-Behind([IntPtr]$Window, [switch]$Desktop) {
    if ($Desktop) {
        $desk = [AgtermAskFront.Win]::FindWindowW("Progman", $null)
        # the desktop in front can be another of its windows than the one found here, so agterm's leaving the front counts
        if ($desk -ne [IntPtr]::Zero) { [AgtermInput]::Front($desk, 5, 5) | Out-Null }
        if ([AgtermInput]::GetForegroundWindow() -ne $Window) { return $null }
        $title = New-Object System.Text.StringBuilder 128
        [AgtermAskFront.Win]::GetWindowTextW([AgtermInput]::GetForegroundWindow(), $title, 128) | Out-Null
        Note "the desktop did not take the front (in front: '$title'); a window of the case's own stands in for it"
    }
    Add-Type -AssemblyName System.Windows.Forms
    $cover = New-Object System.Windows.Forms.Form
    $cover.Text = "agterm case cover"; $cover.StartPosition = "Manual"; $cover.Left = 0; $cover.Top = 0; $cover.Width = 300; $cover.Height = 200
    $cover.Show(); [System.Windows.Forms.Application]::DoEvents()
    [AgtermInput]::Front($cover.Handle, 150, 10) | Out-Null
    [System.Windows.Forms.Application]::DoEvents()
    $cover
}

function Close-Cover($Cover) { if ($Cover) { [System.Windows.Forms.Application]::DoEvents(); $Cover.Close() } }

# Send-AltTab presses Alt+Tab once, which brings back the window that was in front before the current one
function Send-AltTab {
    $alt = [byte][AgtermAskFront.Win]::MapVirtualKeyW(0x12, 0); $tab = [byte][AgtermAskFront.Win]::MapVirtualKeyW(0x09, 0)
    [AgtermAskFront.Win]::keybd_event(0x12, $alt, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [AgtermAskFront.Win]::keybd_event(0x09, $tab, 0, [UIntPtr]::Zero)
    [AgtermAskFront.Win]::keybd_event(0x09, $tab, 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [AgtermAskFront.Win]::keybd_event(0x12, $alt, 2, [UIntPtr]::Zero)
}

# Invoke-AskFront shows a question while agterm's window is behind, brings the window forward with `How` (title or
# alt-tab) and checks that the question's field holds the keyboard
function Invoke-AskFront($Shell, [string]$Style, [string]$How, [switch]$Desktop) {
    $state = $Shell.State
    $failures = @()
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $reply = Invoke-Ctl $state @("dialog", "style", $Style)
    if ($reply.result.text -ne $Style) { return @("dialog style $Style answered $($reply | ConvertTo-Json -Compress)") }
    $window = Get-ShellWindow $Shell
    $cover = Push-Behind $window -Desktop:$Desktop
    $foreign = Foreign-Front $Shell; if ($foreign) { Close-Cover $cover; return @($foreign) }
    if ([AgtermInput]::GetForegroundWindow() -eq $window) { Close-Cover $cover; return @("the window stayed in front, so the case cannot show a question behind it") }

    Note "a $Style question shown behind the window, then $How at $(Get-FrontScale $window)"
    $ask = Invoke-Ctl $state @("ask", "Name?", "--button", "ok=OK", "--input", "line", "--no-block", "--target", $id)
    $panel = Wait-Until { Get-AskPanel $window } 5
    if (-not $panel) { Close-Cover $cover; return @("the $Style question showed no panel") }
    Start-Sleep -Milliseconds 500
    $did = if ($How -eq "alt-tab") { Send-AltTab; "Alt+Tab" } else { "a click on the title bar at $(Click-TitleBar $window)" }
    $came = Wait-Until { [AgtermInput]::GetForegroundWindow() -eq $window } 3
    Close-Cover $cover
    if (-not $came) {
        $foreign = Foreign-Front $Shell; if ($foreign) { return @($foreign) }
        $front = [AgtermInput]::GetForegroundWindow()
        $title = New-Object System.Text.StringBuilder 128
        [AgtermAskFront.Win]::GetWindowTextW($front, $title, 128) | Out-Null
        return @("$did did not bring the window to the front (in front: $front '$title')")
    }
    $edit = [AgtermInput]::Child($panel, "Edit")
    if (-not (Wait-Until { [AgtermInput]::FocusOf($window) -eq $edit } 3)) {
        $failures += "the $Style question's field did not take the keyboard after $did (focus on $([AgtermSidebarKeys]::FocusClass($window)))"
    }
    Save-Snapshot $Shell "ask-front-$Style-$How"
    Invoke-Ctl $state @("ask", "cancel", $ask.id) | Out-Null
    $failures
}

$shellCases["ask-front-desktop"] = { param($Shell) Invoke-AskFront $Shell "terminal" "title" -Desktop }
$shellCases["ask-front-classic"] = { param($Shell) Invoke-AskFront $Shell "classic" "title" }
$shellCases["ask-front-terminal"] = { param($Shell) Invoke-AskFront $Shell "terminal" "title" }
$shellCases["ask-front-alt-tab"] = { param($Shell) Invoke-AskFront $Shell "terminal" "alt-tab" }

$shellCases["ask-front-click-terminal"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    Start-Sleep -Seconds 2
    $left = (Get-PaneNode $state $id).paneID
    if (-not $left) { return @("the left pane reports no paneID") }
    $window = Get-ShellWindow $Shell
    $cover = Push-Behind $window
    $foreign = Foreign-Front $Shell; if ($foreign) { Close-Cover $cover; return @($foreign) }
    if ([AgtermInput]::GetForegroundWindow() -eq $window) { Close-Cover $cover; return @("the window stayed in front, so the case cannot show a question behind it") }

    Note "a question over the left pane, then a click into the right pane's text at $(Get-FrontScale $window)"
    $ask = Invoke-Ctl $state @("ask", "Name?", "--button", "ok=OK", "--input", "line", "--no-block", "--target", $id, "--pane-id", $left)
    $panel = Wait-Until { Get-AskPanel $window } 5
    if (-not $panel) { Close-Cover $cover; return @("the question showed no panel") }
    Start-Sleep -Milliseconds 500
    # the right pane's text: 120 points in from the window's right edge, half way down
    $r = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$r) | Out-Null
    $heightPt = ($r.Bottom - $r.Top) * 96.0 / [AgtermWin32]::GetDpiForWindow($window)
    $clicked = Click-At $window -120 ([int]($heightPt / 2))
    $came = Wait-Until { [AgtermInput]::GetForegroundWindow() -eq $window } 3
    Close-Cover $cover
    if (-not $came) { $foreign = Foreign-Front $Shell; return @($(if ($foreign) { $foreign } else { "a click into the right pane at $clicked did not bring the window to the front" })) }
    $failures = @()
    $edit = [AgtermInput]::Child($panel, "Edit")
    Start-Sleep -Seconds 1
    $focus = [AgtermSidebarKeys]::FocusClass($window)
    if ([AgtermInput]::FocusOf($window) -eq $edit -or $focus -ne "agterm-native") {
        $failures += "a click into the right pane at $clicked left the keyboard on $focus, not in that terminal"
    }
    Save-Snapshot $Shell "ask-front-click-terminal"
    Invoke-Ctl $state @("ask", "cancel", $ask.id) | Out-Null
    $failures
}

$shellCases["pick-front"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $cover = Push-Behind $window
    $foreign = Foreign-Front $Shell; if ($foreign) { Close-Cover $cover; return @($foreign) }
    if ([AgtermInput]::GetForegroundWindow() -eq $window) { Close-Cover $cover; return @("the window stayed in front, so the case cannot show a pick behind it") }

    Note "a pick shown behind the window, then a click on the title bar at $(Get-FrontScale $window)"
    $pick = Open-Pick $state @("one", "two") @()
    $palette = Wait-Until { Get-Palette $window } 5
    if (-not $palette) { Close-Cover $cover; return @("the pick opened no palette") }
    Start-Sleep -Milliseconds 500
    $clicked = Click-TitleBar $window
    $came = Wait-Until { [AgtermInput]::GetForegroundWindow() -eq $window } 3
    Close-Cover $cover
    if (-not $came) { $foreign = Foreign-Front $Shell; return @($(if ($foreign) { $foreign } else { "a click on the title bar at $clicked did not bring the window to the front" })) }
    $failures = @()
    if (-not (Wait-Until { [AgtermInput]::FocusOf($window) -eq $palette.Edit } 3)) {
        $failures += "the pick's filter did not take the keyboard after a click on the title bar (focus on $([AgtermSidebarKeys]::FocusClass($window)))"
    }
    Save-Snapshot $Shell "pick-front"
    Invoke-Ctl $state @("pick", "cancel", $pick.id) | Out-Null
    $failures
}
