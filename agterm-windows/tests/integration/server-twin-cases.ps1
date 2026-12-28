# Server cases on two servers, one body each (#428), as server-panes-cases.ps1: the plain name runs against a local
# agterm-server in hosted CI, the docker- twin against the Linux agterm-server in the gate. The overlay and status
# cases' WSL versions stay in the gate (overlay-cases.ps1); their local-server- versions share the same bodies.
# Dot-sourced by shell-cases.ps1 after local-server-cases.ps1 and server-panes-cases.ps1.

# Get-BackendZmxTree is the server's own `zmx tree`, read through its agtermctl.
function Get-BackendZmxTree($Backend) {
    $tree = & $Backend.Ctl @("zmx", "tree", "--json")
    if ($tree.Code -eq 0) { try { ($tree.Out | ConvertFrom-Json).result.remote } catch { $null } }
}

# server-detach (#73): a server session detaches from the window and keeps running on the server, the window keeps the
# detach in its saved view state, and reattach brings the same session back
function Invoke-ServerDetach($Shell, $Backend) {
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $kept = New-ServerSession $state $Backend
    if ($kept.Failure) { return @($kept.Failure) }
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    $failures = @()
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo detach-73-marker`r") | Out-Null
    if (-not (Wait-SessionText $state $id "detach-73-marker" 15)) { $failures += "the session did not run what was typed into it" }

    Note "detach"
    $detached = Invoke-Ctl $state @("session", "detach", "--target", $id)
    if (-not $detached.ok -or $detached.result.affected -ne 1) { return $failures + "session detach replied $($detached | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $id) } 15)) { $failures += "the detached session is still in the window's tree" }
    if (-not (Get-Node $state $kept.Id)) { $failures += "detaching one session took the other with it" }
    $listed = Wait-Until { @((Get-BackendZmxTree $Backend).sessions | ? { $_.id -eq $id }).Count -eq 1 } 15
    if (-not $listed) { $failures += "the server no longer lists the detached session" }
    $remote = Get-RemoteWindow $state $Backend.Name
    if (@($remote.remote.detachedSessions) -notcontains $id) { $failures += "window list reads detachedSessions $($remote.remote.detachedSessions | ConvertTo-Json -Compress)" }
    $saved = Join-Path $state "windows\remote-$($remote.id)-view.json"
    # only the detached list: the file also names a listed session, by the leads its panes had (#851)
    $savedDetached = { if (Test-Path $saved) { @((Get-Content $saved -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json).detachedSessions) } }
    if (-not (Wait-Until { @(& $savedDetached) -contains $id } 10)) {
        $failures += "the window did not save the detach to $saved"
    }
    Save-Snapshot $Shell "server-detached" $window
    $again = Invoke-Ctl $state @("session", "detach", "--target", $id)
    if ($again.ok) { $failures += "detaching a detached session replied ok" }

    Note "reattach"
    $reattached = Invoke-Ctl $state @("session", "reattach", "--target", $id.Substring(0, 8))
    if (-not $reattached.ok -or $reattached.result.id -ne $id) { return $failures + "session reattach replied $($reattached | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { Get-Node $state $id } 15)) { $failures += "the reattached session never came back to the tree" }
    elseif (-not (Wait-SessionText $state $id "detach-73-marker" 30)) { $failures += "the reattached session lost its screen" }
    # the window writes the file off its main thread, so it can follow the reply
    if (-not (Wait-Until { (Test-Path $saved) -and @(& $savedDetached) -notcontains $id } 10)) { $failures += "the saved view state still lists the reattached session" }
    $missing = Invoke-Ctl $state @("session", "reattach", "--target", $id)
    if ($missing.error -ne "no such detached session") { $failures += "reattaching a shown session replied $($missing | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "server-reattached" $window
    $failures
}

# server-pickers (#72): Window > Open Remote Window... opens the only remote's window without asking, and Session > Remote > New Remote
# Session... from a local window starts a session there, in the server workspace named like the local window's current one
function Invoke-ServerPickers($Shell, $Backend) {
    $state = $Shell.State
    $openRemoteWindowCommand = 88; $newRemoteSessionCommand = 87  # NativeMenu.Command
    $local = [AgtermWin32]::Owned($Shell.Process.Id, "agterm-shell", $false) | Select-Object -First 1
    if (-not $local) { return @("no local window") }
    $failures = @()

    Note "Open Remote Window"
    [AgtermSettings]::PostMessageW($local, $commandMessage, [IntPtr]$openRemoteWindowCommand, [IntPtr]::Zero) | Out-Null
    $window = Get-ServerShellWindow $Shell
    if (-not $window) { return @("Open Remote Window... opened no server window") }
    if (-not (Wait-Until { (Get-RemoteWindow $state $Backend.Name).remote.state -eq "connected" } 60)) { return @("$($Backend.Name) did not connect") }

    Note "New Remote Session from a local workspace"
    $made = Invoke-Ctl $state @("session", "new", "--workspace-name", "pick-72", "--create-workspace", "--command", "cmd.exe /d /k")
    if (-not $made.ok) { return @("session new in pick-72 replied $($made | ConvertTo-Json -Compress)") }
    $before = @((Get-BackendZmxTree $Backend).sessions | % { $_.id })
    [AgtermSettings]::PostMessageW($local, $commandMessage, [IntPtr]$newRemoteSessionCommand, [IntPtr]::Zero) | Out-Null
    $created = Wait-Until { @((Get-BackendZmxTree $Backend).sessions | ? { $before -notcontains $_.id }) | Select-Object -First 1 } 60
    if (-not $created) { return @("New Remote Session... created no session on $($Backend.Name)") }
    $tree = & $Backend.Ctl @("tree", "--json")
    $workspace = try { ($tree.Out | ConvertFrom-Json).result.tree.workspaces | ? { @($_.sessions | % { $_.id }) -contains $created.id } | Select-Object -First 1 } catch { $null }
    if ($workspace.name -ne "pick-72") { $failures += "the session went into '$($workspace.name)', not pick-72" }
    if (-not (Wait-Until { Get-Node $state $created.id } 30)) { $failures += "the server window does not list the new session" }
    Save-Snapshot $Shell "new-remote-session" $window
    $failures
}

# no closures here: run.ps1 dot-sources the case files into its script scope, which a GetNewClosure module cannot see
foreach ($name in @("server-detach", "server-pickers")) {
    $shellPreparations[$name] = { param($state) Start-LocalServer $state }
    $shellLaunches[$name] = $localServerLaunch
    $shellCaseLimits[$name] = 420
    $shellTeardowns[$name] = { param($Shell) Stop-LocalServer $Shell }
    $shellPreparations["docker-$name"] = { param($state) Start-DockerRemote $state }
    $shellCaseLimits["docker-$name"] = 420
    $shellTeardowns["docker-$name"] = { param($Shell) Stop-DockerRemote $Shell }
}
$shellCases["server-detach"] = { param($Shell) if ($localServer.Failure) { return @($localServer.Failure) }; Invoke-ServerDetach $Shell $localServerBackend }
$shellCases["docker-server-detach"] = { param($Shell) if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }; Invoke-ServerDetach $Shell $dockerServerBackend }
$shellCases["server-pickers"] = { param($Shell) if ($localServer.Failure) { return @($localServer.Failure) }; Invoke-ServerPickers $Shell $localServerBackend }
$shellCases["docker-server-pickers"] = { param($Shell) if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }; Invoke-ServerPickers $Shell $dockerServerBackend }

# local-server variants of the WSL gate's overlay and status cases, on a session of the local server
function Invoke-OnLocalServerSession($Shell, [scriptblock]$Test) {
    if ($localServer.Failure) { return @($localServer.Failure) }
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $Shell.State $localServerBackend
    if ($session.Failure) { return @($session.Failure) }
    Invoke-Ctl $Shell.State @("session", "select", "--target", $session.Id) | Out-Null
    & $Test $session.Id
}

foreach ($name in @("local-server-overlay-program", "local-server-overlay-html", "local-server-status")) {
    $shellPreparations[$name] = { param($state) Start-LocalServer $state }
    $shellLaunches[$name] = $localServerLaunch
    $shellCaseLimits[$name] = 300
    $shellTeardowns[$name] = { param($Shell) Stop-LocalServer $Shell }
}
$shellCases["local-server-overlay-program"] = { param($Shell) Invoke-OnLocalServerSession $Shell { param($id) Test-ServerOverlayProgram $Shell $id } }
$shellCases["local-server-overlay-html"] = { param($Shell) Invoke-OnLocalServerSession $Shell { param($id) Test-ServerOverlayHtml $Shell $id } }
$shellCases["local-server-status"] = {
    param($Shell)
    Invoke-OnLocalServerSession $Shell { param($id) Test-ServerStatusSet $Shell $id { (& $localServerBackend.Ctl @("tree", "--json")).Out } { param($a) & $localServerBackend.Ctl $a } }
}
