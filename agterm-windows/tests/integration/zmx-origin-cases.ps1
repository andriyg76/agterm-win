# zmx tree and agterm-sh.exe (#331): a Live session is offered to another machine by its portable daemon name, the
# shim runs the lines an upstream Mac sends over ssh, a Mac's remote window subscribes to a window's catalog, and a Mac
# presents a session. Dot-sourced by shell-cases.ps1.

$shellPreparations["zmx-tree-origin"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
}

# Invoke-Shim runs agterm-sh.exe as sshd runs its DefaultShell, `agterm-sh.exe -c <line>`; with -Forced, as a key's forced
# command, with the line in SSH_ORIGINAL_COMMAND.
function Invoke-Shim([string]$State, [string]$Line, [switch]$Forced) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    $shim = Join-Path (Split-Path $ctl) "agterm-sh.exe"
    try {
        if ($Forced) {
            $env:SSH_ORIGINAL_COMMAND = $Line
            $out = (& $shim 2>&1 | Out-String).Trim()
        } else {
            # sshd quotes the command as one argument, as Start-Process passes this line
            $process = Start-Process $shim -ArgumentList "-c `"$($Line -replace '"', '\"')`"" -NoNewWindow -Wait -PassThru `
                -RedirectStandardOutput "$State\shim.out" -RedirectStandardError "$State\shim.err"
            $global:LASTEXITCODE = $process.ExitCode
            $out = ((Get-Content "$State\shim.out", "$State\shim.err" -Raw -ErrorAction SilentlyContinue) -join "").Trim()
        }
    } finally { Remove-Item Env:AGTERM_STATE_DIR, Env:SSH_ORIGINAL_COMMAND -ErrorAction SilentlyContinue }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

