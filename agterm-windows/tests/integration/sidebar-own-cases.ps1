# The sidebar drawn from SidebarLayout (#720), shown with AGTERM_SIDEBAR=own, against the TreeView on the same scene:
# top-level sessions and a companion, a workspace, info lines, statuses, a progress bar and a name too long to fit.
# Dot-sourced by shell-cases.ps1.

function New-SidebarScene([string]$State) {
    $ids = @{}
    foreach ($name in @("scratch notes", "control api")) {
        $ids[$name] = (Invoke-Ctl $State @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")).result.id
    }
    $ids["core tests"] = (Invoke-Ctl $State @("session", "duplicate", "--companion", "--target", $ids["control api"])).result.id
    Invoke-Ctl $State @("session", "rename", "core tests", "--target", $ids["core tests"]) | Out-Null
    $site = (Invoke-Ctl $State @("workspace", "new", "site")).result.id
    foreach ($name in @("docs preview", "landing copy", "a session with a rather long name that does not fit")) {
        $ids[$name] = (Invoke-Ctl $State @("session", "new", "--name", $name, "--workspace", $site, "--command", "cmd.exe /d /k")).result.id
    }
    Invoke-Ctl $State @("workspace", "new", "ops") | Out-Null
    Get-SessionNodes $State | ? { $ids.Values -notcontains $_.id } | % { Invoke-Ctl $State @("session", "close", "--target", $_.id) | Out-Null }
    Invoke-Ctl $State @("session", "info", "ideas for 0.46", "--target", $ids["scratch notes"]) | Out-Null
    Invoke-Ctl $State @("session", "info", '✅ ^[7,376 tests passed](color: "green")', "--markdown", "--target", $ids["core tests"]) | Out-Null
    Invoke-Ctl $State @("session", "info", "serving on **:4000**", "--markdown", "--target", $ids["docs preview"]) | Out-Null
    Invoke-Ctl $State @("session", "info", "an info line long enough to be cut short at this sidebar width",
        "--target", $ids["a session with a rather long name that does not fit"]) | Out-Null
    Invoke-Ctl $State @("session", "status", "active", "--target", $ids["control api"]) | Out-Null
    Invoke-Ctl $State @("session", "status", "blocked", "--target", $ids["core tests"]) | Out-Null
    Invoke-Ctl $State @("session", "status", "completed", "--target", $ids["landing copy"]) | Out-Null
    Invoke-Ctl $State @("session", "progress", "set", "60", "--target", $ids["docs preview"]) | Out-Null
    Invoke-Ctl $State @("session", "select", "--target", $ids["control api"]) | Out-Null
    $ids
}

foreach ($variant in @("own", "tree")) {
    $name = "sidebar-$variant-scene"
    if ($variant -eq "own") { $shellLaunches[$name] = @{ Environment = { param($State) @{ AGTERM_SIDEBAR = "own" } } } }
    $shellCases[$name] = {
        param($Shell)
        $window = Get-ShellWindow $Shell
        if (-not $window) { return @("no visible agterm-shell window") }
        $ids = New-SidebarScene $Shell.State
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "scene"
        # a later info line must grow its entry and push the next one down at once (#717)
        Invoke-Ctl $Shell.State @("session", "info", "set later", "--target", $ids["landing copy"]) | Out-Null
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "info-later"
        @()
    }.GetNewClosure()
}
