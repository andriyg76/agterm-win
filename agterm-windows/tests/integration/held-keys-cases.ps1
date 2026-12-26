# Held shortcuts and Reopen Closed Item outside a terminal (upstream e5e4db065 / ce6ef84e8, agterm 0.49.1): a held key
# repeats only an Action.isRepeatable step, so a held Ctrl+Shift+T opens one session and a held Ctrl+Alt+Right steps
# once per repeat; Ctrl+Shift+Z reopens with Settings or a page in front, while a field with an edit to undo keeps it.
# Reopen Closed Item undoes only the newest close, and only for AppStore.pendingCloseGraceInterval (3 s), so each check
# closes a session with `session close --undoable` right before its chord. Dot-sourced by shell-cases.ps1.

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AgtermHeld {
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern uint MapVirtualKeyW(uint code, uint type);
    static byte Scan(byte key) { return (byte)MapVirtualKeyW(key, 0); }
    // an arrow, Home/End, Page Up/Down, Insert or Delete is an extended key; without the flag its scan code reads as
    // the numeric keypad's
    static uint Extended(byte key) { return (key >= 0x21 && key <= 0x28) || key == 0x2D || key == 0x2E ? 1u : 0u; }
    // Hold presses `mods`, then `key` down `downs` times without a release, as a held key repeats, with scan codes,
    // which a WebView2 page needs
    public static void Hold(byte[] mods, byte key, int downs) {
        foreach (byte m in mods) keybd_event(m, Scan(m), 0, UIntPtr.Zero);
        for (int i = 0; i < downs; i++) { keybd_event(key, Scan(key), Extended(key), UIntPtr.Zero); System.Threading.Thread.Sleep(120); }
        keybd_event(key, Scan(key), Extended(key) | 2, UIntPtr.Zero);
        for (int i = mods.Length - 1; i >= 0; i--) keybd_event(mods[i], Scan(mods[i]), 2, UIntPtr.Zero);
    }
}
'@

function Get-HeldCount([string]$State) { @(Get-SessionNodes $State).Count }

# Close-Undoable closes a session that is not the selected one as an undoable close; false when it could not.
function Close-Undoable([string]$State) {
    $victim = @(Get-SessionNodes $State | Where-Object { -not $_.active })[-1]
    $closed = Invoke-Ctl $State @("session", "close", "--target", $victim.id, "--undoable")
    [bool]$closed.result.undoID
}

# Wait-HeldCount waits for `Count` sessions; it reads the count again after a beat so a late extra session shows.
function Wait-HeldCount([string]$State, [int]$Count) {
    $reached = [bool](Wait-Until { (Get-HeldCount $State) -eq $Count } 5)
    Start-Sleep -Milliseconds 700
    $reached -and (Get-HeldCount $State) -eq $Count
}

# Click-In clicks `Window` at (`X`, `Y`) points from its top left, or from its bottom when `Y` is negative, in physical
# pixels as the window's DPI makes them, so the point holds at any display scale.
function Click-In([IntPtr]$Window, [double]$X, [double]$Y) {
    $old = [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4))
    try {
        $r = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($Window, [ref]$r) | Out-Null
        $scale = [AgtermWin32]::GetDpiForWindow($Window) / 96.0
        $top = if ($Y -lt 0) { $r.Bottom + [int]($Y * $scale) } else { $r.Top + [int]($Y * $scale) }
        [AgtermInput]::Click($r.Left + [int]($X * $scale), $top)
    } finally {
        [AgtermWin32]::SetThreadDpiAwarenessContext($old) | Out-Null
    }
    Start-Sleep -Milliseconds 400
}

$shellPreparations["held-keys"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    Set-Content (Join-Path $config "keymap.conf") @(
        "command `"tick`" ctrl+alt+k echo tick>>`"$(Join-Path $state 'ticks.txt')`""
        # a map replaces the action's default chord, so Ctrl+Alt+Right stays beside the leader
        "map ctrl+alt+right|ctrl+alt+l>n --repeat next_session"
    )
}

