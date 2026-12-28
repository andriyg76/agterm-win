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
    // HoldFor is Hold with the repeats `interval` ms apart, as a key held at the keyboard's repeat rate
    public static void HoldFor(byte[] mods, byte key, int downs, int interval) {
        foreach (byte m in mods) keybd_event(m, Scan(m), 0, UIntPtr.Zero);
        for (int i = 0; i < downs; i++) { keybd_event(key, Scan(key), Extended(key), UIntPtr.Zero); System.Threading.Thread.Sleep(interval); }
        keybd_event(key, Scan(key), Extended(key) | 2, UIntPtr.Zero);
        for (int i = mods.Length - 1; i >= 0; i--) keybd_event(mods[i], Scan(mods[i]), 2, UIntPtr.Zero);
    }
}
'@

Add-Type -Namespace AgtermForeground -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr window, System.Text.StringBuilder text, int count);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr window, System.Text.StringBuilder text, int count);
'@

# Foreign-Front is the failure when a window of another program holds the front: neither agterm's nor the case's own,
# nor the desktop or taskbar. Such a window (an update or welcome prompt) breaks the case's setup, so the case stops
# with its title instead of reading what the keys or clicks did not do; nothing when no such window is in front.
function Foreign-Front($Shell) {
    $front = [AgtermForeground.Win]::GetForegroundWindow()
    if ($front -eq [IntPtr]::Zero) { return $null }
    $owner = [uint32]0
    [AgtermForeground.Win]::GetWindowThreadProcessId($front, [ref]$owner) | Out-Null
    if ($owner -eq $Shell.Process.Id -or $owner -eq $PID) { return $null }
    $class = New-Object System.Text.StringBuilder 64
    [AgtermForeground.Win]::GetClassNameW($front, $class, 64) | Out-Null
    if (@("Progman", "WorkerW", "Shell_TrayWnd") -contains "$class") { return $null }
    $title = New-Object System.Text.StringBuilder 128
    [AgtermForeground.Win]::GetWindowTextW($front, $title, 128) | Out-Null
    "another window is in front: '$title' ($class)"
}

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
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
    $count = Get-HeldCount $state
    [AgtermHeld]::Hold($ctrlShift, 0x54, 5)
    if (-not (Wait-HeldCount $state ($count + 1))) { $failures += "a held Ctrl+Shift+T took $count sessions to $(Get-HeldCount $state), not $($count + 1)" }

    Note "a held Ctrl+Alt+Right steps once per repeat"
    while ((Get-HeldCount $state) -lt 5) { New-PowerShellSession $state | Out-Null }
    $nodes = @(Get-SessionNodes $state)
    Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
    Start-Sleep -Milliseconds 500
    & $front
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
    [AgtermHeld]::Hold([byte[]]@(0x11, 0x12), 0x27, 3)
    Start-Sleep -Milliseconds 600
    $active = [array]::IndexOf(@(Get-SessionNodes $state | ForEach-Object { [bool]$_.active }), $true)
    if ($active -ne 3) { $failures += "a held Ctrl+Alt+Right for 3 key-downs from row 0 reached row $active, not 3" }

    Note "a held custom command runs once; a held leader tail steps once"
    $ticks = Join-Path $state "ticks.txt"
    & $front
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
    [AgtermHeld]::Hold([byte[]]@(0x11, 0x12), 0x4B, 4)
    Wait-Until { Test-Path $ticks } 5 | Out-Null
    Start-Sleep 2
    $ran = if (Test-Path $ticks) { @(Get-Content $ticks | Where-Object { $_ -match "tick" }).Count } else { 0 }
    if ($ran -ne 1) { $failures += "a held custom command ran $ran times, not once" }
    Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
    Start-Sleep -Milliseconds 500
    & $front
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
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
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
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
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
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
    if (-not (Wait-Until { $n = Get-Node $state $selected; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 45)) { return $failures + "the page never loaded$(Get-PageFault $state $selected)" }
    Start-Sleep 1
    & $front
    $foreign = Foreign-Front $Shell; if ($foreign) { return $failures + $foreign }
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

# A held step on a busy window: a session switch can take longer than the key's repeat on a loaded machine, and Windows
# then merges the repeats queued meanwhile into one WM_KEYDOWN counted in its low word. Each case holds Ctrl+Alt+Right
# for 3 key-downs from row 0 of five sessions, 30 times, and expects row 3 every time, with the step mapped alone and
# beside a repeating leader sequence (the 1-in-10 loss reported for 0.49.2).
foreach ($pair in @(@("held-step-plain", "map ctrl+alt+right next_session"),
                    @("held-step-leader", "map ctrl+alt+right|ctrl+alt+l>n --repeat next_session"))) {
    $shellPreparations[$pair[0]] = [scriptblock]::Create(@"
param(`$state)
`$config = Join-Path `$state "config"
New-Item -ItemType Directory -Force `$config | Out-Null
Set-Content (Join-Path `$config "keymap.conf") @("$($pair[1])")
"@)
    $shellCaseLimits[$pair[0]] = 480
}

function Invoke-HeldSteps($Shell, [int]$Runs) {
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$rect) | Out-Null
    while ((Get-HeldCount $state) -lt 5) { New-PowerShellSession $state | Out-Null }
    Start-Sleep 2
    $activeRow = { [array]::IndexOf(@(Get-SessionNodes $state | ForEach-Object { [bool]$_.active }), $true) }
    $missed = @()
    for ($n = 1; $n -le $Runs; $n++) {
        $nodes = @(Get-SessionNodes $state)
        Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
        Start-Sleep -Milliseconds 400
        [AgtermInput]::Front($window, $rect.Right - 700, $rect.Top + 12) | Out-Null
        Start-Sleep -Milliseconds 200
        [AgtermHeld]::Hold([byte[]]@(0x11, 0x12), 0x27, 3)
        Wait-Until { (& $activeRow) -ge 3 } 4 | Out-Null
        # a step past row 3 would show by now too
        Start-Sleep -Milliseconds 400
        $row = & $activeRow
        if ($row -ne 3) { $missed += "run $n reached row $row" }
    }
    Note "$($Runs - $missed.Count) of $Runs held runs reached row 3"
    if ($missed) { @("$($missed.Count) of $Runs held Ctrl+Alt+Right runs did not reach row 3: $($missed -join ', ')") } else { @() }
}
$shellCases["held-step-plain"] = { param($Shell) Invoke-HeldSteps $Shell 30 }
$shellCases["held-step-leader"] = { param($Shell) Invoke-HeldSteps $Shell 30 }

# A long hold: Ctrl+Alt+Right held for a second at 30 repeats a second, with the machine as it is, with every core busy
# and with each switch held 300 ms by a test hook. Each repeat is one step, however Windows merged them while a switch ran, so the steps the app log counts equal
# the key-downs; and the steps a merged message carries run as one switch, so the selection settles within a switch of
# the key's release instead of stepping on after it.
foreach ($name in "held-step-long", "held-step-long-loaded", "held-step-long-slow") {
    $shellPreparations[$name] = {
        param($state)
        $config = Join-Path $state "config"
        New-Item -ItemType Directory -Force $config | Out-Null
        Set-Content (Join-Path $config "keymap.conf") @("map ctrl+alt+right next_session")
    }
    $shellCaseLimits[$name] = 300
}

function Invoke-LongHold($Shell, [switch]$Loaded) {
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$rect) | Out-Null
    while ((Get-HeldCount $state) -lt 5) { New-PowerShellSession $state | Out-Null }
    Start-Sleep 2
    $log = Join-Path $state "agterm-win.log"
    $activeID = { @(Get-SessionNodes $state | Where-Object { $_.active })[0].id }
    $burners = @()
    if ($Loaded) {
        $burners = 1..[Environment]::ProcessorCount | ForEach-Object {
            Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile", "-Command", "`$end = (Get-Date).AddSeconds(90); while ((Get-Date) -lt `$end) {}"
        }
        Start-Sleep 2
    }
    $failures = @()
    try {
        foreach ($round in 1..3) {
            $nodes = @(Get-SessionNodes $state)
            Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
            Start-Sleep -Milliseconds 600
            [AgtermInput]::Front($window, $rect.Right - 700, $rect.Top + 12) | Out-Null
            Start-Sleep -Milliseconds 300
            $mark = @(Get-Content $log -Encoding UTF8).Count
            $downs = 30
            [AgtermHeld]::HoldFor([byte[]]@(0x11, 0x12), 0x27, $downs, 33)
            $up = Get-Date
            # the selection's last change after the key-up: watched until it holds for 3 s
            $last = $up; $current = & $activeID
            while (((Get-Date) - $last).TotalSeconds -lt 3 -and ((Get-Date) - $up).TotalSeconds -lt 60) {
                $now = & $activeID
                if ($now -ne $current) { $current = $now; $last = Get-Date }
            }
            $lag = [int](($last - $up).TotalMilliseconds)
            $lines = @(Get-Content $log -Encoding UTF8 | Select-Object -Skip $mark | Where-Object { $_ -match "native shell: nextSession" })
            $steps = ($lines | ForEach-Object { if ($_ -match "nextSession x(\d+)") { [int]$Matches[1] } else { 1 } } | Measure-Object -Sum).Sum
            Note "round ${round}: $downs key-downs, $($lines.Count) messages, $steps steps, last switch $lag ms after the key-up"
            if ($steps -ne $downs) { $failures += "round ${round}: $downs key-downs took $steps steps" }
            if ($lag -gt 2500) { $failures += "round ${round}: the selection still moved $lag ms after the key-up" }
        }
    } finally {
        $burners | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
    }
    $failures
}
$shellCases["held-step-long"] = { param($Shell) Invoke-LongHold $Shell }
$shellCases["held-step-long-loaded"] = { param($Shell) Invoke-LongHold $Shell -Loaded }
# the slow-session-step hook holds each switch 300 ms, so Windows merges the repeats on a fast machine too
$shellLaunches["held-step-long-slow"] = @{ Environment = { param($state) @{ AGTERM_TEST_HOOKS = "slow-session-step"; AGTERM_WIN_TEST_STEP_MS = "300" } } }
$shellCases["held-step-long-slow"] = { param($Shell) Invoke-LongHold $Shell }

# A merged repeat passes over sessions without visiting them: one WM_KEYDOWN carrying 3 repeats of Ctrl+Alt+Right steps
# from row 0 to row 3 in one switch, and rows 1 and 2, which a notification left unseen, stay unseen.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AgtermMerged {
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr process);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("user32.dll")] static extern bool GetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern bool SetKeyboardState(byte[] state);
    [DllImport("user32.dll")] static extern IntPtr GetFocus();
    [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint MapVirtualKeyW(uint code, uint type);
    static uint thread;
    static void Mods(bool down) {
        var state = new byte[256];
        GetKeyboardState(state);
        state[0x11] = state[0xA2] = state[0x12] = state[0xA4] = (byte)(down ? 0x80 : 0);
        SetKeyboardState(state);
    }
    // Press holds Ctrl and Alt in `window`'s thread key state and posts its focus one extended WM_KEYDOWN for `key`
    // whose repeat count is `count`, as Windows leaves one after merging a held key's repeats; false without a focus
    public static bool Press(IntPtr window, byte key, int count) {
        thread = GetWindowThreadProcessId(window, IntPtr.Zero);
        if (!AttachThreadInput(GetCurrentThreadId(), thread, true)) return false;
        Mods(true);
        IntPtr focus = GetFocus();
        long lParam = (long)(uint)(count & 0xFFFF) | ((long)MapVirtualKeyW(key, 0) << 16) | (1L << 24);
        return focus != IntPtr.Zero && PostMessageW(focus, 0x0100, (IntPtr)key, (IntPtr)lParam);
    }
    public static void Release() {
        Mods(false);
        AttachThreadInput(GetCurrentThreadId(), thread, false);
    }
}
'@

$shellPreparations["held-step-passed-over"] = $shellPreparations["held-step-long"]
$shellCases["held-step-passed-over"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$rect) | Out-Null
    while ((Get-HeldCount $state) -lt 5) { New-PowerShellSession $state | Out-Null }
    Start-Sleep 2
    $nodes = @(Get-SessionNodes $state)
    Invoke-Ctl $state @("session", "select", "--target", $nodes[0].id) | Out-Null
    foreach ($row in 1, 2) { Invoke-Ctl $state @("notify", "passed over", "--target", $nodes[$row].id) | Out-Null }
    if (-not (Wait-Until { (Get-Node $state $nodes[1].id).unseen -and (Get-Node $state $nodes[2].id).unseen } 5)) {
        Skip-Step "a notification left rows 1 and 2 without an unseen mark, so there is nothing for a pass to keep"
        return @()
    }
    [AgtermInput]::Front($window, $rect.Right - 700, $rect.Top + 12) | Out-Null
    Start-Sleep -Milliseconds 500
    $log = Join-Path $state "agterm-win.log"
    $mark = @(Get-Content $log -Encoding UTF8).Count
    $failures = @()
    try {
        if (-not [AgtermMerged]::Press($window, 0x27, 3)) { return @("the window had no keyboard focus to post the key to") }
        Wait-Until { (Get-Active $state).id -eq $nodes[3].id } 5 | Out-Null
    } finally {
        [AgtermMerged]::Release()
    }
    Start-Sleep -Milliseconds 500
    $active = [array]::IndexOf(@(Get-SessionNodes $state | ForEach-Object { [bool]$_.active }), $true)
    if ($active -ne 3) { $failures += "one Ctrl+Alt+Right carrying 3 repeats from row 0 reached row $active, not 3" }
    $steps = @(Get-Content $log -Encoding UTF8 | Select-Object -Skip $mark | Where-Object { $_ -match "native shell: nextSession" })
    if ($steps.Count -ne 1 -or $steps[0] -notmatch "x3") { $failures += "the app log shows the switch as: $($steps -join ' | ')" }
    foreach ($row in 1, 2) {
        if (-not (Get-Node $state $nodes[$row].id).unseen) { $failures += "row $row, passed over, lost its unseen mark" }
    }
    $failures
}
