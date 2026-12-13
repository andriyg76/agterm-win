# The sidebar's row icons, as a Mac's: a terminal, a split on its axis, a page, a workspace's grid; a flagged session and a
# focused workspace filled; an icon tint on the icon. Snapshots under a dark and a light theme. Dot-sourced by shell-cases.ps1.

$shellCases["sidebar-icons"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $page = Join-Path $PSScriptRoot "fixtures\overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $ids = @{}
    $dev = $null
    # a new workspace takes the selection, so the top-level sessions come first
    foreach ($spec in @(@("shell"), @("flagged"), @("columns"), @("rows"), @("tinted"), @("api", "--workspace"), @("web", "--workspace"))) {
        if ($spec.Count -gt 1) {
            if (-not $dev) { $dev = (Invoke-Ctl $state @("workspace", "new", "dev")).result.id }
            $spec += $dev
        }
        $reply = Invoke-Ctl $state (@("session", "new", "--name", $spec[0], "--command", "cmd.exe /d /k") + @($spec | Select-Object -Skip 1))
        if (-not $reply.ok) { return @("session new $($spec[0]) failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$spec[0]] = $reply.result.id
    }
    $ops = (Invoke-Ctl $state @("workspace", "new", "ops")).result.id
    Get-SessionNodes $state | ? { $ids.Values -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    $failures = @()
    foreach ($step in @(
            @("session", "flag", "on", "--target", $ids["flagged"]),
            @("session", "split", "on", "--target", $ids["columns"]),
            @("session", "split", "on", "--axis", "horizontal", "--target", $ids["rows"]),
            @("session", "tint", "orange", "--on", "icon", "--target", $ids["tinted"]),
            @("workspace", "focus", "add", "--target", $dev),
            @("workspace", "tint", "teal", "--on", "icon,name", "--target", $ops),
            @("session", "flag", "on", "--target", $ids["web"]))) {
        $reply = Invoke-Ctl $state $step
        if (-not $reply.ok) { $failures += "$($step -join ' ') replied $($reply | ConvertTo-Json -Compress)" }
    }
    $row = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--page", "--target", $ids["shell"])
    if (-not $row.ok) { $failures += "session page replied $($row | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 8 } 15)) {
        $failures += "the window holds $(@(Get-SessionNodes $state).Count) sessions, not the 8 the case made"
    }
    # a flagged session selected, so a snapshot shows the filled backing on the highlight too
    Invoke-Ctl $state @("session", "select", "--target", $ids["web"]) | Out-Null
    $tree = [AgtermWin32]::VisibleChildren($window, "SysTreeView32") | Select-Object -First 1
    if (-not $tree) { return $failures + "no visible sidebar tree" }
    if ([AgtermWin32]::SendMessageW($tree, 0x1108, [IntPtr]::Zero, [IntPtr]::Zero) -eq [IntPtr]::Zero) {   # TVM_GETIMAGELIST, TVSIL_NORMAL
        $failures += "the sidebar has no icon column"
    }
    foreach ($theme in @(@{ Name = "Dracula"; Label = "dark" }, @{ Name = "Atom One Light"; Label = "light" })) {
        $set = Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off")
        if (-not $set.ok) { $failures += "theme set $($theme.Name) replied $($set | ConvertTo-Json -Compress)"; continue }
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "sidebar-icons-$($theme.Label)"
    }
    $failures
}
