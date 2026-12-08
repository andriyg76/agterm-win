# docker-remote: an Ubuntu container (docker-remote\Dockerfile) as a remote.properties remote reached by docker exec, so
# the defined-remote path is driven by something other than wsl.exe. Dot-sourced by shell-cases.ps1. It needs Docker
# running Linux containers and skips without them (run.ps1's ShellCaseSkipReason), as on GitHub's Windows runners.

$dockerRemoteName = "agterm-docker"
$dockerRemoteImage = "agterm-remote-test:gate"
$dockerRemoteUid = 2000
$dockerPrompt = 'agterm@agterm-remote:\S*\$'
$dockerRemote = [pscustomobject]@{ Container = $null; Failure = $null }

function Invoke-Docker([string[]]$Arguments, [hashtable]$Environment = @{}) {
    $ErrorActionPreference = "Continue"
    $saved = @{}
    foreach ($key in $Environment.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $Environment[$key]) }
    try { $out = (& docker.exe @Arguments 2>&1 | Out-String).Trim() } finally {
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function DockerRemoteSkipReason {
    if (-not (Get-Command docker.exe -ErrorAction SilentlyContinue)) { return "no docker.exe on PATH" }
    $os = Invoke-Docker @("version", "--format", "{{.Server.Os}}")
    if ($os.Code -ne 0) { return "docker reaches no engine: $(@($os.Out -split "`n")[0])" }
    if ($os.Out -ne "linux") { return "docker runs $($os.Out) containers; the case needs Linux containers" }
    $null
}

# Invoke-InContainer runs a shell line as the remote's user, with the remote's own environment. The line holds no double
# quote: Windows PowerShell passes one inside a native argument unescaped.
function Invoke-InContainer([string]$Line, [hashtable]$Environment = @{}) {
    $variables = @("-e", "XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid") + @($Environment.Keys | % { "-e"; "$_=$($Environment[$_])" })
    Invoke-Docker (@("exec", "-u", "agterm", "-w", "/home/agterm") + $variables + @($dockerRemote.Container, "/bin/sh", "-c", $Line))
}

function Get-ServerZmxTree {
    $tree = Invoke-InContainer '$HOME/.local/bin/agtermctl zmx tree --json'
    if ($tree.Code -eq 0) { try { ($tree.Out | ConvertFrom-Json).result.remote } catch { $null } }
}

function Wait-ContainerBooted {
    Wait-Until {
        $state = (Invoke-Docker @("exec", $dockerRemote.Container, "systemctl", "is-system-running")).Out
        ($state -eq "running" -or $state -eq "degraded") -and (Invoke-InContainer "test -S /run/user/$dockerRemoteUid/systemd/private").Code -eq 0
    } 60
}

# Start-DockerRemote builds the image, starts the container and installs agterm-server before the window starts, as a
# user would; a failure is the case's first finding. The container lives until Stop-DockerRemote, which runs either way.
function Start-DockerRemote([string]$state, [switch]$Ssh) {
    try {
        $dir = Split-Path $state
        $tty = Join-Path $dir "docker-tty.exe"
        # PowerShell 7's Add-Type builds only libraries; .NET Framework's compiler builds the console executable on either
        $csc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
        $compiled = (& $csc /nologo /out:$tty (Join-Path $PSScriptRoot "docker-remote\DockerTty.cs") 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE) { throw "csc DockerTty.cs exited ${LASTEXITCODE}: $compiled" }

        $context = Join-Path $PSScriptRoot "docker-remote"
        $built = Invoke-Docker @("build", "-q", "-t", $dockerRemoteImage, $context)
        # over ssh the desktop credential helper has no logon session, and a public base image needs no credentials
        if ($built.Code -ne 0 -and $built.Out -match "error getting credentials") {
            $config = Join-Path $dir "docker-config"
            New-Item -ItemType Directory -Force $config | Out-Null
            $built = Invoke-Docker @("build", "-q", "-t", $dockerRemoteImage, $context) @{ DOCKER_CONFIG = $config }
        }
        if ($built.Code -ne 0) { throw "docker build failed: $($built.Out)" }

        # systemd as pid 1 needs its own writable cgroup tree and a tmpfs /run; no port is published
        $dockerRemote.Container = "agterm-remote-test-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $published = if ($Ssh) { @("-p", "127.0.0.1::22") } else { @() }
        $run = Invoke-Docker (@("run", "-d", "--name", $dockerRemote.Container, "--hostname", "agterm-remote", "--privileged",
            "--cgroupns=private", "--tmpfs", "/run", "--tmpfs", "/run/lock", "--label", "agterm-remote-test") + $published + @($dockerRemoteImage))
        if ($run.Code -ne 0) { $dockerRemote.Container = $null; throw "docker run failed: $($run.Out)" }
        if (-not (Wait-ContainerBooted)) { throw "the container's systemd and user manager did not come up within 60 s" }

        # docker exec starts no login session, so the remote's command supplies the XDG_RUNTIME_DIR ssh gets from PAM and
        # wsl.exe sets itself; without it systemctl --user fails: "Failed to connect to bus: No medium found"
        $config = Join-Path $state "config"
        New-Item -ItemType Directory -Force $config | Out-Null
        $line = "$dockerRemoteName = `"$($tty -replace '\\', '\\')`" exec -i -u agterm -w /home/agterm " +
            "-e XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid $($dockerRemote.Container)"
        [IO.File]::WriteAllText((Join-Path $config "remote.properties"), "# seeded by the docker-remote case`n$line`n")

        $ErrorActionPreference = "Continue"
        $env:AGTERM_STATE_DIR = $state
        try { $install = (& $ctl server install $dockerRemoteName --if-different replace 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE } finally { Remove-Item Env:AGTERM_STATE_DIR }
        Set-Content (Join-Path $dir "server-install.txt") $install
        Note "server install exited $code"
        if ($code -ne 0 -and $code -ne 3) { throw "agtermctl server install $dockerRemoteName exited $code`: $install" }
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}

function Stop-DockerRemote($Shell) {
    if ($dockerRemote.Container) {
        Invoke-Docker @("logs", "--tail", "200", $dockerRemote.Container) | % { Set-Content (Join-Path $Shell.Dir "container.log") $_.Out }
        Invoke-Docker @("rm", "-f", $dockerRemote.Container) | Out-Null
    }
    Invoke-Docker @("rmi", $dockerRemoteImage) | Out-Null
}

$shellPreparations["docker-remote"] = { param($state) Start-DockerRemote $state }
$shellLaunches["docker-remote"] = @{ Minimized = $true }
$shellCaseLimits["docker-remote"] = 420
$shellTeardowns["docker-remote"] = { param($Shell) Stop-DockerRemote $Shell }

# Wait-SessionText waits for the session's screen to match, and returns it.
function Wait-SessionText([string]$State, [string]$Id, [string]$Pattern, [int]$Seconds = 30) {
    Wait-Until { $text = "$((Invoke-Ctl $State @("session", "text", "--target", $Id)).result.text)"; if ($text -match $Pattern) { $text } } $Seconds
}

# New-DockerSession makes a session on the remote and waits for its shell's prompt, returning its id or a failure.
function New-DockerSession([string]$State) {
    $created = Invoke-Ctl $State @("session", "new", "--remote", $dockerRemoteName)
    if (-not $created.ok) { return [pscustomobject]@{ Failure = "session new --remote replied $($created | ConvertTo-Json -Compress)" } }
    $id = $created.result.id
    $node = Wait-Until { Get-Node $State $id } 30
    if (-not $node) { return [pscustomobject]@{ Failure = "session $id never showed in the tree" } }
    if ($node.remoteHost -ne $dockerRemoteName) { return [pscustomobject]@{ Failure = "session $id reads remoteHost '$($node.remoteHost)'" } }
    if (-not (Wait-SessionText $State $id $dockerPrompt)) {
        return [pscustomobject]@{ Failure = "no shell prompt in session $id`: $((Invoke-Ctl $State @("session", "text", "--target", $id)).result.text)" }
    }
    [pscustomobject]@{ Id = $id; Failure = $null }
}

# Get-DockerRemoteWindow is the remote's window as window list reports it.
function Get-DockerRemoteWindow([string]$State) {
    (Invoke-Ctl $State @("window", "list")).result.windows | ? { $_.remote.host -eq $dockerRemoteName } | Select-Object -First 1
}

$shellCases["docker-remote"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $failures = @()

    # the window stays minimized throughout, so the pty checks below also cover panes made while it is
    $window = [AgtermWin32]::Owned($Shell.Process.Id, "agterm-shell", $false) | Select-Object -First 1
    if (-not $window -or -not [AgtermWin32]::IsIconic($window)) { $failures += "the window did not start minimized" }

    $opened = Invoke-Ctl $state @("window", "remote", "open", $dockerRemoteName)
    if (-not $opened.ok) { return @("window remote open replied $($opened | ConvertTo-Json -Compress)") }
    $server = Get-ServerShellWindow $Shell
    if (-not $server) { return @("window remote open opened no server window") }
    [AgtermWin32]::ShowWindow($server, 6) | Out-Null
    if (-not (Wait-Until { $w = Get-DockerRemoteWindow $state; $w.open -and $w.remote.state -eq "connected" } 60)) {
        return @("$dockerRemoteName did not connect: $((Invoke-Ctl $state @("window", "list")).result.windows | ConvertTo-Json -Compress -Depth 4)")
    }
    Note "connected"

    # the server keeps the window's tint: set through the viewer, it comes back in the catalog and on the server
    $remoteWindow = (Get-DockerRemoteWindow $state).id
    $tinted = Invoke-Ctl $state @("window", "tint", $remoteWindow, "red", "--on", "name")
    if (-not $tinted.ok -and "$($tinted.error)" -match "too old for window tints") { Note "window tint skipped: $($tinted.error)" }
    elseif (-not $tinted.ok) { $failures += "window tint on the server window replied $($tinted | ConvertTo-Json -Compress)" }
    else {
        if (-not (Wait-Until { $w = Get-DockerRemoteWindow $state; $w.tint -eq "red" -and "$($w.tintOn)" -eq "name" } 15)) {
            $failures += "the server window's tint never came back: $(Get-DockerRemoteWindow $state | ConvertTo-Json -Compress -Depth 4)"
        }
        $served = Invoke-InContainer '$HOME/.local/bin/agtermctl window list --json'
        if ($served.Code -ne 0 -or (($served.Out | ConvertFrom-Json).result.windows[0].tint -ne "red")) {
            $failures += "agterm-server does not report the tint: $($served.Out)"
        }
        Invoke-Ctl $state @("window", "tint", $remoteWindow, "clear") | Out-Null
        Note "server window tint set and cleared"
    }

    $session = New-DockerSession $state
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Note "session $id at a prompt"

    # the pane's attach must hold a pty sized by the window, not docker exec's pipes
    $nonce = [guid]::NewGuid().ToString("N").Substring(0, 8)
    # each answer carries a tag its echoed command line cannot match
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo docker-$nonce-`$((6*7)) tty-`$(tty) size-`$(stty size | tr ' ' x)`r") | Out-Null
    $text = Wait-SessionText $state $id "docker-$nonce-42"
    if (-not $text) { $failures += "the command's output did not come back" }
    elseif ($text -notmatch "tty-/dev/pts/\d+") { $failures += "the pane has no pty: $text" }
    elseif ($text -notmatch "size-[1-9]\d*x[1-9]\d*") { $failures += "the pane's pty has no size: $text" }
    else { Note "pane: $($Matches[0])" }
    Note "typed and read back"

    # a second session takes the window's selection; the first, out of view, still answers type and text (#277)
    $other = New-DockerSession $state
    if ($other.Failure) { $failures += "second session: $($other.Failure)" }
    else {
        Invoke-Ctl $state @("session", "select", "--target", $other.Id) | Out-Null
        $typed = Invoke-Ctl $state @("session", "type", "--target", $id, "echo hidden-$nonce-`$((7*6))`r")
        if (-not $typed.ok) { $failures += "session type into the session out of view replied $($typed | ConvertTo-Json -Compress)" }
        elseif (-not (Wait-SessionText $state $id "hidden-$nonce-42")) { $failures += "the session out of view did not read back what was typed" }
        else { Note "typed and read back out of view" }
        Invoke-Ctl $state @("session", "close", "--target", $other.Id) | Out-Null
    }

    # an ask the server pane names itself in with --pane-id shows over that pane (#278); closing the session ends it
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "type", "--target", $id, ("`$HOME/.local/bin/agtermctl ask pane-ask-$nonce --choice a=A --choice b=B " +
        "--target `"`$AGTERM_SESSION_ID`" --pane-id `"`$AGTERM_PANE_ID`" --timeout 20`r")) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).ask } 15)) {
        $failures += "an ask with --pane-id never showed on the server session: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)"
    } else { Note "pane ask shown" }

    $tree = Get-ServerZmxTree
    $daemons = @($tree.sessions | ? { $_.id -eq $id } | % { $_.panes } | % { $_.daemon } | ? { $_ })
    if (-not $daemons) { $failures += "the server's zmx tree does not list session $id" }
    $closed = Invoke-Ctl $state @("session", "close", "--target", $id)
    if (-not $closed.ok) { $failures += "session close replied $($closed | ConvertTo-Json -Compress)" }
    foreach ($daemon in $daemons) {
        # the name reaches the probe through its environment, so the probe's own command line never matches it
        $gone = Wait-Until {
            (Invoke-InContainer 'for p in /proc/[0-9]*; do tr ''\0'' _ <$p/cmdline 2>/dev/null | grep -q -- $DAEMON && exit 1; done; test ! -S $DIR/$DAEMON' @{
                DAEMON = $daemon; DIR = $tree.endpoint.socketDirectory }).Code -eq 0
        } 20
        if (-not $gone) { $failures += "daemon $daemon outlived session close" }
    }
    if ((Get-ServerZmxTree).sessions | ? { $_.id -eq $id }) { $failures += "the server still lists session $id after close" }
    Note "closed; daemons gone"

    # a defined remote gets no -L forward, so a page or link to the server's loopback opens at Windows' own port; WSL2
    # shares it with Windows, a container does not, so that is recorded as this remote's limit rather than asserted
    Invoke-Docker @("exec", "-d", "-u", "agterm", $dockerRemote.Container, "python3", "-m", "http.server", "8099", "--bind", "127.0.0.1") | Out-Null
    $served = Wait-Until { (Invoke-InContainer "bash -c 'exec 3<>/dev/tcp/127.0.0.1/8099'").Code -eq 0 } 15
    $ErrorActionPreference = "Continue"
    & "$env:SystemRoot\System32\curl.exe" --silent --max-time 5 --output NUL "http://127.0.0.1:8099/" 2>$null
    $reached = $LASTEXITCODE -eq 0
    Note ("limit: the container's 127.0.0.1:8099 (served: $([bool]$served)) is " + $(if ($reached) { "reachable" } else { "not reachable" }) + " from Windows")
    Set-Content (Join-Path $Shell.Dir "loopback.txt") "served in container: $([bool]$served); reachable from Windows: $reached"

    $stopped = Invoke-Docker @("stop", "-t", "15", $dockerRemote.Container)
    if ($stopped.Code -ne 0) { return $failures + @("docker stop failed: $($stopped.Out)") }
    $down = Wait-Until { $w = Get-DockerRemoteWindow $state; if ($w -and $w.remote.state -ne "connected") { $w } } 60
    if (-not $down) { $failures += "the remote still reads connected 60 s after the container stopped" }
    $remote = (Get-DockerRemoteWindow $state).remote
    Note "container stopped; remote reads $($remote.state)"

    $started = Invoke-Docker @("start", $dockerRemote.Container)
    if ($started.Code -ne 0) { return $failures + @("docker start failed: $($started.Out)") }
    if (-not (Wait-ContainerBooted)) { return $failures + @("the restarted container did not boot") }
    $back = Wait-Until { (Get-DockerRemoteWindow $state).remote.state -eq "connected" } 90
    $remote = (Get-DockerRemoteWindow $state).remote
    if ($back) {
        Note "container restarted; reconnected"
        $again = New-DockerSession $state
        if ($again.Failure) { $failures += "after the restart: $($again.Failure)" }
        else { Invoke-Ctl $state @("session", "close", "--target", $again.Id) | Out-Null }
    } elseif (-not (Invoke-Ctl $state @("tree")).ok) {
        $failures += "the window stopped answering after the container restarted"
    } else {
        Note "container restarted; not reconnected within 90 s, remote reads $($remote.state)"
        Set-Content (Join-Path $Shell.Dir "reconnect.txt") "not reconnected: $($remote | ConvertTo-Json -Compress -Depth 4)"
    }
    Save-Snapshot $Shell "after-restart"
    $failures
}

