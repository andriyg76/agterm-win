# Previous / Next Visible Session (upstream #1389): the Navigate menu offers both, and a step skips the sessions of a
# folded workspace. Also what upstream v0.49.0 changed in the sidebar that Windows already draws or now draws: an
# empty workspace has no fold triangle, and pink stays apart from red. Dot-sourced by shell-cases.ps1.

$shellCases["visible-steps"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $top = (Invoke-Ctl $state @("session", "new", "--name", "top", "--command", "cmd.exe /d /k")).result.id
    $dev = (Invoke-Ctl $state @("workspace", "new", "dev")).result.id
    $pink = (Invoke-Ctl $state @("session", "new", "--name", "pink", "--command", "cmd.exe /d /k", "--workspace", $dev)).result.id
    $red = (Invoke-Ctl $state @("session", "new", "--name", "red", "--command", "cmd.exe /d /k", "--workspace", $dev)).result.id
    $folded = (Invoke-Ctl $state @("workspace", "new", "folded")).result.id
    $hidden = (Invoke-Ctl $state @("session", "new", "--name", "hidden", "--command", "cmd.exe /d /k", "--workspace", $folded)).result.id
    $empty = (Invoke-Ctl $state @("workspace", "new", "empty")).result.id
    if (-not ($top -and $dev -and $pink -and $red -and $folded -and $hidden -and $empty)) { return @("the case's sessions were not made") }
    $kept = @($top, $pink, $red, $hidden)
    Get-SessionNodes $state | ? { $kept -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    $failures = @()
    if (-not (Invoke-Ctl $state @("workspace", "collapse", "--target", $folded)).ok) { return @("workspace collapse failed") }
    Invoke-Ctl $state @("session", "tint", "pink", "--on", "icon,name", "--target", $pink) | Out-Null
    Invoke-Ctl $state @("session", "tint", "red", "--on", "icon,name", "--target", $red) | Out-Null
    Invoke-Ctl $state @("session", "select", "--target", $red) | Out-Null
    Start-Sleep -Milliseconds 800
    if (-not (Get-SidebarView $window)) { return $failures + "no visible sidebar" }
    # rows: top, dev, pink, red, folded, empty
    Save-Snapshot $Shell "visible-steps-sidebar"

    Note "next-visible skips the folded workspace"
    $step = Invoke-Ctl $state @("session", "go", "--to", "next-visible")
    if ($step.result.id -ne $top) { $failures += "next-visible from red went to $($step.result.id), not top past the folded workspace" }
    $step = Invoke-Ctl $state @("session", "go", "--to", "prev-visible")
    if ($step.result.id -ne $red) { $failures += "prev-visible from top went to $($step.result.id), not red" }
    $step = Invoke-Ctl $state @("session", "go", "--to", "next")
    if ($step.result.id -ne $hidden) { $failures += "plain next from red went to $($step.result.id), not the folded workspace's session" }
    Invoke-Ctl $state @("session", "select", "--target", $red) | Out-Null

    Note "the empty workspace draws no fold triangle"
    $emptyInk = Get-ButtonInk $Shell $window 5
    $devInk = Get-ButtonInk $Shell $window 1
    if ($devInk -lt 4) { $failures += "the dev workspace lost its fold triangle ($devInk pixels)" }
    if ($emptyInk -ne 0) { $failures += "the empty workspace draws a fold triangle ($emptyInk pixels)" }

    Note "Navigate menu"
    $sidebarPts = (Invoke-Ctl $state @("tree")).result.tree.sidebarWidth
    $bar = Get-Bar $window $(if ($sidebarPts) { $sidebarPts } else { 220 })
    # a narrow window, such as CI's 1024x768 desktop, keeps Navigate under "…", as title-bar-cases does for Help
    if (-not $bar.Spans.Contains("navigate") -and -not $bar.Spans.Contains("more")) {
        return $failures + "the title bar has no room for a menu at $($bar.Width) px (the sidebar is $sidebarPts pt)"
    }
    $overflow = $bar.Hidden -contains "navigate"
    Send-Click $window (Get-Centre $bar $(if ($overflow) { "more" } else { "navigate" })) $bar.MenuMiddle
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    $more = $null
    if ($menu -and $overflow) { $more = $menu; $menu = Open-Submenu $Shell $more "Navigate" }
    if (-not $menu) { if ($more) { Send-Escape $more }; return $failures + "Navigate opened no menu (under …: $overflow)" }
    $titles = [AgtermWin32]::MenuTitles($menu)
    foreach ($title in "Previous Visible Session", "Next Visible Session") {
        if ($titles -notcontains $title) { $failures += "Navigate has no $title" }
    }
    Start-Sleep -Milliseconds 400
    Save-ScreenSnapshot $Shell "visible-steps-navigate"
    if ($titles -contains "Next Visible Session") {
        if (-not (Choose-MenuItem $Shell $menu "Next Visible Session")) { $failures += "Next Visible Session could not be chosen" }
        elseif (-not (Wait-Until { @(Get-SessionNodes $state | ? { $_.active }).id -eq $top } 5)) {
            $failures += "Next Visible Session from the menu did not select top"
        }
    } else { Send-Escape $menu; if ($more) { Send-Escape $more } }
    $failures
}
