# inject-local (#871, prototype, catalog only): this agterm-win pushes its own window to an agterm-server on the same PC
# over a connection it opens (`agtermctl inject push`, the server's `agtermctl inject accept` as the transport). The
# server window opened in the same app then lists the pushed workspace among the server's, follows a session made on
# the PC, and keeps the workspace, marked offline, once the push ends.
$shellPreparations["inject-local"] = { param($state) Start-LocalServer $state }
$shellLaunches["inject-local"] = $localServerLaunch
$shellCaseLimits["inject-local"] = 420
$shellTeardowns["inject-local"] = {
    param($Shell)
    if ($script:injectPush -and -not $script:injectPush.HasExited) { Stop-Process -Id $script:injectPush.Id -Force -ErrorAction SilentlyContinue }
    Stop-LocalServer $Shell
}
$shellCases["inject-local"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $failures = @()

    Note "a local session to push"
    $localWindow = ((Invoke-Ctl $state @("window", "list")).result.windows | ? { -not $_.remote } | Select-Object -First 1).id
    $tree = Invoke-Ctl $state @("tree", "--window", $localWindow)
    $local = @($tree.result.tree.workspaces | % { $_.sessions } | ? { $_ }) | Select-Object -First 1
    if (-not $local) { return @("the local window has no session: $($tree | ConvertTo-Json -Compress -Depth 6)") }

    Note "agtermctl inject push, the server's agtermctl inject accept as the transport"
    $serverSocket = Join-Path $localServer.State "agterm.sock"
    $appSocket = Join-Path $state "agterm.sock"
    $pushLog = Join-Path $Shell.Dir "inject-push.txt"
    $pushArgs = @("inject", "push", "--socket", $appSocket, "--id", "laptop-871", "--host", "LAPTOP", "--interval", "1", "--",
        $localServer.Ctl, "inject", "accept", "--socket", $serverSocket)
    $script:injectPush = Start-Process -FilePath $ctl -ArgumentList ($pushArgs | % { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) `
        -RedirectStandardError $pushLog -RedirectStandardOutput (Join-Path $Shell.Dir "inject-push-out.txt") -PassThru -WindowStyle Hidden
    if (-not (Wait-Until { (Test-Path $pushLog) -and ((Get-Content $pushLog -Raw) -match "pushing to the server") } 30)) {
        return @("inject push did not start: $(if (Test-Path $pushLog) { Get-Content $pushLog -Raw })")
    }

    Note "the server window lists the pushed workspace"
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return $failures + $open.Failure }
    $window = $open.Window
    $remote = (Get-RemoteWindow $state $localServerName).id
    $injected = Wait-Until {
        (Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.workspaces | ? { $_.name -like "LAPTOP · *" } | Select-Object -First 1
    } 30
    if (-not $injected) {
        $names = ((Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.workspaces | % { $_.name }) -join ", "
        return $failures + "the server window lists no LAPTOP workspace, only: $names"
    }
    Note "injected workspace: $($injected.name), $(@($injected.sessions).Count) session(s)"
    $row = @($injected.sessions) | Select-Object -First 1
    if (-not $row) { return $failures + "the injected workspace lists no session" }

    $rows = @($injected.sessions | ? { $_ })
    $localCount = @($tree.result.tree.workspaces | % { $_.sessions } | ? { $_ }).Count
    if ($rows.Count -ne $localCount) { $failures += "the injected workspace lists $($rows.Count) session(s), the local window $localCount" }
    Note "injected rows: $(($rows | % { $_.name }) -join ', ')"
    Save-Snapshot $Shell "inject-local-listed" $window

    Note "a session made on the PC reaches the server's catalog"
    $made = Invoke-Ctl $state @("session", "new", "--window", $localWindow, "--name", "pushed-871")
    if (-not $made.ok) { $failures += "session new replied $($made | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { (Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.workspaces | ? { $_.name -like "LAPTOP · *" } |
            % { $_.sessions } | ? { $_.name -eq "pushed-871" } | Select-Object -First 1 } 30)) {
        $failures += "a session made on the PC never reached the server's catalog"
    }
    Save-Snapshot $Shell "inject-local-new-session" $window

    Note "the push ends: the workspace stays listed, offline"
    Stop-Process -Id $script:injectPush.Id -Force -ErrorAction SilentlyContinue
    $offline = Wait-Until {
        (Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.workspaces | ? { $_.name -like "LAPTOP · *(offline)" } | Select-Object -First 1
    } 30
    if (-not $offline) { $failures += "the injected workspace was not marked offline once the push ended" }
    Save-Snapshot $Shell "inject-local-offline" $window
    Get-Content $pushLog -ErrorAction SilentlyContinue | % { Note "push: $_" }
    $failures
}