# Get-SessionArea is the rectangle the session's visible terminals cover, the area a HUD is placed in; null while no
# pane is enabled, as right after a cover closes, before the next layout enables them again (#216).
function Get-SessionArea([IntPtr]$Window) {
    $panes = @(Get-Panes $Window | ? { [AgtermSettings]::IsWindowEnabled($_) } | % { Get-Rect $_ })
    if (-not $panes) { return $null }
    [pscustomobject]@{
        Left = ($panes | % { [int]$_.Left } | Measure-Object -Minimum).Minimum
        Top = ($panes | % { [int]$_.Top } | Measure-Object -Minimum).Minimum
        Right = ($panes | % { [int]$_.Right } | Measure-Object -Maximum).Maximum
        Bottom = ($panes | % { [int]$_.Bottom } | Measure-Object -Maximum).Maximum
    }
}

# Get-HudPanel is the shown HUD: the one overlay frame that takes no input.
function Get-HudPanel([IntPtr]$Window) {
    [AgtermWin32]::VisibleChildren($Window, "agterm-overlay") | ? { -not [AgtermSettings]::IsWindowEnabled($_) } | Select-Object -First 1
}

# Test-HudAnchor checks the panel keeps 10% of the area clear at its anchor's edges, within the area's padding.
function Test-HudAnchor($Rect, $Area, [string]$Anchor) {
    $marginX = ($Area.Right - $Area.Left) * 0.1; $marginY = ($Area.Bottom - $Area.Top) * 0.1; $slack = 12
    $checks = @{
        "top-right" = @(@("right", ($Area.Right - $marginX), $Rect.Right), @("top", ($Area.Top + $marginY), $Rect.Top))
        "bottom-left" = @(@("left", ($Area.Left + $marginX), $Rect.Left), @("bottom", ($Area.Bottom - $marginY), $Rect.Bottom))
    }
    foreach ($check in $checks[$Anchor]) {
        if ([Math]::Abs($check[1] - $check[2]) -gt $slack) { "the $Anchor HUD's $($check[0]) edge is at $($check[2]), not about $([int]$check[1])" }
    }
}