$shellCases["zmx-tree-origin"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the session showed no prompt") }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint
    $failures = @()

    Note "zmx tree lists the session by its portable daemon name"
    $tree = Wait-Until { $reply = Invoke-Ctl $state @("zmx", "tree"); if ($reply.result.remote.sessions | ? { $_.id -eq $id }) { $reply } } 15
    if (-not $tree) { return @("zmx tree does not list session $id") }
    $daemon = ($tree.result.remote.sessions | ? { $_.id -eq $id }).panes[0].daemon
    if ($daemon -notmatch '^agterm-[0-9a-f]{32}$') { $failures += "zmx tree names the daemon '$daemon', not agterm-<32 hex>" }
    if (-not (Test-Path $tree.result.remote.endpoint.executable)) { $failures += "zmx tree's endpoint executable $($tree.result.remote.endpoint.executable) does not exist" }

    Note "agterm-sh.exe runs a Mac's zmx tree line as DefaultShell and as a forced command"
    $mac = "'/bin/sh' '-c' 'PATH=`"`$PATH:/opt/homebrew/bin:/usr/local/bin:`$HOME/.local/bin`" && agtermctl zmx tree --json'"
    $shim = Invoke-Shim $state $mac
    $remote = try { ($shim.Out | ConvertFrom-Json).result.remote } catch { $null }
    if ($shim.Code -ne 0 -or -not ($remote.sessions | ? { $_.id -eq $id })) { $failures += "the shim's zmx tree exited $($shim.Code): $($shim.Out)" }

    $forced = Invoke-Shim $state $mac -Forced
    $remote = try { ($forced.Out | ConvertFrom-Json).result.remote } catch { $null }
    if ($forced.Code -ne 0 -or -not ($remote.sessions | ? { $_.id -eq $id })) { $failures += "the forced-command shim's zmx tree exited $($forced.Code): $($forced.Out)" }

    Note "the probe exits 0 and any other line goes to cmd"
    $probe = Invoke-Shim $state "true"
    if ($probe.Code -ne 0) { $failures += "the shim's probe exited $($probe.Code): $($probe.Out)" }
    $echo = Invoke-Shim $state "echo agterm-shim-passthrough"
    if ($echo.Code -ne 0 -or $echo.Out -ne "agterm-shim-passthrough") { $failures += "cmd passthrough exited $($echo.Code): $($echo.Out)" }

    Note "version advertises the window catalog, and a Mac's catalog subscribe gets the window's snapshot"
    $version = Invoke-Ctl $state @("version")
    if (-not $version.result.macCatalog.live) { $failures += "version reports no live macCatalog: $($version | ConvertTo-Json -Compress -Depth 6)" }
    $window = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.open } | Select-Object -First 1
    $snapshot = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $window.id; pageRows = $true }
    if (-not ($snapshot.workspaces.sessions | ? { $_.id -eq $id })) { $failures += "the catalog snapshot of window $($window.id) lacks session ${id}: $($snapshot | ConvertTo-Json -Compress -Depth 4)" }

    Note "an all-windows hello, the iPhone app's, is sent the open window list"
    if ($version.result.macCatalog.windows -ne $true) { $failures += "version does not advertise macCatalog.windows" }
    $listed = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; windows = $true; pageRows = $true } -Windows
    if (-not ($listed | ? { $_.id -eq $window.id })) { $failures += "the all-windows stream does not list window $($window.id): $($listed | ConvertTo-Json -Compress)" }

    Note "a Mac's zmx present gets the session's presentation snapshot with its status"
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $id) | Out-Null
    $presented = Get-StreamSnapshot $state "agtermctl zmx present $id" @{ version = 1; kinds = @("status", "hud", "context", "info"); mode = "mirror" }
    if ($presented.status.status -ne "blocked") { $failures += "the presentation snapshot of $id lacks its blocked status: $($presented | ConvertTo-Json -Compress -Depth 4)" }
    $failures
}

# Get-StreamSnapshot runs a Mac's streaming line (`catalog subscribe`, `zmx present <id>`) through agterm-sh.exe as sshd's
# DefaultShell, sends the viewer's `$Hello` frame and returns the first snapshot frame's body (an all-windows hello's
# `catalog.windows` list with -Windows), or $null within 15 s.
function Get-StreamSnapshot([string]$State, [string]$Command, [hashtable]$Hello, [switch]$Windows) {
    $info = New-Object System.Diagnostics.ProcessStartInfo (Join-Path (Split-Path $ctl) "agterm-sh.exe")
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.EnvironmentVariables["AGTERM_STATE_DIR"] = $State
    $info.Arguments = '-c "''/bin/sh'' ''-c'' ''PATH=\"$PATH:/opt/homebrew/bin\" && exec ' + $Command + '''"'
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        $process.StandardInput.WriteLine((@{ kind = "hello"; gen = 0; rev = 0; hello = $Hello } | ConvertTo-Json -Compress -Depth 4))
        $process.StandardInput.Flush()
        $deadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $deadline) {
            $read = $process.StandardOutput.ReadLineAsync()
            if (-not $read.Wait([int]($deadline - (Get-Date)).TotalMilliseconds)) { return $null }
            if ($null -eq $read.Result) { return $null }
            $frame = $read.Result | ConvertFrom-Json
            if ($Windows -and $frame.kind -eq "catalog.windows") { return ,@($frame.windows) }
            if (-not $Windows -and $frame.kind -eq "snapshot") { return $frame.snapshot }
            if ($frame.kind -eq "refused") { Note "$Command refused: $($frame.reason)"; return $null }
        }
        $null
    } finally {
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(5000)) { $process.Kill() }
    }
}

$shellTeardowns["zmx-tree-origin"] = { param($Shell) Stop-LiveDaemons $Shell }

# catalog-status-glyph (#663, umputun/agterm#1226): the activity catalog a phone or a Mac subscribes to carries each session's
# status glyph as this PC's sidebar draws it: Settings' shape and color for the state, a per-call --color over it, and
# --blink.
$shellPreparations["catalog-status-glyph"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") @'
{"general": {"restoreMode": "live"}, "agentStatus": {"blockedStatusShape": "bell", "blockedStatusColorHex": "#FF0000"}}
'@
}
$shellCases["catalog-status-glyph"] = {
    param($Shell)
    $state = $Shell.State
    $plain = New-PowerShellSession $state
    $tinted = New-PowerShellSession $state
    if (-not $plain -or -not $tinted -or -not (Wait-Prompt $state $plain) -or -not (Wait-Prompt $state $tinted)) {
        return @("the sessions never reached their prompts")
    }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint
    Invoke-Ctl $state @("session", "status", "blocked", "--blink", "--target", $plain) | Out-Null
    Invoke-Ctl $state @("session", "status", "blocked", "--color", "#00FF00", "--target", $tinted) | Out-Null
    $window = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.open } | Select-Object -First 1
    $snapshot = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $window.id; pageRows = $true; activity = $true }
    if (-not $snapshot) { return @("no catalog snapshot of window $($window.id)") }
    $failures = @()
    $sessions = @($snapshot.workspaces | % { $_.sessions })
    $first = ($sessions | ? { $_.id -eq $plain }).status
    if ($first.state -ne "blocked" -or $first.shape -ne "bell" -or $first.color -ne "#FF0000" -or $first.blink -ne $true) {
        $failures += "the blinking blocked session's status reads $($first | ConvertTo-Json -Compress), not Settings' red bell, blinking"
    }
    $second = ($sessions | ? { $_.id -eq $tinted }).status
    if ($second.shape -ne "bell" -or $second.color -ne "#00FF00" -or $second.blink) {
        $failures += "the --color session's status reads $($second | ConvertTo-Json -Compress), not a green bell without blink"
    }
    $failures
}
$shellTeardowns["catalog-status-glyph"] = { param($Shell) Stop-LiveDaemons $Shell }

# window-expose (#763): a window hidden from other hosts is left out of an all-windows viewer's list and its catalog
# subscribe is refused; the title bar's menu hides it and the palette shows it again.
$shellPreparations["window-expose"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
}
$shellCases["window-expose"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint
    $window = Get-ShellWindow $Shell
    if (-not $window -or -not (Bring-Front $window)) { return @("no agterm-shell window in front") }
    $node = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.open } | Select-Object -First 1
    $exposed = { ((Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $node.id }).exposed }
    $failures = @()
    if ((& $exposed) -ne $true) { $failures += "a new local window reads exposed $(& $exposed)" }

    Note "the title bar's menu hides the window from other hosts"
    $bar = Get-Bar $window
    $drag = Get-ScreenPoint $window ([int](($bar.Title[0] + $bar.Title[1]) / 2)) $bar.Middle
    [AgtermInput]::RightClick($drag.X, $drag.Y)
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if (-not $menu) { return $failures + @("a right click on the drag area opened no menu") }
    Save-ScreenSnapshot $Shell "window-expose-menu-shown"
    if (-not (Choose-MenuItem $Shell $menu "Show to Other Hosts")) {
        Send-Escape $menu
        return $failures + @("the window menu has no Show to Other Hosts: $(@([AgtermWin32]::MenuTitles($menu)) -join ',')")
    }
    if (-not (Wait-Until { (& $exposed) -eq $false } 10)) { return $failures + @("Show to Other Hosts left exposed $(& $exposed)") }

    Note "a hidden window's catalog is refused and an all-windows viewer is not sent it"
    if (Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $node.id; pageRows = $true }) {
        $failures += "the catalog of hidden window $($node.id) was served"
    }
    $listed = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; windows = $true; pageRows = $true } -Windows
    if ($listed | ? { $_.id -eq $node.id }) { $failures += "the all-windows stream lists hidden window $($node.id)" }
    [AgtermInput]::RightClick($drag.X, $drag.Y)
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if ($menu) { Save-ScreenSnapshot $Shell "window-expose-menu-hidden"; Send-Escape $menu }

    Note "the palette shows it to other hosts again"
    if (-not (Run-Command $window "Show to Other Hosts" "Show to Other Hosts")) { $failures += "the palette did not offer Show to Other Hosts" }
    elseif (-not (Wait-Until { (& $exposed) -eq $true } 10)) { $failures += "the palette's Show to Other Hosts left exposed $(& $exposed)" }
    elseif (-not (Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $node.id; pageRows = $true })) {
        $failures += "the catalog of window $($node.id) was refused once shown again"
    }
    Save-Snapshot $Shell "window-expose" $window
    $failures
}
$shellTeardowns["window-expose"] = { param($Shell) Stop-LiveDaemons $Shell }

# window-relay (#763): a server window shown to other hosts is opened through this host. The case's app is A, holding a
# server window of a local agterm-server (C); a second agterm-win on its own state is B, whose remote `relay-host` reaches
# A's agterm-sh, so B opens the server window as one of A's windows: A serves its catalog from its own link to
# local-server, runs B's operations through it and routes B's attaches to it, and B sees only `relay: true`. Hiding the
# window on A refuses B until it is shown again. One app cannot be both, since it serves one control request at a time
# and B's probe would wait behind its own open.
$relayHostName = "relay-host"
$relayViewer = @{}
$shellPreparations["window-relay"] = {
    param($state)
    Start-LocalServer $state
    $native = @{ general = @{ serverUpdates = "older"; restoreMode = "live" } }
    [IO.File]::WriteAllText((Join-Path $state "native.json"), ($native | ConvertTo-Json -Depth 8))
    $viewer = Join-Path (Split-Path $state) "viewer-state"
    New-Item -ItemType Directory -Force (Join-Path $viewer "config"), (Join-Path $viewer "windows") | Out-Null
    $shim = Join-Path (Split-Path $ctl) "agterm-sh.exe"
    [IO.File]::WriteAllText((Join-Path $viewer "config\remotes.conf"),
        "# seeded by window-relay`n$(Format-Remote -Name $relayHostName -Value ('"' + $shim + '" --state-dir "' + $state + '" -c {cmd}'))`n")
    [IO.File]::WriteAllText((Join-Path $viewer "native.json"), (@{ general = @{ serverUpdates = "older" } } | ConvertTo-Json -Depth 8))
    $relayViewer.State = $viewer
}
$shellLaunches["window-relay"] = $localServerLaunch
$shellCaseLimits["window-relay"] = 420
$shellTeardowns["window-relay"] = {
    param($Shell)
    if ($relayViewer.Process) { Stop-Process -Id $relayViewer.Process.Id -Force -ErrorAction SilentlyContinue }
    $log = Join-Path $relayViewer.State "agterm-win.log"
    if ($relayViewer.State -and (Test-Path $log)) { Copy-Item $log (Join-Path $Shell.Dir "viewer-agterm-win.log") }
    Stop-LocalServer $Shell
    Stop-LiveDaemons $Shell
}
$shellCases["window-relay"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $localServerBackend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    $failures = @()
    $server = Get-RemoteWindow $state $localServerName
    $relayName = $relayHostName

    Note "a hidden server window is not offered"
    if ($server.exposed) { $failures += "server window $($server.id) starts shown to other hosts" }

    Note "a second agterm-win (B) starts on its own state"
    $viewer = $relayViewer.State
    $saved = [Environment]::GetEnvironmentVariable("AGTERM_STATE_DIR")
    [Environment]::SetEnvironmentVariable("AGTERM_STATE_DIR", $viewer)
    try { $relayViewer.Process = Start-Process -FilePath $exe -PassThru } finally { [Environment]::SetEnvironmentVariable("AGTERM_STATE_DIR", $saved) }
    if (-not (Wait-Until { (Invoke-Ctl $viewer @("version")).ok } 60)) { return $failures + "the second agterm-win never answered on $viewer" }
    $refused = Invoke-Ctl $viewer @("window", "remote", "open", $relayHostName, "--origin-window", $server.id)
    if ($refused.ok) { $failures += "B opened a hidden server window through $relayHostName" }

    Note "shown, B opens it through $relayHostName and its session attaches through the relay"
    $shown = Invoke-Ctl $state @("window", "expose", $server.id, "on")
    if (-not $shown.ok) { return $failures + "window expose on the server window replied $($shown | ConvertTo-Json -Compress)" }
    if (-not (Get-RemoteWindow $state $localServerName).exposed) { $failures += "window list does not read the server window exposed" }
    $opened = Invoke-Ctl $viewer @("window", "remote", "open", $relayHostName, "--origin-window", $server.id)
    if (-not $opened.ok) { return $failures + "B's window remote open through $relayHostName replied $($opened | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Get-RemoteWindow $viewer $relayName).remote.state -eq "connected" } 60)) {
        return $failures + "$relayName did not connect on B: $((Get-RemoteWindow $viewer $relayName).remote | ConvertTo-Json -Compress)"
    }
    $relayed = Get-RemoteWindow $viewer $relayName
    if ($relayed.relay -ne $true) { $failures += "B's window does not read relay: $($relayed | ConvertTo-Json -Compress -Depth 6)" }
    $conf = Get-ChildItem $viewer -Recurse -File -ErrorAction SilentlyContinue | ? { $_.Length -lt 4MB } | Select-String -SimpleMatch "server-home" -List -ErrorAction SilentlyContinue
    if ($conf) { $failures += "B's state holds A's command for its server: $(($conf | % { $_.Path }) -join ', ')" }
    $tree = Wait-Until { $t = Invoke-Ctl $viewer @("tree", "--window", $relayed.id); if ($t.result.tree.workspaces.sessions | ? { $_.id -eq $id }) { $t } } 30
    if (-not $tree) { return $failures + "B's relayed window does not list session $id" }
    Invoke-Ctl $viewer @("session", "select", "--target", $id, "--window", $relayed.id) | Out-Null
    $bWindow = Wait-Until { [AgtermWin32]::Owned($relayViewer.Process.Id, "agterm-server", $false) | Select-Object -First 1 } 15
    Save-Snapshot $Shell "window-relay-covered" $bWindow
    $lead = Invoke-Ctl $viewer @("session", "lead", "--target", $id, "--window", $relayed.id)
    if (-not $lead.ok) { $failures += "session lead in B's relayed window replied $($lead | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { ((Get-Node $viewer $id).surfaces | ? { $_.kind -eq "left" }).lead -eq "leader" } 20)) {
        $failures += "B's relayed pane did not take the lead through the relay"
    }
    $probe = & $localServerBackend.Probe "relayed"
    $typed = Invoke-Ctl $viewer @("session", "type", "--target", $id, "--window", $relayed.id, "$($probe.Line)`r")
    if (-not $typed.ok) { $failures += "session type in B's relayed window replied $($typed | ConvertTo-Json -Compress)" }
    $read = { param([string]$S, [string]$W) (Invoke-Ctl $S @("session", "text", "--target", $id, "--window", $W)).result.text }
    if (-not (Wait-Until { (& $read $viewer $relayed.id) -match [regex]::Escape($probe.Expect) } 30)) {
        $failures += "B's relayed pane did not run what was typed into it: $(& $read $viewer $relayed.id)"
    }
    if (-not (Wait-Until { (& $read $state $server.id) -match [regex]::Escape($probe.Expect) } 15)) {
        $failures += "the line typed through the relay did not reach A's server window"
    }
    Save-Snapshot $Shell "window-relay-open" $bWindow
    Save-Snapshot $Shell "window-relay-origin" $open.Window
    $again = Invoke-Ctl $viewer @("window", "expose", $relayed.id, "on")
    if ($again.ok -or $again.error -notmatch "another host") { $failures += "window expose on B's relayed window replied $($again | ConvertTo-Json -Compress)" }

    Note "hidden on A, the relay ends and B's window waits for it"
    Invoke-Ctl $state @("window", "expose", $server.id, "off") | Out-Null
    if (-not (Wait-Until { (Get-RemoteWindow $viewer $relayName).remote.state -ne "connected" } 45)) {
        $failures += "B's relayed window stayed connected after A hid the server window"
    }
    Save-Snapshot $Shell "window-relay-hidden" $bWindow
    Invoke-Ctl $state @("window", "expose", $server.id, "on") | Out-Null
    if (-not (Wait-Until { (Get-RemoteWindow $viewer $relayName).remote.state -eq "connected" } 90)) {
        $failures += "B's relayed window did not connect again once shown: $((Get-RemoteWindow $viewer $relayName).remote | ConvertTo-Json -Compress)"
    }
    Invoke-Ctl $viewer @("session", "lead", "--target", $id, "--window", $relayed.id) | Out-Null
    $again = & $localServerBackend.Probe "back"
    $typed = Wait-Until { $t = Invoke-Ctl $viewer @("session", "type", "--target", $id, "--window", $relayed.id, "$($again.Line)`r"); if ($t.ok) { $t } } 30
    if (-not $typed -or -not (Wait-Until { (& $read $viewer $relayed.id) -match [regex]::Escape($again.Expect) } 30)) {
        $failures += "B's relayed pane did not run a line once the relay was back: $(& $read $viewer $relayed.id)"
    }
    Save-Snapshot $Shell "window-relay-back" $bWindow
    $failures
}

