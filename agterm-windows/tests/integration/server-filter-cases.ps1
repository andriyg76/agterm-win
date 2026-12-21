# server-workspace-filter (#336): a server window narrows its sidebar to the workspaces in focus as a local window does:
# Focus Workspace and Toggle Workspace Filter from the window (menu command, footer button, row menu), `agtermctl
# workspace focus|filter --window` from this PC, and the filter holds while the server's catalog changes. Dot-sourced
# by shell-cases.ps1 after local-server-cases.ps1, sidebar-own-cases.ps1 and sidebar-menu-cases.ps1, whose helpers it uses.

# Get-ServerRows are the names of the server window's drawn sidebar rows, top to bottom.
function Get-ServerRows([IntPtr]$Window) {
    $view = Get-SidebarView $Window
    if ($view) { @(Get-SidebarEntries $view | % Name) } else { @() }
}

function Get-ServerTree([string]$State, [string]$Window) { (Invoke-Ctl $State @("tree", "--window", $Window)).result.tree }

$shellPreparations["server-workspace-filter"] = { param($state) Start-LocalServer $state }
$shellCaseLimits["server-workspace-filter"] = 300
$shellTeardowns["server-workspace-filter"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-workspace-filter"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $failures = @()

    Note "two server workspaces with a session each"
    foreach ($name in @("alpha", "beta")) {
        $made = Invoke-LocalServerCtl @("workspace", "new", $name)
        if ($made.Code -ne 0) { return @("server workspace new $name exited $($made.Code): $($made.Out)") }
        $made = Invoke-LocalServerCtl @("session", "new", "--workspace-name", $name, "--name", "$name-1", "--no-select")
        if ($made.Code -ne 0) { return @("server session new in $name exited $($made.Code): $($made.Out)") }
    }
    $open = Open-ServerWindow $Shell $localServerBackend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $id = (Get-RemoteWindow $state $localServerBackend.Name).id
    $ws = @{}
    $tree = Wait-Until { $t = Get-ServerTree $state $id; if (@($t.workspaces | ? { $_.name -in @("alpha", "beta") }).Count -eq 2) { $t } } 30
    if (-not $tree) { return @("the server window never listed alpha and beta: $(Get-ServerTree $state $id | ConvertTo-Json -Depth 4 -Compress)") }
    foreach ($w in $tree.workspaces) { if ($w.name) { $ws[$w.name] = $w } }
    Start-Sleep -Milliseconds 800
    Note "rows before: $((Get-ServerRows $window) -join ', ')"
    Save-Snapshot $Shell "filter-0-before" $window

    Note "select alpha-1 in the server window"
    $alphaSession = @($ws.alpha.sessions)[0].id
    $sel = Invoke-Ctl $state @("session", "select", "--target", $alphaSession, "--window", $id)
    Note "session select --window replied $($sel | ConvertTo-Json -Compress)"
    if (-not $sel.ok) {
        $rows = Get-ServerRows $window
        $row = [array]::IndexOf($rows, "alpha-1")
        if ($row -ge 0) { Click-Row $window $row }
    }
    Start-Sleep -Milliseconds 500

    Note "Focus Workspace, as the menu, a key or the palette run it"
    [AgtermWin32]::PostMessageW($window, 0x8015, [IntPtr]37, [IntPtr]::Zero) | Out-Null
    $on = Wait-Until { $t = Get-ServerTree $state $id; if ($t.workspaceFilter) { $t } } 5
    $rows = Get-ServerRows $window
    Note "after Focus Workspace: filter=$($on.workspaceFilter) focused=$((@($on.workspaces | ? focused | % name)) -join ',') rows=$($rows -join ', ')"
    if (-not $on) { $failures += "Focus Workspace left the server window unfiltered: $(Get-ServerTree $state $id | ConvertTo-Json -Depth 3 -Compress)" }
    elseif ($rows -contains "beta") { $failures += "with alpha in focus the server sidebar still draws beta: $($rows -join ', ')" }
    Start-Sleep -Milliseconds 400
    Save-Snapshot $Shell "filter-1-focused" $window

    Note "the filter holds while the server adds a workspace and a session"
    Invoke-LocalServerCtl @("workspace", "new", "gamma") | Out-Null
    Invoke-LocalServerCtl @("session", "new", "--workspace-name", "alpha", "--name", "alpha-2", "--no-select") | Out-Null
    $grown = Wait-Until { $t = Get-ServerTree $state $id; if (@($t.workspaces | ? { $_.name -eq "gamma" }).Count) { $t } } 15
    Start-Sleep -Milliseconds 800
    $rows = Get-ServerRows $window
    Note "after the server's change: filter=$($grown.workspaceFilter) rows=$($rows -join ', ')"
    if (-not $grown.workspaceFilter) { $failures += "the server's catalog change dropped the filter" }
    if ($rows -contains "gamma" -or $rows -contains "beta") { $failures += "after the server's change the filtered sidebar draws $($rows -join ', ')" }
    if ($rows -notcontains "alpha-2") { $failures += "the new session in alpha is not drawn: $($rows -join ', ')" }
    Save-Snapshot $Shell "filter-2-catalog" $window

    Note "Toggle Workspace Filter takes it off"
    [AgtermWin32]::PostMessageW($window, 0x8015, [IntPtr]38, [IntPtr]::Zero) | Out-Null
    $off = Wait-Until { $t = Get-ServerTree $state $id; if ($t -and -not $t.workspaceFilter) { $t } } 5
    Start-Sleep -Milliseconds 400
    $rows = Get-ServerRows $window
    Note "after Toggle: filter=$($off.workspaceFilter) rows=$($rows -join ', ')"
    if (-not $off) { $failures += "Toggle Workspace Filter did not take the server window's filter off" }
    elseif ($rows -notcontains "beta") { $failures += "unfiltered, the server sidebar lacks beta: $($rows -join ', ')" }
    Save-Snapshot $Shell "filter-3-off" $window

    Note "the footer button puts it back"
    $button = [AgtermSettings]::GetDlgItem($window, 38)
    if ($button -eq [IntPtr]::Zero) { $failures += "the server window has no footer filter button" }
    else {
        [AgtermWin32]::PostMessageW($button, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        $again = Wait-Until { (Get-ServerTree $state $id).workspaceFilter } 5
        Note "after the footer button: filter=$again rows=$((Get-ServerRows $window) -join ', ')"
        if (-not $again) { $failures += "the footer button did not filter the server window" }
        Save-Snapshot $Shell "filter-4-button" $window
    }

    # the filter and focus are this window's view, which the server does not hold: a pane of the server is refused,
    # as with the dashboard, and the commands go to this PC's agterm with --window
    Note "the server's own agtermctl, as a pane of it would run it"
    $served = Invoke-LocalServerCtl @("workspace", "filter", "off")
    Note "server workspace filter off exited $($served.Code): $($served.Out)"
    $betaID = @((Get-ServerTree $state $id).workspaces | ? { $_.name -eq "beta" } | % id)[0]
    $servedFocus = Invoke-LocalServerCtl @("workspace", "focus", "on", "--target", $betaID)
    Note "server workspace focus on beta exited $($servedFocus.Code): $($servedFocus.Out)"
    $after = Get-ServerTree $state $id
    Note "after the server's commands: filter=$($after.workspaceFilter) focused=$((@($after.workspaces | ? focused | % name)) -join ',')"
    if ($served.Code -eq 0 -or $served.Out -notmatch "not available on agterm-server") { $failures += "agterm-server's workspace filter answered $($served.Code): $($served.Out)" }
    if ($servedFocus.Code -eq 0 -or $servedFocus.Out -notmatch "not available on agterm-server") { $failures += "agterm-server's workspace focus answered $($servedFocus.Code): $($servedFocus.Out)" }
    if (-not $after.workspaceFilter) { $failures += "the server's refused command changed the window's filter" }

    Note "this PC's agtermctl with --window"
    $filterOff = Invoke-Ctl $state @("workspace", "filter", "off", "--window", $id)
    $focusBeta = Invoke-Ctl $state @("workspace", "focus", "on", "--target", $betaID, "--window", $id)
    $t = Get-ServerTree $state $id
    $rows = Get-ServerRows $window
    Note "workspace filter off --window: $($filterOff | ConvertTo-Json -Compress); focus on beta --window: $($focusBeta | ConvertTo-Json -Compress); filter=$($t.workspaceFilter) focused=$((@($t.workspaces | ? focused | % name)) -join ',') rows=$($rows -join ', ')"
    if (-not $filterOff.ok) { $failures += "workspace filter off --window replied $($filterOff | ConvertTo-Json -Compress)" }
    if (-not $focusBeta.ok) { $failures += "workspace focus on beta --window replied $($focusBeta | ConvertTo-Json -Compress)" }
    elseif (-not $t.workspaceFilter -or $rows -contains "alpha") { $failures += "focus on beta --window draws $($rows -join ', ')" }
    Save-Snapshot $Shell "filter-5-ctl-beta" $window

    Note "the row menu's Toggle Workspace Filter"
    $rows = Get-ServerRows $window
    $row = [array]::IndexOf($rows, "beta")
    if ($row -ge 0) {
        $menu = Open-RowMenu $Shell $window $row
        if (-not $menu) { $failures += "the beta row opened no menu" }
        else {
            Note "beta row menu: $(([AgtermWin32]::MenuTitles($menu)) -join ' | ')"
            $was = (Get-ServerTree $state $id).workspaceFilter
            if (-not (Choose-MenuItem $Shell $menu "Toggle Workspace Filter")) { $failures += "the beta row menu has no Toggle Workspace Filter" }
            elseif (-not (Wait-Until { (Get-ServerTree $state $id).workspaceFilter -ne $was } 5)) { $failures += "the row menu's toggle left the filter at $was" }
        }
    }
    Save-Snapshot $Shell "filter-6-row-menu" $window

    Note "the window opens again with its focus"
    Invoke-Ctl $state @("workspace", "filter", "on", "--window", $id) | Out-Null
    Start-Sleep -Milliseconds 800
    Invoke-Ctl $state @("window", "close", $id) | Out-Null
    if (Wait-Until { -not (Get-ServerShellWindow $Shell 1) } 15) {
        $again = Open-ServerWindow $Shell $localServerBackend.Name
        if (-not $again.Failure) {
            Start-Sleep -Milliseconds 1500
            $t = Get-ServerTree $state $id
            Note "reopened: filter=$($t.workspaceFilter) focused=$((@($t.workspaces | ? focused | % name)) -join ',') rows=$((Get-ServerRows $again.Window) -join ', ')"
            Save-Snapshot $Shell "filter-7-reopened" $again.Window
            if (-not $t.workspaceFilter -or -not @($t.workspaces | ? focused).Count) { $failures += "the server window opened again without its focus and filter" }
        } else { $failures += "the server window did not open again: $($again.Failure)" }
    } else { $failures += "the server window did not close" }
    $failures
}
