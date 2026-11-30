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
    $terminal = [AgtermWin32]::VisibleChildren($window, "agterm-native") | Sort-Object -Descending {
        $rect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetClientRect($_, [ref]$rect) | Out-Null
        $rect.Right * $rect.Bottom
    } | Select-Object -First 1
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
