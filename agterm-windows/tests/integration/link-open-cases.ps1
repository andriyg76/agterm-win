# Open links in: `browser links` sets the mode and `tree` reads it back, a Ctrl+click on a printed web link opens it as
# the session's page overlay at the mode's size, and Settings > General shows and changes the mode. The browser path
# stays out: it would start the runner's browser. Dot-sourced by shell-cases.ps1 after settings-cases.ps1, whose
# helpers it uses.

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermLinkClick {
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("user32.dll")] static extern bool GetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern bool SetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();

    // CtrlClick holds Ctrl in the terminal thread's key state, which its GetKeyState reads, and clicks at a client pixel.
    public static void CtrlClick(IntPtr terminal, int x, int y) {
        uint mine = GetCurrentThreadId(), theirs = GetWindowThreadProcessId(terminal, IntPtr.Zero);
        bool attached = AttachThreadInput(mine, theirs, true);
        try {
            var state = new byte[256];
            GetKeyboardState(state);
            state[0x11] = state[0xA2] = 0x80;
            SetKeyboardState(state);
            var at = (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF));
            SendMessageW(terminal, 0x0201, (IntPtr)0x0009, at);  // WM_LBUTTONDOWN with MK_LBUTTON | MK_CONTROL
            SendMessageW(terminal, 0x0202, (IntPtr)0x0008, at);
            state[0x11] = state[0xA2] = 0;
            SetKeyboardState(state);
        } finally {
            if (attached) AttachThreadInput(mine, theirs, false);
        }
    }
}
'@

# Get-LargestTerminal is the window's biggest terminal pane, the selected session's primary.
function Get-LargestTerminal([IntPtr]$Window) {
    [AgtermWin32]::VisibleChildren($Window, "agterm-native") | Sort-Object -Descending {
        $rect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetClientRect($_, [ref]$rect) | Out-Null
        $rect.Right * $rect.Bottom
    } | Select-Object -First 1
}

$shellCases["link-open"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $set = Invoke-Ctl $state @("browser", "links", "overlay75")
    if (-not $set.ok -or $set.result.text -ne "overlay75") { $failures += "browser links overlay75 replied $($set | ConvertTo-Json -Compress)" }
    if ((Invoke-Ctl $state @("tree")).result.tree.linkOpenMode -ne "overlay75") { $failures += "tree does not report linkOpenMode overlay75" }
    if ((Get-Saved $state).general.linkOpenMode -ne "overlay75") { $failures += "native.json does not keep linkOpenMode" }

    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return $failures + @("the session never reached its prompt") }
    $link = "http://127.0.0.1:9/agterm-link-case"
    Invoke-Ctl $state @("session", "type", "--target", $id, "Clear-Host; '$link'`r") | Out-Null
    $printed = Wait-Until { $text = (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text; $text -and $text.StartsWith($link) } 15
    if (-not $printed) { return $failures + @("the link never printed on the first row") }
    $terminal = Get-LargestTerminal $window
    if (-not $terminal) { return $failures + @("no terminal pane") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    $page = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays) { $n } } 15
    if (-not $page) {
        $failures += "a Ctrl+click on the link opened no page overlay"
    } else {
        if ($page.htmlOverlays[0].url -notlike "$link*") { $failures += "the page overlay shows $($page.htmlOverlays[0].url), not $link" }
        if ($page.overlaySizePercent -ne 75) { $failures += "the page overlay is at $($page.overlaySizePercent)%, not overlay75's 75%" }
    }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "link-open-overlay"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null

    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return $failures + @("Settings did not open") }
    $row = [int][AgtermSettings]::SendMessageW((Get-Control $settings "linkOpenMode"), 0x0147, [IntPtr]::Zero, [IntPtr]::Zero)  # CB_GETCURSEL
    if ($row -ne 3) { $failures += "Settings shows Open links in row $row, not overlay75's 3" }
    Save-Snapshot $Shell "link-open-settings" $settings
    Set-Row $settings "linkOpenMode" 0
    if (-not (Close-Settings $settings $true)) { return $failures + @("OK did not close Settings") }
    if ($null -ne (Get-Saved $state).general.linkOpenMode) { $failures += "Browser in Settings did not clear linkOpenMode" }
    $read = Invoke-Ctl $state @("browser", "links")
    if ($read.result.text -ne "browser") { $failures += "browser links reads $($read.result.text) after Settings chose Browser" }
    $failures
}

