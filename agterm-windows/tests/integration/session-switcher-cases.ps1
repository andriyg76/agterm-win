# The recent-session switcher (#69): Ctrl+Tab with Ctrl held lists the recent sessions in the palette's panel without
# its field, Tab walks them, releasing Ctrl selects and Esc cancels; the title bar's recent-sessions button lists the
# others in a menu (the window's first session, when there is one, comes last in both). Keys go through the window's message loop: real input in front, else posted with the key state held
# on its thread. Dot-sourced by shell-cases.ps1 after palette-cases.ps1 and title-bar-cases.ps1, whose helpers it uses.

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermSwitchKeys {
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("user32.dll")] static extern bool GetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern bool SetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    static bool real, attached;
    static uint mine, theirs;
    static IntPtr target;

    static void Control(bool down) {
        var state = new byte[256];
        GetKeyboardState(state);
        state[0x11] = state[0xA2] = (byte)(down ? 0x80 : 0);
        SetKeyboardState(state);
    }

    // Hold presses Ctrl and keeps it down until Release; `focus` gets the posted keys when the window is not in front.
    public static void Hold(IntPtr window, IntPtr focus, bool realInput) {
        real = realInput;
        if (real) { keybd_event(0x11, 0, 0, UIntPtr.Zero); return; }
        mine = GetCurrentThreadId();
        theirs = GetWindowThreadProcessId(window, IntPtr.Zero);
        attached = AttachThreadInput(mine, theirs, true);
        target = focus != IntPtr.Zero ? focus : window;
        Control(true);
    }

    public static void Tap(byte key) {
        if (real) {
            keybd_event(key, 0, 0, UIntPtr.Zero);
            keybd_event(key, 0, 2, UIntPtr.Zero);
            return;
        }
        PostMessageW(target, 0x0100, (IntPtr)key, (IntPtr)1);
        PostMessageW(target, 0x0101, (IntPtr)key, (IntPtr)unchecked((int)0xC0000001));
    }

    public static void Release() {
        if (real) { keybd_event(0x11, 0, 2, UIntPtr.Zero); return; }
        Control(false);
        PostMessageW(target, 0x0101, (IntPtr)0x11, (IntPtr)unchecked((int)0xC0000001));
        System.Threading.Thread.Sleep(300);
        if (attached) AttachThreadInput(mine, theirs, false);
        attached = false;
    }
}
'@

$shellCases["session-switcher"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $ids = @{}
    foreach ($name in @("sw-alpha", "sw-beta", "sw-gamma")) {
        $reply = Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")
        if (-not $reply.ok) { return @("session new $name failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$name] = $reply.result.id
    }
    foreach ($name in @("sw-alpha", "sw-beta", "sw-gamma")) { Invoke-Ctl $state @("session", "select", $ids[$name]) | Out-Null }
    if (-not (Wait-Until { (Get-Active $state).name -eq "sw-gamma" } 5)) { return @("sw-gamma was not selected") }
    $inFront = Bring-Front $window
    if (-not $inFront) { Note "the window is not in front; keys are posted to its thread" }

    # Invoke-Switch holds Ctrl, taps `$Keys`, checks the list while Ctrl is held, then releases it
    function Invoke-Switch([string]$Label, [byte[]]$Keys, [string]$Highlighted, [switch]$Snapshot) {
        $out = @()
        [AgtermSwitchKeys]::Hold($window, [AgtermInput]::FocusOf($window), $inFront)
        try {
            foreach ($key in $Keys) {
                [AgtermSwitchKeys]::Tap($key)
                Start-Sleep -Milliseconds 150
            }
            if ($Highlighted) {
                $palette = Wait-Until { Get-Palette $window } 5
                if (-not $palette) { $out += "$Label showed no switcher list" }
                else {
                    if ([AgtermWin32]::IsWindowVisible($palette.Edit)) { $out += "$Label showed the palette's field" }
                    $rows = Get-Rows $palette
                    $index = [AgtermInput]::Highlight($palette.List)
                    if ($rows.Count -lt 3 -or $rows[0] -ne (Get-Active $state).name) { $out += "$Label listed '$($rows -join ', ')'" }
                    if ($index -lt 0 -or $rows[$index] -ne $Highlighted) { $out += "$Label highlighted row $index, not $Highlighted" }
                    if ($Snapshot) { Save-Snapshot $Shell "session-switcher" }
                }
            } elseif (Get-Palette $window) { $out += "$Label left the switcher list open" }
        } finally {
            [AgtermSwitchKeys]::Release()
        }
        $out
    }

    Note "Ctrl+Tab then release selects the previous session"
    $failures += Invoke-Switch "Ctrl+Tab" @([byte]0x09) "sw-beta" -Snapshot
    if (-not (Wait-Until { (Get-Active $state).name -eq "sw-beta" } 5)) { $failures += "the release selected '$((Get-Active $state).name)', not sw-beta" }
    if (Wait-Until { Get-Palette $window } 1) { $failures += "the list stayed after the release" }

    Note "Tab while Ctrl is held walks the frozen list"
    $failures += Invoke-Switch "Ctrl+Tab Tab" @([byte]0x09, [byte]0x09) "sw-alpha"
    if (-not (Wait-Until { (Get-Active $state).name -eq "sw-alpha" } 5)) { $failures += "Tab Tab selected '$((Get-Active $state).name)', not sw-alpha" }

    Note "Esc cancels the switch"
    $failures += Invoke-Switch "Ctrl+Tab Esc" @([byte]0x09, [byte]0x1B) $null
    Start-Sleep -Milliseconds 300
    if ((Get-Active $state).name -ne "sw-alpha") { $failures += "Esc then the release selected '$((Get-Active $state).name)'" }
    # Ctrl+Esc is also the shell's Start shortcut: real input opens Start, which a plain Esc closes again
    if ($inFront) {
        [AgtermSwitchKeys]::Tap(0x1B)
        Start-Sleep -Milliseconds 500
        if (-not (Bring-Front $window)) { $failures += "the window did not come back in front after Start closed" }
    }

    Note "the recent-sessions button lists the other sessions, most recent first"
    $bar = Get-Bar $window
    Send-Click $window (Get-Centre $bar "recent") $bar.Middle
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if (-not $menu) { $failures += "the recent-sessions button opened no menu" }
    else {
        $titles = @([AgtermWin32]::MenuTitles($menu))
        Save-ScreenSnapshot $Shell "recent-sessions-menu"
        if ((@($titles | Select-Object -First 2) -join ",") -ne "sw-beta,sw-gamma") { $failures += "the menu listed '$($titles -join ', ')', not sw-beta, sw-gamma first" }
        if (-not (Click-MenuItem $menu 1)) { $failures += "could not click the menu's second row" }
        elseif (-not (Wait-Until { (Get-Active $state).name -eq "sw-gamma" } 5)) { $failures += "the menu selected '$((Get-Active $state).name)', not sw-gamma" }
    }
    $failures
}
