# The sidebar panel (umputun/agterm#1261, #770): an HTML file page docked above the sidebar footer, folded, shown again,
# reloaded, resized by dragging its top edge (#795), restored with its window and closed, each step read back from
# tree.sidebarPanel.
# Dot-sourced by shell-cases.ps1.

function Get-SidebarPanel([string]$State) { (Invoke-Ctl $State @("tree")).result.tree.sidebarPanel }

function Get-SidebarPanelFrame($Shell) {
    $Shell.Process.Refresh()
    # no session overlay is open, so the panel's frame is the one page frame on screen
    [AgtermWin32]::VisibleChildren($Shell.Process.MainWindowHandle, "agterm-page-overlay") | Select-Object -First 1
}

# Invoke-SidebarPanelDrag drags the panel's top edge in `Window` up by `Points` with real mouse input, which reaches the
# window only through the frame's and the sidebar's hit testing; an error string when it could not.
function Invoke-SidebarPanelDrag([IntPtr]$Window, [double]$Points) {
    $frame = [AgtermWin32]::VisibleChildren($Window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return "no panel frame to drag" }
    $oldDpi = [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4))
    try {
        $rect = Get-Rect $frame
        $scale = [AgtermWin32]::GetDpiForWindow($Window) / 96.0
        $x = $rect.Left + [int](60 * $scale)
        if (-not [AgtermInput]::Front($Window, $x, $rect.Top + [int](12 * $scale))) { return "could not bring the window forward for the drag" }
        [AgtermInput]::Drag($x, $rect.Top, $x, $rect.Top - [int][Math]::Round($Points * $scale))
        Start-Sleep -Milliseconds 400
    } finally {
        [AgtermWin32]::SetThreadDpiAwarenessContext($oldDpi) | Out-Null
    }
}

$shellCases["sidebar-panel"] = {
    param($Shell)
    $state = $Shell.State
    if (-not (Get-ShellWindow $Shell)) { return @("no visible agterm-shell window") }
    $page = Join-Path $Shell.Dir "panel.html"
    Set-Content -Encoding UTF8 $page @'
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>panel smoke</title></head>
<body><p>sidebar-panel-smoke</p><p id="loads"></p>
<script>document.getElementById("loads").textContent = "loaded at " + new Date().toLocaleTimeString();</script>
</body>
</html>
'@
    $failures = @()
    $open = Invoke-Ctl $state @("sidebar", "panel", "open", "--html", $page, "--js", "--height", "160")
    if (-not $open.ok) { return @("sidebar panel open replied $($open | ConvertTo-Json -Compress)") }
    $panel = Wait-Until { $p = Get-SidebarPanel $state; if ($p.state -eq "loaded" -and $p.title) { $p } } 45
    if (-not $panel) { return @("the panel never loaded: $(Get-SidebarPanel $state | ConvertTo-Json -Compress)") }
    if ($panel.file -ne (ConvertTo-WirePath $page)) { $failures += "tree file is '$($panel.file)'" }
    if ($panel.height -ne 160 -or $panel.title -ne "panel smoke" -or -not $panel.javascript) {
        $failures += "tree panel is $($panel | ConvertTo-Json -Compress)"
    }
    if (-not (Get-SidebarPanelFrame $Shell)) { $failures += "no visible panel frame after open" }
    Save-Snapshot $Shell "panel-open"

    foreach ($step in @(@{ Verb = "collapse"; Collapsed = $true }, @{ Verb = "expand"; Collapsed = $false })) {
        $reply = Invoke-Ctl $state @("sidebar", "panel", $step.Verb)
        if (-not $reply.ok) { $failures += "sidebar panel $($step.Verb) replied $($reply | ConvertTo-Json -Compress)"; continue }
        $p = Get-SidebarPanel $state
        if ([bool]$p.collapsed -ne $step.Collapsed) { $failures += "after $($step.Verb) the panel reads $($p | ConvertTo-Json -Compress)" }
        if ($p.id -ne $panel.id) { $failures += "$($step.Verb) replaced the page" }
        Start-Sleep -Milliseconds 600
        Save-Snapshot $Shell "panel-$($step.Verb)"
    }

    $reload = Invoke-Ctl $state @("sidebar", "panel", "reload")
    if (-not $reload.ok) { $failures += "sidebar panel reload replied $($reload | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Get-SidebarPanel $state).state -eq "loaded" } 30)) { $failures += "the reloaded panel never loaded again" }
    Start-Sleep -Milliseconds 600
    Save-Snapshot $Shell "panel-reload"

    Note "drag the panel's top edge up 40 pt (#795)"
    $dragged = Invoke-SidebarPanelDrag (Get-ShellWindow $Shell) 40
    if ($dragged -is [string]) { $failures += $dragged }
    else {
        $p = Get-SidebarPanel $state
        if ([Math]::Abs($p.height - 200) -gt 3 -or $p.id -ne $panel.id) { $failures += "after the drag the panel reads $($p | ConvertTo-Json -Compress)" }
    }
    $draggedHeight = (Get-SidebarPanel $state).height
    Save-Snapshot $Shell "panel-dragged"

    Note "restart the app with the panel folded"
    Invoke-Ctl $state @("sidebar", "panel", "collapse") | Out-Null
    Stop-Shell $Shell
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ CaseWaits = $true }
    $watchdog = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList @("-NoProfile", "-Command",
        "Start-Sleep -Seconds 90; Stop-Process -Id $($again.Process.Id) -Force -ErrorAction SilentlyContinue")
    try {
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the restarted app did not answer") }
        $restored = Wait-Until { $p = Get-SidebarPanel $state; if ($p.state -eq "loaded") { $p } } 45
        if (-not $restored) { $failures += "the restored panel never loaded: $(Get-SidebarPanel $state | ConvertTo-Json -Compress)" }
        elseif (-not $restored.collapsed -or $restored.file -ne (ConvertTo-WirePath $page) -or $restored.height -ne $draggedHeight) {
            $failures += "restored panel is $($restored | ConvertTo-Json -Compress)"
        }
        Start-Sleep -Milliseconds 600
        Save-Snapshot $again "panel-restored-collapsed"
        Invoke-Ctl $state @("sidebar", "panel", "expand") | Out-Null
        Start-Sleep -Milliseconds 600
        Save-Snapshot $again "panel-restored-expanded"

        $close = Invoke-Ctl $state @("sidebar", "panel", "close")
        if (-not $close.ok) { $failures += "sidebar panel close replied $($close | ConvertTo-Json -Compress)" }
        if (Get-SidebarPanel $state) { $failures += "close left the panel in tree" }
        if (Get-SidebarPanelFrame $again) { $failures += "close left the panel frame visible" }
        $none = Invoke-Ctl $state @("sidebar", "panel", "close")
        if ($none.error -ne "no sidebar panel") { $failures += "a second close replied $($none | ConvertTo-Json -Compress)" }
        Start-Sleep -Milliseconds 600
        Save-Snapshot $again "panel-closed"
    } finally {
        Stop-Process -Id $watchdog.Id -Force -ErrorAction SilentlyContinue
        Stop-Shell $again
    }
    $failures
}
