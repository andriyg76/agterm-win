# Back and Forward through the sessions a window showed, as on macOS (#495): the next-session key records visits,
# Alt+Left/Alt+Right and `session go --to back|forward` step them, a control selection records none, and the tree
# reports what can step. Dot-sourced by shell-cases.ps1.

if (-not ("AgtermAltKey" -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class AgtermAltKey {
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    // Arrow presses an arrow under Alt, flagged extended as the keyboard's own arrows are.
    public static void Arrow(byte key) {
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        keybd_event(key, 0, 1, UIntPtr.Zero);
        keybd_event(key, 0, 3, UIntPtr.Zero);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
    }
}
"@
}

$shellPreparations["session-history"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"interface": {"shownInterfaceElements": ["backForward"]}}'
}

$shellCases["session-history"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $ids = @{}
    foreach ($name in @("a", "b", "c")) {
        $ids[$name] = (Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")).result.id
        if (-not $ids[$name]) { return @("session new $name failed") }
    }
    Get-SessionNodes $state | ? { $ids.Values -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 3 } 15)) { return @("the window holds $(@(Get-SessionNodes $state).Count) sessions, not 3") }
    $failures = @()
    $name = { $s = Get-Active $state; if ($s) { ($ids.GetEnumerator() | ? { $_.Value -eq $s.id }).Name } }
    $tree = { (Invoke-Ctl $state @("tree")).result.tree }
    $expect = { param($want, $what) if (-not (Wait-Until { (& $name) -eq $want } 3)) { "$what selected $(& $name), not $want" } }
    Invoke-Ctl $state @("session", "select", "--target", $ids["a"]) | Out-Null
    if ((& $tree).canGoBack -eq $true) { $failures += "a control selection alone gave the window a Back" }
    if ($script:InFront -and -not (Bring-Front $window)) { return $failures + "the window did not come to the front" }
    # Ctrl+Alt+Right: the next session, a user's move
    foreach ($step in @("b", "c")) {
        Send-Chord $window ([byte]0x27) $false $true
        $failures += @(& $expect $step "next session")
    }
    $flags = & $tree
    if ($flags.canGoBack -ne $true -or $flags.canGoForward -eq $true) { $failures += "after a, b, c the tree reports back $($flags.canGoBack), forward $($flags.canGoForward)" }
    [AgtermAltKey]::Arrow(0x25)
    $failures += @(& $expect "b" "Alt+Left")
    $back = Invoke-Ctl $state @("session", "go", "--to", "back")
    if ($back.result.id -ne $ids["a"]) { $failures += "session go --to back replied $($back | ConvertTo-Json -Compress)" }
    $none = Invoke-Ctl $state @("session", "go", "--to", "back")
    if ($none.ok -or $none.error -ne "no session to go back to") { $failures += "a Back from the oldest visit replied $($none | ConvertTo-Json -Compress)" }
    $flags = & $tree
    if ($flags.canGoBack -eq $true -or $flags.canGoForward -ne $true) { $failures += "at a the tree reports back $($flags.canGoBack), forward $($flags.canGoForward)" }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "session-history-title-bar"
    [AgtermAltKey]::Arrow(0x27)
    $failures += @(& $expect "b" "Alt+Right")
    # a control selection keeps the forward visit a recorded one would drop
    Invoke-Ctl $state @("session", "select", "--target", $ids["a"]) | Out-Null
    $forward = Invoke-Ctl $state @("session", "go", "--to", "forward")
    if ($forward.result.id -ne $ids["c"]) { $failures += "Forward after a control selection replied $($forward | ConvertTo-Json -Compress)" }
    $failures
}