# a failing installer's own reason reaches the sidebar notice and agtermctl's error, not only its exit code: a file where
# ~/.local/bin belongs makes install.sh's mkdir fail. The server is stopped first, since a failed install that leaves the
# installed version answering counts as installed (#431).
$dockerInstallFailsReason = "File exists"
$shellPreparations["docker-install-fails"] = {
    param($state)
    Start-DockerRemote $state
    if (-not $dockerRemote.Failure) {
        Invoke-InContainer 'systemctl --user disable --now agterm-server && rm -rf $HOME/.local/bin && touch $HOME/.local/bin' | Out-Null
    }
    # a chosen launch keeps the first-start question, which holds the main thread, out of this case
    Set-Content (Join-Path $state "native.json") "{`"serverLaunch`": {`"$dockerRemoteName`": `"manual`"}}"
}
$shellLaunches["docker-install-fails"] = @{ Arguments = "--wsl $dockerRemoteName --install-server"; Minimized = $true }
$shellCaseLimits["docker-install-fails"] = 300
$shellTeardowns["docker-install-fails"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-install-fails"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $failures = @()
    $notice = Wait-Until {
        $text = (Get-WSLBootstrapNotices $Shell) -join "`n"
        if ($text -match "install failed") { $text }
    } 240   # three attempts, each downloading the tarball again, which takes about 30 s through a proxy
    if (-not $notice) { $failures += "the sidebar notice never reported the failed install" }
    elseif (-not $notice.Contains($dockerInstallFailsReason)) { $failures += "the notice '$notice' does not carry the installer's reason" }
    Save-Snapshot $Shell "install-fails" (Get-ServerShellWindow $Shell 0)
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $state
    try {
        $errors = @(& $ctl server install $dockerRemoteName 2>&1 | ? { $_ -is [System.Management.Automation.ErrorRecord] } | % { $_.ToString() })
        $code = $LASTEXITCODE
    } finally { Remove-Item Env:AGTERM_STATE_DIR }
    if ($code -ne 1) { $failures += "agtermctl server install exited $code" }
    if (-not ($errors -join "`n").Contains($dockerInstallFailsReason)) { $failures += "agtermctl's error '$($errors -join ' ')' does not carry the installer's reason" }
    $failures
}