# window-relay-nolive (#763): outside Live sessions A serves no window of its own, but a server window it shows still
# reaches a viewer, which is what an iPhone paired with A asks for.
$shellPreparations["window-relay-nolive"] = {
    param($state)
    Start-LocalServer $state
    [IO.File]::WriteAllText((Join-Path $state "native.json"), (@{ general = @{ serverUpdates = "older"; restoreMode = "none" } } | ConvertTo-Json -Depth 8))
}
$shellLaunches["window-relay-nolive"] = $localServerLaunch
$shellCaseLimits["window-relay-nolive"] = 300
$shellTeardowns["window-relay-nolive"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["window-relay-nolive"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $localServerBackend
    if ($session.Failure) { return @($session.Failure) }
    $failures = @()
    $server = Get-RemoteWindow $state $localServerName
    $own = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.open -and $_.id -ne $server.id } | Select-Object -First 1
    if (-not $own) { return $failures + "A has no open window of its own" }
    Invoke-Ctl $state @("window", "expose", $server.id, "on") | Out-Null

    Note "an all-windows hello lists only the shown server window"
    $listed = Wait-Until { $l = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; windows = $true } -Windows; if ($l | ? { $_.id -eq $server.id }) { ,$l } } 30
    if (-not $listed) { $failures += "the all-windows stream does not list server window $($server.id)" }
    if ($listed | ? { $_.id -eq $own.id }) { $failures += "the all-windows stream lists A's own window $($own.id) outside Live sessions" }

    Note "A's own window is refused, the server window's catalog is served"
    if (Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $own.id }) { $failures += "A served its own window $($own.id) outside Live sessions" }
    $snapshot = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $server.id }
    if (-not ($snapshot.workspaces.sessions | ? { $_.id -eq $session.Id })) { $failures += "the relayed snapshot lacks session $($session.Id): $($snapshot | ConvertTo-Json -Compress -Depth 4)" }
    Save-Snapshot $Shell "window-relay-nolive" $open.Window
    $failures
}
