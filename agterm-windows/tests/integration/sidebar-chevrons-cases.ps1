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
