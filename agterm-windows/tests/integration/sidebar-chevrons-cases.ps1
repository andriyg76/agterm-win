# Settings > Interface's Workspace chevrons off: a workspace row draws no fold button and a click there selects it, while
# a top-level session keeps its companions' triangle. Settings > General's row click is off here, since a row click
# folds a workspace anywhere on its row (#816). Dot-sourced by shell-cases.ps1.

$shellPreparations["sidebar-chevrons"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") ('{"interface": {"hiddenInterfaceElements": ["workspaceChevrons", "workspaceIcons"]}, ' +
        '"general": {"workspaceRowClickExpands": false}}')
}

# Get-ButtonInk counts the pixels of the sidebar's `Row`-th row, left of its icon column, that differ from the row's
# background at its left edge.
function Get-ButtonInk($Shell, [IntPtr]$Window, [int]$Row) {
    $rect = Get-RowRect $Window $Row
    $scale = [AgtermWin32]::GetDpiForWindow($Window) / 96.0
    # a top-level entry's chevron column: 4 to 20 units in (SidebarLayout's leading and chevronColumn)
    $from = [int](4 * $scale); $to = [int](20 * $scale)
    $client = Get-ScreenPoint $Window 0 0
    $shot = Get-Shot $Window
    $at = { param($x, $y) $shot.Bitmap.GetPixel([int]$rect.X - $client.X + $x + $shot.X, [int]$rect.Y - $client.Y + $y + $shot.Y) }
    $ink = 0
    try {
        for ($y = 2; $y -lt [int]$rect.Height - 2; $y++) {
            $back = & $at 1 $y
            for ($x = $from; $x -lt $to; $x++) {
                $c = & $at $x $y
                if ([Math]::Abs($c.R - $back.R) + [Math]::Abs($c.G - $back.G) + [Math]::Abs($c.B - $back.B) -gt 60) { $ink++ }
            }
        }
    } finally { $shot.Bitmap.Dispose() }
    $ink
}

$shellCases["sidebar-chevrons"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $parent = (Invoke-Ctl $state @("session", "new", "--name", "parent", "--command", "cmd.exe /d /k")).result.id
    $dev = (Invoke-Ctl $state @("workspace", "new", "dev")).result.id
    $inside = (Invoke-Ctl $state @("session", "new", "--name", "inside", "--command", "cmd.exe /d /k", "--workspace", $dev)).result.id
    if (-not $parent -or -not $dev -or -not $inside) { return @("the case's sessions were not made") }
    Get-SessionNodes $state | ? { @($parent, $inside) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    $failures = @()
    $companion = Invoke-Ctl $state @("session", "duplicate", "--companion", "--target", $parent)
    if (-not $companion.ok) { return @("session duplicate --companion replied $($companion | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 3 } 15)) {
        return @("the window holds $(@(Get-SessionNodes $state).Count) sessions, not the 3 the case made")
    }
    Invoke-Ctl $state @("session", "select", "--target", $inside) | Out-Null
    Start-Sleep -Milliseconds 800
    if (-not (Get-SidebarView $window)) { return $failures + "no visible sidebar" }
    # rows: parent, its companion, dev, inside
    $parentInk = Get-ButtonInk $Shell $window 0
    $devInk = Get-ButtonInk $Shell $window 2
    if ($parentInk -lt 4) { $failures += "the top-level session's companion triangle is gone ($parentInk pixels in its button cell)" }
    if ($devInk -ne 0) { $failures += "the workspace row still draws a fold button ($devInk pixels in its button cell)" }
    Save-Snapshot $Shell "sidebar-chevrons-hidden"
    # a click where the chevron was selects the workspace and leaves it unfolded
    $view = Get-SidebarView $window
    $cell = [AgtermSidebarKeys]::ToClient($view, [int]((Get-RowRect $window 2).X + 12 * [AgtermWin32]::GetDpiForWindow($window) / 96),
        [int]((Get-RowRect $window 2).Y + (Get-RowRect $window 2).Height / 2))
    Click-Bar $view $cell.X $cell.Y
    Start-Sleep -Milliseconds 800
    $folded = @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $dev } | % { [bool]$_.collapsed })
    if ($folded.Count -ne 1 -or $folded[0]) { $failures += "a click on the hidden chevron folded the workspace (collapsed: $($folded -join ','))" }
    $failures
}