# docker-attach-remote (#380): `zmx attach --companions` attaches a remote.properties remote's session and its companion as
# local rows whose panes run zmx attach in the container; closing a row leaves the session running there. File > Attach
# Remote... shows the remote's sessions in the picker (needs Docker with Linux containers)
$shellPreparations["docker-attach-remote"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-attach-remote"] = 420
$shellTeardowns["docker-attach-remote"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-attach-remote"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $attachRemoteCommand = 89  # NativeMenu.Command
    $local = [AgtermWin32]::Owned($Shell.Process.Id, "agterm-shell", $false) | Select-Object -First 1
    if (-not $local) { return @("no local window") }
    $failures = @()

    Note "a session and its companion on the server"
    $ctlIn = '$HOME/.local/bin/agtermctl'
    $made = Invoke-InContainer "$ctlIn session new --workspace-name attach-380 --create-workspace --name agent --json"
    $parent = try { ($made.Out | ConvertFrom-Json).result.id } catch { $null }
    if (-not $parent) { return @("session new on the server replied: $($made.Out)") }
    $companion = Invoke-InContainer "$ctlIn session new --parent $parent --name tests --json"
    $child = try { ($companion.Out | ConvertFrom-Json).result.id } catch { $null }
    if (-not $child) { return @("session new --parent on the server replied: $($companion.Out)") }
    if (-not (Wait-Until { $t = Get-ServerZmxTree; @($t.sessions | ? { $_.id -eq $parent -or $_.id -eq $child }).Count -eq 2 } 30)) {
        return @("the server's zmx tree does not list both sessions: $((Get-ServerZmxTree) | ConvertTo-Json -Compress -Depth 5)")
    }

    $tree = Invoke-Ctl $state @("zmx", "tree", $dockerRemoteName)
    if (-not $tree.ok -or -not @($tree.result.remote.sessions | ? { $_.id -eq $parent })) { $failures += "zmx tree $dockerRemoteName replied $($tree | ConvertTo-Json -Compress -Depth 5)" }

    Note "zmx attach --companions"
    $attached = Invoke-Ctl $state @("zmx", "attach", $dockerRemoteName, $parent, "--companions")
    if (-not $attached.ok) { return $failures + @("zmx attach --companions replied $($attached | ConvertTo-Json -Compress -Depth 5)") }
    $row = $attached.result.id
    $node = Wait-Until { Get-Node $state $row } 30
    if (-not $node) { return $failures + @("the attached row $row never showed in the tree") }
    if ($node.remoteHost -ne $dockerRemoteName) { $failures += "the attached row reads remoteHost '$($node.remoteHost)'" }
    $kid = Wait-Until { Get-Node $state $attached.result.remoteGroup.companions[0].id } 10
    if (-not $kid -or $kid.parent -ne $row) { $failures += "the companion did not attach under the row: $($attached.result.remoteGroup | ConvertTo-Json -Compress -Depth 4)" }

    $nonce = [guid]::NewGuid().ToString("N").Substring(0, 8)
    if (-not (Wait-SessionText $state $row $dockerPrompt)) { $failures += "no shell prompt in the attached row: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)" }
    else {
        Invoke-Ctl $state @("session", "type", "--target", $row, "echo attached-$nonce-`$((6*7)) on-`$(hostname)`r") | Out-Null
        $text = Wait-SessionText $state $row "attached-$nonce-42 on-agterm-remote"
        if (-not $text) { $failures += "the attached row did not run on the server: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)" }
        else { Note "typed and read back in the attached row" }
    }
    Save-Snapshot $Shell "attached-row" $local

    Note "the server session's status, HUD and notifications reach the attached rows"
    $linked = Wait-Until { $n = Get-Node $state $row; if ($n.presentation.state -eq "connected") { $n } } 30
    if (-not $linked) { $failures += "the attached row's presentation reads $((Get-Node $state $row).presentation | ConvertTo-Json -Compress)" }
    else {
        Invoke-InContainer "$ctlIn session status blocked --target $parent" | Out-Null
        if (-not (Wait-Until { (Get-Node $state $row).status -eq "blocked" } 15)) {
            $failures += "the server's blocked status reads '$((Get-Node $state $row).status)' on the attached row"
        }
        $hud = Invoke-InContainer ('$HOME/.local/bin/agtermctl session hud --markdown **attached:**\ 380 --position top-right --target ' + $parent)
        if ($hud.Code -ne 0) { $failures += "the server refused the HUD: $($hud.Out)" }
        elseif (-not (Wait-Until { (Get-Node $state $row).hud -and (Get-HudPanel $local) } 15)) {
            $failures += "the server's HUD did not show on the attached row: hud $((Get-Node $state $row).hud | ConvertTo-Json -Compress)"
        }
        else { Save-Snapshot $Shell "attached-presentation" $local }
        Invoke-InContainer "$ctlIn notify --target $child built-$nonce" | Out-Null
        if (-not (Wait-Until { (Get-Node $state $kid.id).unseen -eq 1 } 15)) {
            $failures += "the server's notify left the companion's unseen at '$((Get-Node $state $kid.id).unseen)'"
        }
        Invoke-InContainer "$ctlIn session hud close --target $parent" | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $row).hud -and -not (Get-HudPanel $local) } 15)) { $failures += "the server's hud close left the HUD on the attached row" }
        Invoke-InContainer "$ctlIn session status idle --target $parent" | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $row).status } 15)) { $failures += "the server's idle status left '$((Get-Node $state $row).status)'" }
    }

    Note "a split and a terminate on the attached rows run on the server"
    $split = Invoke-Ctl $state @("session", "split", "on", "--target", $row)
    if (-not $split.ok) { $failures += "session split on the attached row replied $($split | ConvertTo-Json -Compress -Depth 4)" }
    elseif (-not (Wait-Until { @((Get-ServerZmxTree).sessions | ? { $_.id -eq $parent })[0].panes.Count -eq 2 } 20)) {
        $failures += "the server session has no split after session split: $((Get-ServerZmxTree).sessions | ? { $_.id -eq $parent } | ConvertTo-Json -Compress -Depth 4)"
    }
    elseif (-not (Wait-Until { $n = Get-Node $state $row; $n.split -and $n.hasSplit } 30)) { $failures += "the server's split never showed on the attached row" }
    elseif (-not (Wait-Until { "$((Invoke-Ctl $state @("session", "text", "--target", $row, "--pane", "right")).result.text)" -match $dockerPrompt } 30)) { $failures += "no shell prompt in the attached row's new split" }
    else {
        Note "the attached row's split runs on the server and shows here"
        Save-Snapshot $Shell "attached-split" $local
    }
    # a session of its own, so the picker step below still lists the agent and its companion
    $doomedMade = Invoke-InContainer "$ctlIn session new --workspace-name attach-380 --name doomed --json"
    $doomed = try { ($doomedMade.Out | ConvertFrom-Json).result.id } catch { $null }
    $doomedRow = if ($doomed -and (Wait-Until { @((Get-ServerZmxTree).sessions | ? { $_.id -eq $doomed }).Count -eq 1 } 30)) {
        (Invoke-Ctl $state @("zmx", "attach", $dockerRemoteName, $doomed)).result.id
    }
    if (-not $doomedRow) { $failures += "could not attach a session to terminate: $($doomedMade.Out)" }
    else {
        $ended = Invoke-Ctl $state @("session", "close", "--terminate", "--target", $doomedRow)
        if (-not $ended.ok) { $failures += "session close --terminate on the attached row replied $($ended | ConvertTo-Json -Compress -Depth 4)" }
        else {
            if (-not (Wait-Until { -not @((Get-ServerZmxTree).sessions | ? { $_.id -eq $doomed }) } 20)) { $failures += "the server's session survived session close --terminate" }
            if (-not (Wait-Until { -not (Get-Node $state $doomedRow) } 15)) { $failures += "the terminated row stayed here" }
        }
    }

    Note "closing the rows leaves the server's sessions running"
    Invoke-Ctl $state @("session", "close", "--target", $row) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $row) } 15)) { $failures += "the attached row did not close" }
    Start-Sleep 2
    $after = Get-ServerZmxTree
    if (@($after.sessions | ? { $_.id -eq $parent }).Count -ne 1) { $failures += "closing the attached row ended the server's session" }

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
    $failures
}

