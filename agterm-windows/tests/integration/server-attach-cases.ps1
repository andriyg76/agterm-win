# attach-remote and server-sidebar-churn on two servers, one body each (#428), as server-twin-cases.ps1: the plain name
# runs against a local agterm-server-win in hosted CI, the docker- twin against the Linux agterm-server in the gate.
# Dot-sourced by shell-cases.ps1 after server-twin-cases.ps1.

# attach-remote (#380): `zmx attach --companions` attaches a remotes.conf remote's session and its companion as local
# rows whose panes run zmx attach on the server; closing a row leaves the session running there. File > Attach Remote...
# shows the remote's sessions in the picker, File > Attach Remote Attention... only those reporting a status (#404);
# a companion created after the attach follows in, a page companion as a page, a rename reaches the origin and comes back
# from it (#623), and a closed row reopens from Recent Closed (#492)
function Invoke-ServerAttach($Shell, $Backend) {
    $state = $Shell.State
    $attachRemoteCommand = 89; $attachAttentionCommand = 90  # NativeMenu.Command
    $local = [AgtermWin32]::Owned($Shell.Process.Id, "agterm-shell", $false) | Select-Object -First 1
    if (-not $local) { return @("no local window") }
    $failures = @()
    $idOf = { param($reply) try { ($reply.Out | ConvertFrom-Json).result.id } catch { $null } }

    Note "a session and its companion on the server"
    $made = & $Backend.Ctl @("session", "new", "--workspace-name", "attach-380", "--create-workspace", "--name", "agent", "--json")
    $parent = & $idOf $made
    if (-not $parent) { return @("session new on the server replied: $($made.Out)") }
    $companion = & $Backend.Ctl @("session", "new", "--parent", $parent, "--name", "tests", "--json")
    $child = & $idOf $companion
    if (-not $child) { return @("session new --parent on the server replied: $($companion.Out)") }
    if (-not (Wait-Until { $t = Get-BackendZmxTree $Backend; @($t.sessions | ? { $_.id -eq $parent -or $_.id -eq $child }).Count -eq 2 } 30)) {
        return @("the server's zmx tree does not list both sessions: $((Get-BackendZmxTree $Backend) | ConvertTo-Json -Compress -Depth 5)")
    }

    $tree = Invoke-Ctl $state @("zmx", "tree", $Backend.Name)
    if (-not $tree.ok -or -not @($tree.result.remote.sessions | ? { $_.id -eq $parent })) { $failures += "zmx tree $($Backend.Name) replied $($tree | ConvertTo-Json -Compress -Depth 5)" }

    Note "zmx attach --companions"
    $attached = Invoke-Ctl $state @("zmx", "attach", $Backend.Name, $parent, "--companions")
    if (-not $attached.ok) { return $failures + @("zmx attach --companions replied $($attached | ConvertTo-Json -Compress -Depth 5)") }
    $row = $attached.result.id
    $node = Wait-Until { Get-Node $state $row } 30
    if (-not $node) { return $failures + @("the attached row $row never showed in the tree") }
    if ($node.remoteHost -ne $Backend.Name) { $failures += "the attached row reads remoteHost '$($node.remoteHost)'" }
    # umputun/agterm#1243 (#694): the row starts in the origin's folder, not this PC's home
    $originCwd = "$((@($tree.result.remote.sessions | ? { $_.id -eq $parent }) | Select-Object -First 1).cwd)"
    if ($originCwd -and "$($node.cwd)" -ne $originCwd) { $failures += "the attached row's cwd is '$($node.cwd)', not the origin's '$originCwd'" }
    $kid = Wait-Until { Get-Node $state $attached.result.remoteGroup.companions[0].id } 10
    if (-not $kid -or $kid.parent -ne $row) { $failures += "the companion did not attach under the row: $($attached.result.remoteGroup | ConvertTo-Json -Compress -Depth 4)" }

    # #492: a companion the server creates after the attach follows in under the row
    Note "a companion created on the server follows in"
    $late = & $idOf (& $Backend.Ctl @("session", "new", "--parent", $parent, "--name", "late", "--json"))
    $follower = if ($late) { Wait-Until { Get-SessionNodes $state | ? { $_.parent -eq $row -and $_.name -eq "late" } | Select-Object -First 1 } 30 }
    if (-not $late) { $failures += "session new --parent for the late companion failed on the server" }
    elseif (-not $follower) {
        $failures += "the late companion did not follow in under the row: followsCompanions $((Get-Node $state $row).followsCompanions)"
    } else {
        Save-Snapshot $Shell "attached-follower" $local
        if ($follower.remoteHost -ne $Backend.Name) { $failures += "the followed companion reads remoteHost '$($follower.remoteHost)'" }
    }

    # upstream #1196 (#623): renaming the attached row renames the session on its origin, and the origin's rename comes back
    Note "renaming an attached session renames it on its origin"
    if (-not (Wait-Until { (Get-Node $state $row).presentation.state -eq "connected" } 30)) {
        $failures += "the attached row's presentation never connected: $((Get-Node $state $row).presentation | ConvertTo-Json -Compress)"
    } else {
        $renamed = Invoke-Ctl $state @("session", "rename", "--target", $row, "renamed-623")
        $onOrigin = { "$((@((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $parent }) | Select-Object -First 1).name)" }
        if (-not $renamed.ok) { $failures += "session rename on the attached row replied $($renamed | ConvertTo-Json -Compress)" }
        elseif (-not (Wait-Until { (& $onOrigin) -eq "renamed-623" } 15)) { $failures += "the origin names the session '$(& $onOrigin)', not renamed-623" }
        elseif ((Get-Node $state $row).name -ne "renamed-623") { $failures += "the attached row reads '$((Get-Node $state $row).name)' after its rename" }
        & $Backend.Ctl @("session", "rename", "--target", $parent, "origin-623") | Out-Null
        if (-not (Wait-Until { (Get-Node $state $row).name -eq "origin-623" } 15)) {
            $failures += "the origin's rename did not reach the attached row: '$((Get-Node $state $row).name)'"
        }
        # the pickers below look for the session by its first name
        & $Backend.Ctl @("session", "rename", "--target", $parent, "agent") | Out-Null
        if (-not (Wait-Until { (Get-Node $state $row).name -eq "agent" } 15)) {
            $failures += "the origin's rename back to agent did not reach the attached row: '$((Get-Node $state $row).name)'"
        }
    }

    Note "a page companion created on the server follows in as a page"
    $html = & $Backend.Write "companion.html" ([Text.Encoding]::UTF8.GetBytes('<!doctype html><title>companion</title><h1>page companion</h1>'))
    $opened = & $Backend.Ctl @("session", "overlay", "open", "--html", $html, "--companion", "--target", $parent, "--json")
    if ($opened.Code -ne 0) { $failures += "the server did not open the page companion: $($opened.Out)" }
    else {
        $pageRow = Wait-Until {
            Get-SessionNodes $state | ? { $_.parent -eq $row -and $_.content -eq "page" -and $_.htmlOverlays -and $_.htmlOverlays[0].state -eq "loaded" } |
                Select-Object -First 1
        } 30
        if (-not $pageRow) {
            $failures += "the page companion did not show under the row: $(@(Get-SessionNodes $state | ? { $_.parent -eq $row }) | ConvertTo-Json -Compress -Depth 4)"
        } else {
            if ($pageRow.name -ne "companion.html") { $failures += "the page companion is named '$($pageRow.name)', not after its page" }
            Invoke-Ctl $state @("session", "select", "--target", $pageRow.id) | Out-Null
            Start-Sleep 2
            Save-Snapshot $Shell "attached-page-companion" $local
        }
    }

    $probe = & $Backend.Probe ([guid]::NewGuid().ToString("N").Substring(0, 8))
    if (-not (Wait-SessionText $state $row $Backend.Prompt)) { $failures += "no shell prompt in the attached row: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)" }
    else {
        Invoke-Ctl $state @("session", "type", "--target", $row, "$($probe.Line)`r") | Out-Null
        if (-not (Wait-SessionText $state $row ([regex]::Escape($probe.Expect)))) {
            $failures += "the attached row did not run on the server: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)"
        } else { Note "typed and read back in the attached row" }
    }
    Save-Snapshot $Shell "attached-row" $local

    Note "the server session's status, HUD and notifications reach the attached rows"
    $linked = Wait-Until { $n = Get-Node $state $row; if ($n.presentation.state -eq "connected") { $n } } 30
    if (-not $linked) { $failures += "the attached row's presentation reads $((Get-Node $state $row).presentation | ConvertTo-Json -Compress)" }
    else {
        & $Backend.Ctl @("session", "status", "blocked", "--target", $parent) | Out-Null
        if (-not (Wait-Until { (Get-Node $state $row).status -eq "blocked" } 15)) {
            $failures += "the server's blocked status reads '$((Get-Node $state $row).status)' on the attached row"
        }
        $hud = & $Backend.Ctl @("session", "hud", "--markdown", "**attached:** 380", "--position", "top-right", "--target", $parent)
        if ($hud.Code -ne 0) { $failures += "the server refused the HUD: $($hud.Out)" }
        elseif (-not (Wait-Until { (Get-Node $state $row).hud -and (Get-HudPanel $local) } 15)) {
            $failures += "the server's HUD did not show on the attached row: hud $((Get-Node $state $row).hud | ConvertTo-Json -Compress)"
        }
        else { Save-Snapshot $Shell "attached-presentation" $local }
        & $Backend.Ctl @("notify", "--target", $child, "built-attach") | Out-Null
        if (-not (Wait-Until { (Get-Node $state $kid.id).unseen -eq 1 } 15)) {
            $failures += "the server's notify left the companion's unseen at '$((Get-Node $state $kid.id).unseen)'"
        }
        & $Backend.Ctl @("session", "hud", "close", "--target", $parent) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $row).hud -and -not (Get-HudPanel $local) } 15)) { $failures += "the server's hud close left the HUD on the attached row" }
        & $Backend.Ctl @("session", "status", "idle", "--target", $parent) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $row).status } 15)) { $failures += "the server's idle status left '$((Get-Node $state $row).status)'" }
    }

    Note "a split and a terminate on the attached rows run on the server"
    $split = Invoke-Ctl $state @("session", "split", "on", "--target", $row)
    if (-not $split.ok) { $failures += "session split on the attached row replied $($split | ConvertTo-Json -Compress -Depth 4)" }
    elseif (-not (Wait-Until { @((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $parent })[0].panes.Count -eq 2 } 20)) {
        $failures += "the server session has no split after session split: $((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $parent } | ConvertTo-Json -Compress -Depth 4)"
    }
    elseif (-not (Wait-Until { $n = Get-Node $state $row; $n.split -and $n.hasSplit } 30)) { $failures += "the server's split never showed on the attached row" }
    elseif (-not (Wait-Until { "$((Invoke-Ctl $state @("session", "text", "--target", $row, "--pane", "right")).result.text)" -match $Backend.Prompt } 30)) { $failures += "no shell prompt in the attached row's new split" }
    else {
        Note "the attached row's split runs on the server and shows here"
        Save-Snapshot $Shell "attached-split" $local
    }
    Note "a restart of the attached row's split runs on the server, keeps the split and leads the new shell (#606, #594)"
    # the split sits at its shell prompt, which upstream refuses to replay, so the restart names a line
    $restart = Invoke-Ctl $state @("session", "restart", "--pane", "right", "--command", "echo restarted-split", "--target", $row)
    if ($restart.error -match "too old to restart") { Note "the server predates restart.respawn: $($restart.error)" }
    elseif (-not $restart.ok) { $failures += "session restart on the attached row replied $($restart | ConvertTo-Json -Compress -Depth 4)" }
    else {
        $rightLead = { ((Get-Node $state $row).surfaces | ? { $_.kind -eq "right" }).lead }
        if (-not (Wait-Until { (Get-Node $state $row).hasSplit -and (& $rightLead) -eq "leader" } 30)) {
            $failures += "after the restart the attached split reads hasSplit $((Get-Node $state $row).hasSplit), lead '$(& $rightLead)'"
        }
        elseif (-not (Wait-Until { "$((Invoke-Ctl $state @("session", "text", "--target", $row, "--pane", "right")).result.text)" -match $Backend.Prompt } 30)) {
            $failures += "no shell prompt in the restarted split"
        }
        else {
            Invoke-Ctl $state @("session", "type", "--target", $row, "--pane", "right", "echo restarted-split-ok`r") | Out-Null
            if (-not (Wait-Until { "$((Invoke-Ctl $state @("session", "text", "--target", $row, "--pane", "right")).result.text)" -match "restarted-split-ok" } 15)) {
                $failures += "the restarted split did not run what was typed into it"
            } else { Save-Snapshot $Shell "attached-restart" $local }
        }
    }
    # a session of its own, so the picker step below still lists the agent and its companion
    $doomedMade = & $Backend.Ctl @("session", "new", "--workspace-name", "attach-380", "--name", "doomed", "--json")
    $doomed = & $idOf $doomedMade
    $doomedRow = if ($doomed -and (Wait-Until { @((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $doomed }).Count -eq 1 } 30)) {
        (Invoke-Ctl $state @("zmx", "attach", $Backend.Name, $doomed)).result.id
    }
    if (-not $doomedRow) { $failures += "could not attach a session to terminate: $($doomedMade.Out)" }
    else {
        $ended = Invoke-Ctl $state @("session", "close", "--terminate", "--target", $doomedRow)
        if (-not $ended.ok) { $failures += "session close --terminate on the attached row replied $($ended | ConvertTo-Json -Compress -Depth 4)" }
        else {
            if (-not (Wait-Until { -not @((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $doomed }) } 20)) { $failures += "the server's session survived session close --terminate" }
            if (-not (Wait-Until { -not (Get-Node $state $doomedRow) } 15)) { $failures += "the terminated row stayed here" }
        }
    }

    Note "closing the rows leaves the server's sessions running"
    Invoke-Ctl $state @("session", "close", "--target", $row) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $row) } 15)) { $failures += "the attached row did not close" }
    Start-Sleep 2
    if (@((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $parent }).Count -ne 1) { $failures += "closing the attached row ended the server's session" }

    # #492: the closed row is a Remote Sessions entry in Open Recent, and recent.open attaches the session again
    Note "recent.open attaches the closed row again"
    $entry = Wait-Until { @((Invoke-Ctl $state @("recent", "list")).result.recent | ? { $_.host -eq $Backend.Name -and $_.sessionIDs -contains $parent })[0] } 10
    if (-not $entry) { $failures += "recent list has no entry for the closed attached row: $((Invoke-Ctl $state @("recent", "list")).result.recent | ConvertTo-Json -Compress -Depth 4)" }
    else {
        $reopened = Invoke-Ctl $state @("recent", "open", $entry.id)
        $again = if ($reopened.ok) { Wait-Until { Get-Node $state $reopened.result.id } 30 }
        if (-not $again) { $failures += "recent open of the attached row replied $($reopened | ConvertTo-Json -Compress -Depth 5)" }
        elseif ($again.remoteHost -ne $Backend.Name -or -not (Wait-SessionText $state $again.id $Backend.Prompt)) {
            $failures += "the reopened row is not attached to the server: remoteHost '$($again.remoteHost)'"
        } else {
            Save-Snapshot $Shell "attached-reopened" $local
            if (@((Invoke-Ctl $state @("recent", "list")).result.recent | ? { $_.id -eq $entry.id })) { $failures += "the reopened entry stayed in recent list" }
        }
        if ($again) {
            Invoke-Ctl $state @("session", "close", "--target", $again.id) | Out-Null
            Wait-Until { -not (Get-Node $state $again.id) } 15 | Out-Null
        }
    }

    Note "File > Attach Remote... lists the remote's sessions"
    Bring-Front $local | Out-Null
    [AgtermSettings]::PostMessageW($local, $commandMessage, [IntPtr]$attachRemoteCommand, [IntPtr]::Zero) | Out-Null
    $pending = Wait-Until { $p = (Invoke-Ctl $state @("tree")).result.tree.pickPending; if ($p) { $p } } 30
    if (-not $pending) { $failures += "Attach Remote... showed no picker" }
    else {
        $palette = Wait-Until { $p = Get-Palette $local; if ($p -and @(Get-Rows $p).Count -ge 2) { $p } } 10
        if (-not $palette) { $failures += "pickPending is set but the palette is not shown with the remote's sessions" }
        elseif (@(Get-Rows $palette | ? { $_ -like "agent*" }).Count -eq 0) { $failures += "the picker lists '$((Get-Rows $palette) -join "|")', not agent" }
        Save-ScreenSnapshot $Shell "attach-remote-picker"
        Invoke-Ctl $state @("pick", "cancel", $pending) | Out-Null
    }

    # upstream #1143 (#404): only the sessions reporting a status, a companion still named under its idle parent
    Note "File > Attach Remote Attention... lists only the blocked companion"
    & $Backend.Ctl @("session", "status", "blocked", "--target", $child) | Out-Null
    if (-not (Wait-Until { $t = Invoke-Ctl $state @("zmx", "tree", $Backend.Name); @($t.result.remote.sessions | ? { $_.id -eq $child -and $_.status -eq "blocked" }).Count -eq 1 } 30)) {
        $failures += "the server's tree never reported the companion blocked"
    }
    Wait-Until { -not (Invoke-Ctl $state @("tree")).result.tree.pickPending } 10 | Out-Null
    Bring-Front $local | Out-Null
    [AgtermSettings]::PostMessageW($local, $commandMessage, [IntPtr]$attachAttentionCommand, [IntPtr]::Zero) | Out-Null
    $pending = Wait-Until { $p = (Invoke-Ctl $state @("tree")).result.tree.pickPending; if ($p) { $p } } 30
    if (-not $pending) { $failures += "Attach Remote Attention... showed no picker" }
    else {
        $palette = Wait-Until { $p = Get-Palette $local; if ($p -and @(Get-Rows $p).Count -ge 1) { $p } } 10
        # wrapped whole: an if-expression unrolls a one-row array into its string, and [0] would read its first letter
        $rows = @(if ($palette) { Get-Rows $palette })
        if ($rows.Count -ne 1 -or $rows[0] -notlike "agent * tests*") { $failures += "the attention picker lists '$($rows -join "|")', not agent > tests alone" }
        Save-ScreenSnapshot $Shell "attach-remote-attention-picker"
        Invoke-Ctl $state @("pick", "cancel", $pending) | Out-Null
    }
    $failures
}