$shellCases["held-keys"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $ctrlShift = [byte[]]@(0x11, 0x10)
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$rect) | Out-Null
    $front = { [AgtermInput]::Front($window, $rect.Right - 700, $rect.Top + 12) | Out-Null; Start-Sleep -Milliseconds 300 }

    Note "a held Ctrl+Shift+T opens one session"
    & $front
    $count = Get-HeldCount $state
    [AgtermHeld]::Hold($ctrlShift, 0x54, 5)
    if (-not (Wait-HeldCount $state ($count + 1))) { $failures += "a held Ctrl+Shift+T took $count sessions to $(Get-HeldCount $state), not $($count + 1)" }

    Note "a held Ctrl+Alt+Right steps once per repeat"
    while ((Get-HeldCount $state) -lt 5) { New-PowerShellSession $state | Out-Null }
    $nodes = @(Get-SessionNodes $state)
    Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
    Start-Sleep -Milliseconds 500
    & $front
    [AgtermHeld]::Hold([byte[]]@(0x11, 0x12), 0x27, 3)
    Start-Sleep -Milliseconds 600
    $active = [array]::IndexOf(@(Get-SessionNodes $state | ForEach-Object { [bool]$_.active }), $true)
    if ($active -ne 3) { $failures += "a held Ctrl+Alt+Right for 3 key-downs from row 0 reached row $active, not 3" }

    Note "a held custom command runs once; a held leader tail steps once"
    $ticks = Join-Path $state "ticks.txt"
    & $front
    [AgtermHeld]::Hold([byte[]]@(0x11, 0x12), 0x4B, 4)
    Wait-Until { Test-Path $ticks } 5 | Out-Null
    Start-Sleep 2
    $ran = if (Test-Path $ticks) { @(Get-Content $ticks | Where-Object { $_ -match "tick" }).Count } else { 0 }
    if ($ran -ne 1) { $failures += "a held custom command ran $ran times, not once" }
    Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
    Start-Sleep -Milliseconds 500
    & $front
    [AgtermHeld]::Hold([byte[]]@(0x11, 0x12), 0x4C, 1)
    [AgtermHeld]::Hold([byte[]]@(), 0x4E, 3)
    Start-Sleep -Milliseconds 600
    $active = [array]::IndexOf(@(Get-SessionNodes $state | ForEach-Object { [bool]$_.active }), $true)
    if ($active -ne 1) { $failures += "Ctrl+Alt+L then a held N reached row $active, not 1" }
    [AgtermInput]::Press(0x1B)   # Esc leaves the repeating sequence
    Start-Sleep -Milliseconds 300

    Note "a held Ctrl+Shift+Z reopens the closed session"
    while ((Get-HeldCount $state) -lt 6) { New-PowerShellSession $state | Out-Null }
    & $front
    $count = Get-HeldCount $state
    if (-not (Close-Undoable $state)) { return $failures + "an undoable close failed" }
    [AgtermHeld]::Hold($ctrlShift, 0x5A, 3)
    if (-not (Wait-HeldCount $state $count)) { $failures += "a held Ctrl+Shift+Z left $(Get-HeldCount $state) sessions, not $count" }
    Save-Snapshot $Shell "held-undo"

    Note "Ctrl+Shift+Z with Settings in front reopens; in a field with an edit to undo it stays the field's"
    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return $failures + "Settings did not open" }
    [AgtermInput]::Front($settings, 0, 0) | Out-Null
    Click-In (Get-Control $settings "scrollLines") 20 10
    [AgtermInput]::Press(0x23)   # End
    [AgtermInput]::Press(0x31)   # 1, an edit the field can undo
    Start-Sleep -Milliseconds 300
    $count = Get-HeldCount $state
    if (-not (Close-Undoable $state)) { return $failures + "an undoable close failed" }
    [AgtermHeld]::Hold($ctrlShift, 0x5A, 1)
    Start-Sleep -Milliseconds 1500
    if ((Get-HeldCount $state) -ne $count - 1) { $failures += "Ctrl+Shift+Z in Settings' edited field reopened a session" }
    # Tab takes the keyboard to the next control, which has nothing to undo; a click on a tab header would not move it
    [AgtermInput]::Press(0x09)
    Start-Sleep -Milliseconds 300
    $count = Get-HeldCount $state
    if (-not (Close-Undoable $state)) { return $failures + "an undoable close failed" }
    [AgtermHeld]::Hold($ctrlShift, 0x5A, 1)
    if (-not (Wait-HeldCount $state $count)) { $failures += "Ctrl+Shift+Z with Settings in front left $(Get-HeldCount $state) sessions, not $count" }
    Save-Snapshot $Shell "settings-undo" $settings
    Close-Settings $settings $false | Out-Null

    Note "Ctrl+Shift+Z in a page's field stays the page's; outside its fields it reopens"
    & $front
    while ((Get-HeldCount $state) -lt 5) { New-PowerShellSession $state | Out-Null }
    $selected = @(Get-SessionNodes $state | Where-Object { $_.active })[0].id
    $page = Join-Path $Shell.Dir "held-keys-page.html"
    Set-Content $page @"
<!doctype html><title>held keys</title><body style="font:16px sans-serif;margin:0">
<textarea id="t" rows="3" cols="40" style="margin:16px"></textarea>
<div id="space" style="height:600px">space</div>
"@ -Encoding UTF8
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--js", "--target", $selected, "--follow")
    if (-not $open.ok) { return $failures + "overlay open replied $($open | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { $n = Get-Node $state $selected; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 45)) { return $failures + "the page never loaded" }
    Start-Sleep 1
    & $front
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return $failures + "no page frame on screen" }
    # the strip runs along the frame's top; the textarea sits under it, the empty space below that
    Click-In $frame 60 80
    [AgtermInput]::Stroke(0x41, $false)
    Start-Sleep -Milliseconds 300
    $count = Get-HeldCount $state
    if (-not (Close-Undoable $state)) { return $failures + "an undoable close failed" }
    [AgtermHeld]::Hold($ctrlShift, 0x5A, 1)
    Start-Sleep -Milliseconds 1500
    if ((Get-HeldCount $state) -ne $count - 1) { $failures += "Ctrl+Shift+Z in the page's textarea reopened a session" }
    Click-In $frame 60 -60
    $count = Get-HeldCount $state
    if (-not (Close-Undoable $state)) { return $failures + "an undoable close failed" }
    [AgtermHeld]::Hold($ctrlShift, 0x5A, 1)
    if (-not (Wait-HeldCount $state $count)) { $failures += "Ctrl+Shift+Z on the page left $(Get-HeldCount $state) sessions, not $count" }
    Save-Snapshot $Shell "page-undo"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $selected) | Out-Null
    $failures
}