# docker-ssh-remote (#380): the container reached over ssh. A remote.properties line running Windows OpenSSH lists and
# attaches its session as docker-attach-remote does over docker exec, and a destination the file does not define goes
# to ssh too instead of being refused (needs Docker with Linux containers and ssh.exe)
$dockerSshName = "agterm-docker-ssh"
$shellPreparations["docker-ssh-remote"] = {
    param($state)
    Start-DockerRemote $state -Ssh
    if ($dockerRemote.Failure) { return }
    try {
        $dir = Split-Path $state
        $key = Join-Path $dir "ssh-key"
        $made = (& cmd.exe /d /c "ssh-keygen -q -t ed25519 -C agterm-test -N `"`" -f `"$key`"" 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE) { throw "ssh-keygen exited ${LASTEXITCODE}: $made" }
        $public = (Get-Content "$key.pub" -Raw).Trim()
        $authorized = Invoke-InContainer "mkdir -p .ssh && chmod 700 .ssh && echo '$public' > .ssh/authorized_keys && chmod 600 .ssh/authorized_keys"
        if ($authorized.Code -ne 0) { throw "authorizing the key failed: $($authorized.Out)" }
        $port = ((Invoke-Docker @("port", $dockerRemote.Container, "22/tcp")).Out -split "`n")[0] -replace '^.*:', ''
        if ($port -notmatch '^\d+$') { throw "docker port names no ssh port: $port" }
        $dockerRemote | Add-Member -Force SshPort $port
        $known = Join-Path $dir "ssh-known-hosts"
        $escape = { param($path) $path -replace '\\', '\\' }
        $line = "$dockerSshName = ssh -t -p $port -i `"$(& $escape $key)`" -o BatchMode=yes -o StrictHostKeyChecking=accept-new " +
            "-o `"UserKnownHostsFile=$(& $escape $known)`" agterm@127.0.0.1"
        Add-Content (Join-Path $state "config\remote.properties") $line
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}
$shellCaseLimits["docker-ssh-remote"] = 360
$shellTeardowns["docker-ssh-remote"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-ssh-remote"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $local = [AgtermWin32]::Owned($Shell.Process.Id, "agterm-shell", $false) | Select-Object -First 1
    if (-not $local) { return @("no local window") }
    $failures = @()

    Note "a session on the server, listed over ssh"
    $made = Invoke-InContainer '$HOME/.local/bin/agtermctl session new --workspace-name ssh-380 --create-workspace --name over-ssh --json'
    $session = try { ($made.Out | ConvertFrom-Json).result.id } catch { $null }
    if (-not $session) { return @("session new on the server replied: $($made.Out)") }
    if (-not (Wait-Until { @((Get-ServerZmxTree).sessions | ? { $_.id -eq $session }).Count -eq 1 } 30)) { return @("the server's zmx tree does not list the session") }
    $tree = Invoke-Ctl $state @("zmx", "tree", $dockerSshName)
    if (-not $tree.ok -or -not @($tree.result.remote.sessions | ? { $_.id -eq $session })) {
        return @("zmx tree $dockerSshName replied $($tree | ConvertTo-Json -Compress -Depth 5)")
    }

    Note "zmx attach over ssh"
    $attached = Invoke-Ctl $state @("zmx", "attach", $dockerSshName, $session)
    if (-not $attached.ok) { return $failures + @("zmx attach $dockerSshName replied $($attached | ConvertTo-Json -Compress -Depth 5)") }
    $row = $attached.result.id
    $node = Wait-Until { Get-Node $state $row } 30
    if (-not $node) { return $failures + @("the attached row $row never showed in the tree") }
    if ($node.remoteHost -ne $dockerSshName) { $failures += "the attached row reads remoteHost '$($node.remoteHost)'" }
    $nonce = [guid]::NewGuid().ToString("N").Substring(0, 8)
    if (-not (Wait-SessionText $state $row $dockerPrompt)) { $failures += "no shell prompt in the row attached over ssh: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)" }
    else {
        Invoke-Ctl $state @("session", "type", "--target", $row, "echo ssh-$nonce-`$((6*7)) on-`$(hostname)`r") | Out-Null
        if (-not (Wait-SessionText $state $row "ssh-$nonce-42 on-agterm-remote")) {
            $failures += "the row attached over ssh did not run on the server: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)"
        }
        else { Note "typed and read back in the row attached over ssh" }
    }
    Save-Snapshot $Shell "ssh-attached-row" $local
    Invoke-Ctl $state @("session", "close", "--target", $row) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $row) } 15)) { $failures += "the row attached over ssh did not close" }

    Note "a destination remote.properties does not define goes to ssh"
    # the user's own known_hosts has no key for the container, so BatchMode ssh stops there: the reply proves the route
    $oneOff = Invoke-Ctl $state @("zmx", "tree", "ssh://agterm@127.0.0.1:$($dockerRemote.SshPort)")
    if ($oneOff.ok) { Note "the one-off destination answered: the user's ssh already trusts it" }
    elseif ($oneOff.error -match "not defined|neither defined" -or $oneOff.error -notmatch "Host key|Permission denied|verification") {
        $failures += "the one-off ssh destination replied $($oneOff | ConvertTo-Json -Compress)"
    }
    $failures
}