# server-sidebar-churn (#341): the server's own agtermctl creating and deleting workspaces and sessions in quick succession
# leaves the server window's sidebar drawn as a full repaint draws it, as sidebar-churn checks a local window. `$Churn`
# runs one round on the server and prints "churned".
function Invoke-ServerSidebarChurn($Shell, $Backend, [scriptblock]$Churn) {
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $tree = Get-Sidebar $window
    if (-not $tree) { return @("no sidebar tree in the server window") }
    $serverWindow = (Get-RemoteWindow $state $Backend.Name).id
    $failures = @()
    Start-Sleep -Milliseconds 600
    Save-Snapshot $Shell "server-window-sidebar" $window
    # the title names the server, so its tree is the window's top level: one row per session and named workspace (#561)
    $rows = { [int][AgtermWin32]::SendMessageW($tree, 0x1105, [IntPtr]::Zero, [IntPtr]::Zero) }   # TVM_GETCOUNT
    $expected = {
        $workspaces = @((Invoke-Ctl $state @("tree", "--window", $serverWindow)).result.tree.workspaces)
        @($workspaces | % { $_.sessions } | ? { $_ }).Count + @($workspaces | ? { -not $_.root }).Count
    }
    if (-not (Wait-Until { (& $rows) -eq (& $expected) } 10)) {
        $failures += "the server window's sidebar has $(& $rows) rows for $(& $expected) sessions and workspaces (server-window-sidebar.png)"
    }
    for ($round = 0; $round -lt 3; $round++) {
        $churned = & $Churn $round
        if ($churned -notmatch "churned") { return $failures + @("round $($round): the server's churn did not finish: $churned") }
        if (-not (Wait-Until { -not ((Invoke-Ctl $state @("tree", "--window", $serverWindow)).result.tree | ConvertTo-Json -Depth 12 -Compress | Select-String "churn $round-") } 20)) {
            $failures += "round $($round): the churned workspaces stayed in the tree"
        }
        Start-Sleep -Milliseconds 600
        $before = Get-SidebarPixels $window $tree (Join-Path $Shell.Dir "server-churn-$round-before.png")
        # RDW_INVALIDATE | RDW_ERASE | RDW_UPDATENOW
        [AgtermRepaint]::RedrawWindow($tree, [IntPtr]::Zero, [IntPtr]::Zero, 0x0001 -bor 0x0004 -bor 0x0100) | Out-Null
        Start-Sleep -Milliseconds 300
        $after = Get-SidebarPixels $window $tree (Join-Path $Shell.Dir "server-churn-$round-after.png")
        if ($before -ne $after) { $failures += "round $($round): the server sidebar changed on a full repaint (server-churn-$round-before.png vs -after.png)" }
    }
    $failures
}