# a Ctrl+clicked path printed in a pane opens as the session's clicked page by its kind: an image, a markdown file, a text
# file at its `:line` and an HTML document (#443)
$shellCases["click-file-pages"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $folder = Join-Path $state "clicked"
    New-Item -ItemType Directory -Force $folder | Out-Null
    $png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    [IO.File]::WriteAllBytes((Join-Path $folder "dot.png"), [Convert]::FromBase64String($png))
    [IO.File]::WriteAllText((Join-Path $folder "notes.md"), "# Clicked notes`n`nopened from a **Ctrl+click**`n")
    [IO.File]::WriteAllText((Join-Path $folder "lines.txt"), ((1..40 | % { "line $_" }) -join "`n"))
    [IO.File]::WriteAllText((Join-Path $folder "page.html"), "<!doctype html><title>clicked</title><h1>Clicked page</h1>")
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $terminal = Get-LargestTerminal $window
    if (-not $terminal) { return @("no terminal pane") }
    $failures = @()
    $clicks = @(
        @{ Link = (Join-Path $folder "dot.png"); Kind = "image" },
        @{ Link = (Join-Path $folder "notes.md"); Kind = "markdown" },
        @{ Link = "$(Join-Path $folder 'lines.txt'):12"; Kind = "text" },
        @{ Link = (Join-Path $folder "page.html"); Kind = "document" })
    foreach ($click in $clicks) {
        Invoke-Ctl $state @("session", "type", "--target", $id, "Clear-Host; '$($click.Link)'`r") | Out-Null
        $printed = Wait-Until { $text = (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text; $text -and $text.StartsWith($click.Link) } 15
        if (-not $printed) { $failures += "$($click.Link) never printed on the first row"; continue }
        [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
        $node = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays) { $n } } 15
        if (-not $node) { $failures += "a Ctrl+click on $($click.Link) opened no page"; continue }
        $page = $node.htmlOverlays[0]
        $shown = if ($click.Kind -eq "text") { $page.text.file } else { $page.($click.Kind) }
        if (-not $shown) { $failures += "$($click.Link) opened $($page | ConvertTo-Json -Compress -Depth 4), not a $($click.Kind) page" }
        if (-not $page.clicked) { $failures += "the $($click.Kind) page is not marked clicked" }
        if ($click.Kind -eq "text" -and $page.text.line -ne 12) { $failures += "the text page opened at line $($page.text.line), not 12" }
        if (-not (Wait-Until { (Get-Node $state $id).htmlOverlays[0].state -eq "loaded" } 15)) {
            $failures += "the $($click.Kind) page did not load: $((Get-Node $state $id).htmlOverlays[0] | ConvertTo-Json -Compress -Depth 4)"
        }
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "click-$($click.Kind)"
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the $($click.Kind) page did not close" }
    }
    $failures
}

