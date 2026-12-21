# server-sidebar-panel (#795): a server window shows a sidebar panel of this PC's own, `--window` and `--all-windows`
# reach it, a drag on its top edge sets its height, and the window keeps it when it opens again. Dot-sourced by
# shell-cases.ps1 after local-server-cases.ps1 and sidebar-panel-cases.ps1, whose helpers it uses.

function Get-ServerPanel([string]$State, [string]$Window) { (Invoke-Ctl $State @("tree", "--window", $Window)).result.tree.sidebarPanel }

$shellPreparations["server-sidebar-panel"] = { param($state) Start-LocalServer $state }
$shellCaseLimits["server-sidebar-panel"] = 300
$shellTeardowns["server-sidebar-panel"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-sidebar-panel"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $page = Join-Path $Shell.Dir "server-panel.html"
    Set-Content -Encoding UTF8 $page '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>server panel</title></head><body><p>on this PC</p></body></html>'
    $open = Open-ServerWindow $Shell $localServerBackend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $id = (Get-RemoteWindow $state $localServerBackend.Name).id
    $failures = @()

    Note "open the panel in the server window by its id"
    $opened = Invoke-Ctl $state @("sidebar", "panel", "open", "--html", $page, "--height", "160", "--window", $id)
    if (-not $opened.ok) { return @("sidebar panel open --window replied $($opened | ConvertTo-Json -Compress)") }
    $panel = Wait-Until { $p = Get-ServerPanel $state $id; if ($p.state -eq "loaded" -and $p.title) { $p } } 45
    if (-not $panel) { return @("the server window's panel never loaded: $(Get-ServerPanel $state $id | ConvertTo-Json -Compress)") }
    if ($panel.title -ne "server panel" -or $panel.height -ne 160) { $failures += "server tree panel is $($panel | ConvertTo-Json -Compress)" }
    if (-not ([AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1)) { $failures += "no visible panel frame in the server window" }
    Start-Sleep -Milliseconds 600
    Save-Snapshot $Shell "server-panel-open" $window

    Note "drag its top edge up 40 pt"
    $dragged = Invoke-SidebarPanelDrag $window 40
    if ($dragged -is [string]) { $failures += $dragged }
    elseif (-not (Wait-Until { [Math]::Abs((Get-ServerPanel $state $id).height - 200) -le 3 } 5)) {
        $failures += "after the drag the server panel reads $(Get-ServerPanel $state $id | ConvertTo-Json -Compress)"
    }
    $height = (Get-ServerPanel $state $id).height
    Save-Snapshot $Shell "server-panel-dragged" $window

    Note "the window opens again with its panel"
    Invoke-Ctl $state @("window", "close", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-ServerShellWindow $Shell 1) } 15)) { return $failures + @("the server window did not close") }
    $again = Open-ServerWindow $Shell $localServerBackend.Name
    if ($again.Failure) { return $failures + @($again.Failure) }
    $restored = Wait-Until { $p = Get-ServerPanel $state $id; if ($p.state -eq "loaded") { $p } } 45
    if (-not $restored -or $restored.height -ne $height -or $restored.file -ne (ConvertTo-WirePath $page)) {
        $failures += "the reopened server window's panel is $(Get-ServerPanel $state $id | ConvertTo-Json -Compress)"
    }
    Start-Sleep -Milliseconds 600
    Save-Snapshot $Shell "server-panel-reopened" $again.Window

    Note "--all-windows reaches the local and the server window"
    $all = Invoke-Ctl $state @("sidebar", "panel", "open", "--html", $page, "--all-windows")
    if ($all.result.text -ne "opened in 2 window(s)") { $failures += "sidebar panel open --all-windows replied $($all | ConvertTo-Json -Compress)" }
    $local = ((Invoke-Ctl $state @("window", "list")).result.windows | ? { -not $_.remote } | Select-Object -First 1).id
    if (-not (Get-ServerPanel $state $local) -or -not (Get-ServerPanel $state $id)) { $failures += "--all-windows left a window without its panel" }
    foreach ($w in @($local, $id)) {
        $closed = Invoke-Ctl $state @("sidebar", "panel", "close", "--window", $w)
        if (-not $closed.ok) { $failures += "sidebar panel close --window $w replied $($closed | ConvertTo-Json -Compress)" }
    }
    if (Get-ServerPanel $state $id) { $failures += "close left the server window's panel in its tree" }
    $failures
}