# A workspace's add-session "+" (#814): the pointer over a workspace row shows it at the row's trailing edge, and a click
# on it starts a session in that workspace, not beside the selection.
if (-not ("AgtermCursor" -as [type])) {
    Add-Type 'using System.Runtime.InteropServices; public static class AgtermCursor { [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y); }'
}
$shellCases["sidebar-add-session"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $kept = (Invoke-Ctl $state @("session", "new", "--name", "selected", "--command", "cmd.exe /d /k")).result.id
    $dev = (Invoke-Ctl $state @("workspace", "new", "dev")).result.id
    $inside = (Invoke-Ctl $state @("session", "new", "--name", "inside", "--command", "cmd.exe /d /k", "--workspace", $dev)).result.id
    if (-not $kept -or -not $dev -or -not $inside) { return @("the case's sessions were not made") }
    Get-SessionNodes $state | ? { @($kept, $inside) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    Invoke-Ctl $state @("session", "select", "--target", $kept) | Out-Null
    [AgtermSidebarKeys]::MoveWindow($window, 40, 40, 760, 360, $true) | Out-Null
    Start-Sleep -Milliseconds 800
    $view = Get-SidebarView $window
    if (-not $view) { return @("no visible sidebar") }
    $row = @(Get-SidebarEntries $view | ? Name -eq "dev")[0]
    if (-not $row) { return @("the drawn sidebar has no 'dev' workspace") }
    $failures = @()
    # SidebarLayout's add rect: statusSide (18) wide, ending trailing (8) units before the row's edge, since rows that fit
    # leave no strip for a scroll bar (#829)
    $scale = [AgtermWin32]::GetDpiForWindow($window) / 96.0
    $plus = [pscustomobject]@{ X = [int]($row.Rect.X + $row.Rect.Width - (8 + 9) * $scale); Y = [int]($row.Rect.Y + $row.Rect.Height / 2) }
    [AgtermCursor]::SetCursorPos($plus.X - [int](60 * $scale), $plus.Y) | Out-Null
    Start-Sleep -Milliseconds 100
    [AgtermCursor]::SetCursorPos($plus.X, $plus.Y) | Out-Null
    Start-Sleep -Milliseconds 400
    Save-Snapshot $Shell "sidebar-add-session-hover"
    $cell = [AgtermSidebarKeys]::ToClient($view, $plus.X, $plus.Y)
    Click-Bar $view $cell.X $cell.Y
    if (-not (Wait-Until { @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $dev } | % { $_.sessions }).Count -eq 2 } 10)) {
        $failures += "a click on dev's + left it with $(@((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $dev } | % { $_.sessions }).Count) session(s), not 2"
    }
    if (@(Get-SessionNodes $state).Count -ne 3) { $failures += "the window holds $(@(Get-SessionNodes $state).Count) sessions after the +, not 3" }
    Start-Sleep -Milliseconds 400
    Save-Snapshot $Shell "sidebar-add-session-added"

    # rows that no longer fit make room for the scroll bar: the + moves left with the client edge and still adds (#829)
    Note "a scrolling sidebar keeps the + clickable beside the scroll bar"
    foreach ($n in 1..14) { Invoke-Ctl $state @("session", "new", "--name", "more $n", "--command", "cmd.exe /d /k", "--workspace", $dev, "--no-select") | Out-Null }
    $before = @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $dev } | % { $_.sessions }).Count
    $wide = $row.Rect.Width
    $row = Wait-Until { $r = @(Get-SidebarEntries $view | ? Name -eq "dev")[0]; if ($r -and $r.Rect.Width -lt $wide) { $r } } 5
    if (-not $row) { return $failures + "more sessions than fit never showed the scroll bar (dev's row stayed $wide wide)" }
    # UI Automation's row ends at the client edge, which the shown scroll bar moves in by the strip the rows leave it
    $plus = [pscustomobject]@{ X = [int]($row.Rect.X + $row.Rect.Width - (8 + 9) * $scale); Y = [int]($row.Rect.Y + $row.Rect.Height / 2) }
    [AgtermCursor]::SetCursorPos($plus.X - [int](60 * $scale), $plus.Y) | Out-Null
    Start-Sleep -Milliseconds 100
    [AgtermCursor]::SetCursorPos($plus.X, $plus.Y) | Out-Null
    Start-Sleep -Milliseconds 400
    Save-Snapshot $Shell "sidebar-add-session-scrolling"
    $cell = [AgtermSidebarKeys]::ToClient($view, $plus.X, $plus.Y)
    Click-Bar $view $cell.X $cell.Y
    if (-not (Wait-Until { @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $dev } | % { $_.sessions }).Count -eq $before + 1 } 10)) {
        $failures += "with the scroll bar shown, a click on dev's + did not add a session"
    }
    [AgtermCursor]::SetCursorPos(0, 0) | Out-Null
    $failures
}