# a keymap `open` rule takes a Ctrl+clicked file it names instead of the built-in page, with the file in AGT_PATH (#443)
$shellPreparations["click-file-opener"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    Set-Content (Join-Path $config "keymap.conf") "open *.md echo %AGT_PATH%>`"$(Join-Path $state 'opened.txt')`""
}

$shellCases["click-file-opener"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $file = Join-Path $state "ruled.md"
    [IO.File]::WriteAllText($file, "# taken by the open rule`n")
    $opened = Join-Path $state "opened.txt"
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $terminal = Get-LargestTerminal $window
    if (-not $terminal) { return @("no terminal pane") }
    Invoke-Ctl $state @("session", "type", "--target", $id, "Clear-Host; '$file'`r") | Out-Null
    $printed = Wait-Until { $text = (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text; $text -and $text.StartsWith($file) } 15
    if (-not $printed) { return @("$file never printed on the first row") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    $failures = @()
    $ran = Wait-Until { if (Test-Path $opened) { (Get-Content $opened -Raw).Trim() } } 15
    if ($ran -ne $file) { $failures += "the open rule wrote '$ran', not $file" }
    if ((Get-Node $state $id).htmlOverlays) { $failures += "the built-in page opened beside the open rule" }
    $failures
}

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermLinkHover {
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
    public static void Ctrl(bool down) { keybd_event(0x11, 0, down ? 0u : 2u, UIntPtr.Zero); }
}
'@

# Get-LabelInk counts every other screen pixel of the pane's bottom-left 360x40 strip that differs from the strip's
# top-right one, the background: the label draws there and the terminal's first rows do not reach it.
function Get-LabelInk([IntPtr]$Terminal) {
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($Terminal, [ref]$client) | Out-Null
    $origin = Get-ScreenPoint $Terminal 0 ($client.Bottom - 40)
    $bitmap = New-Object System.Drawing.Bitmap 360, 40
    try {
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($origin.X, $origin.Y, 0, 0, $bitmap.Size)
        $graphics.Dispose()
        $background = $bitmap.GetPixel(359, 0).ToArgb()
        $ink = 0
        for ($y = 0; $y -lt 40; $y += 2) { for ($x = 0; $x -lt 360; $x += 2) { if ($bitmap.GetPixel($x, $y).ToArgb() -ne $background) { $ink++ } } }
        $ink
    } finally { $bitmap.Dispose() }
}

# Set-Pointer puts the mouse pointer at a client point of the window.
function Set-Pointer([IntPtr]$Window, [int]$X, [int]$Y) {
    $point = Get-ScreenPoint $Window $X $Y
    [AgtermWin32]::SetCursorPos($point.X, $point.Y) | Out-Null
}

# a Ctrl-held pointer over a printed link shows its target at the pane's bottom left, and releasing Ctrl hides it (#811)
$shellCases["link-hover-label"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $link = "https://agterm-win.gushuley.com/commands"
    Invoke-Ctl $state @("session", "type", "--target", $id, "Clear-Host; '$link'`r") | Out-Null
    if (-not (Wait-Until { $text = (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text; $text -and $text.StartsWith($link) } 15)) {
        return @("the link never printed on the first row")
    }
    # a short window wide enough for the link to stay on one row, so the snapshot shows it with its label
    $frame = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$frame) | Out-Null
    [AgtermLinkHover]::MoveWindow($window, $frame.Left, $frame.Top, 1000, 240, $true) | Out-Null
    $failures = @()
    try {
        Start-Sleep -Milliseconds 500
        $terminal = Get-LargestTerminal $window
        if (-not $terminal) { return @("no terminal pane") }
        [AgtermInput]::Front($window, 40, 40) | Out-Null
        $before = Get-LabelInk $terminal
        Set-Pointer $terminal 14 10
        [AgtermLinkHover]::Ctrl($true)
        try {
            Set-Pointer $terminal 16 10
            $shown = Wait-Until { (Get-LabelInk $terminal) -gt $before + 50 } 5
            if ($shown) { Save-Snapshot $Shell "link-hover-label" $window } else { $failures += "Ctrl over the link drew no label at the bottom left" }
        } finally {
            [AgtermLinkHover]::Ctrl($false)
        }
        if (-not (Wait-Until { (Get-LabelInk $terminal) -le $before + 5 } 5)) { $failures += "the label stayed after Ctrl was released" }
    } finally {
        [AgtermLinkHover]::MoveWindow($window, $frame.Left, $frame.Top, $frame.Right - $frame.Left, $frame.Bottom - $frame.Top, $true) | Out-Null
    }
    $failures
}