# the server's own agtermctl creating and deleting workspaces and sessions in quick succession leaves the server window's
# sidebar drawn as a full repaint draws it, as sidebar-churn checks a local window (#341)
$shellPreparations["server-sidebar-churn"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["server-sidebar-churn"] = 300
$shellTeardowns["server-sidebar-churn"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["server-sidebar-churn"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $opened = Invoke-Ctl $state @("window", "remote", "open", $dockerRemoteName)
    if (-not $opened.ok) { return @("window remote open replied $($opened | ConvertTo-Json -Compress)") }
    $window = Get-ServerShellWindow $Shell
    if (-not $window) { return @("window remote open opened no server window") }
    if (-not (Wait-Until { (Get-DockerRemoteWindow $state).remote.state -eq "connected" } 60)) { return @("$dockerRemoteName did not connect") }
    $session = New-DockerSession $state
    if ($session.Failure) { return @($session.Failure) }
    $tree = Get-Sidebar $window
    if (-not $tree) { return @("no sidebar tree in the server window") }
    $serverWindow = (Get-DockerRemoteWindow $state).id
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
    $failures = @()
    for ($round = 0; $round -lt 3; $round++) {
        # through base64, so no quote of the script meets Windows argument quoting on its way to the container's sh
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script.Replace("ROUND", "$round").Replace("`r", "")))
        $churn = Invoke-InContainer "echo $encoded | base64 -d | sh"
        if ($churn.Out -notmatch "churned") { return $failures + @("round $($round): the server's churn did not finish: $($churn.Out)") }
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