# the Linux churn runs as one sh script in the container, so its calls follow each other as fast as the server answers
$dockerChurn = {
    param([int]$Round)
    $script = @'
c=$HOME/.local/bin/agtermctl
id() { grep -o '"id":"[^"]*"' | head -n 1 | cut -d '"' -f 4; }
made=
for i in 0 1 2 3 4 5 6 7 8 9; do
  w=$($c workspace new "churn ROUND-$i" --json | id)
  s=$($c session new --workspace "$w" --json | id)
  [ $((i % 2)) -eq 0 ] && $c session info "line $i" --target "$s" >/dev/null
  [ $((i % 3)) -eq 0 ] && $c session status completed --target "$s" >/dev/null
  made="$made $w"
done
for w in $made; do $c workspace delete --target "$w" >/dev/null; done
echo churned
'@
    # through base64, so no quote of the script meets Windows argument quoting on its way to the container's sh
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script.Replace("ROUND", "$Round").Replace("`r", "")))
    (Invoke-InContainer "echo $encoded | base64 -d | sh").Out
}

# the local server's agtermctl is a local exe, so a PowerShell loop calls it as quickly
$localChurn = {
    param([int]$Round)
    $idOf = { param($reply) try { ($reply.Out | ConvertFrom-Json).result.id } catch { $null } }
    $made = @()
    for ($i = 0; $i -lt 10; $i++) {
        $w = & $idOf (Invoke-LocalServerCtl @("workspace", "new", "churn $Round-$i", "--json"))
        $s = & $idOf (Invoke-LocalServerCtl @("session", "new", "--workspace", $w, "--json"))
        if ($i % 2 -eq 0) { Invoke-LocalServerCtl @("session", "info", "line $i", "--target", $s) | Out-Null }
        if ($i % 3 -eq 0) { Invoke-LocalServerCtl @("session", "status", "completed", "--target", $s) | Out-Null }
        $made += $w
    }
    foreach ($w in $made) { Invoke-LocalServerCtl @("workspace", "delete", "--target", $w) | Out-Null }
    if (@($made | ? { $_ }).Count -eq 10) { "churned" } else { "only $(@($made | ? { $_ }).Count) of 10 workspaces were made" }
}

foreach ($name in @("attach-remote", "server-sidebar-churn")) {
    $shellPreparations[$name] = { param($state) Start-LocalServer $state }
    $shellLaunches[$name] = $localServerLaunch
    $shellCaseLimits[$name] = 420
    $shellTeardowns[$name] = { param($Shell) Stop-LocalServer $Shell }
}
foreach ($name in @("docker-attach-remote", "docker-server-sidebar-churn")) {
    $shellPreparations[$name] = { param($state) Start-DockerRemote $state }
    $shellCaseLimits[$name] = 420
    $shellTeardowns[$name] = { param($Shell) Stop-DockerRemote $Shell }
}
$shellCases["attach-remote"] = { param($Shell) if ($localServer.Failure) { return @($localServer.Failure) }; Invoke-ServerAttach $Shell $localServerBackend }
$shellCases["docker-attach-remote"] = { param($Shell) if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }; Invoke-ServerAttach $Shell $dockerServerBackend }
$shellCases["server-sidebar-churn"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    Invoke-ServerSidebarChurn $Shell $localServerBackend $localChurn
}
$shellCases["docker-server-sidebar-churn"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    Invoke-ServerSidebarChurn $Shell $dockerServerBackend $dockerChurn
}
