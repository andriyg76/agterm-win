# docker-remote: an Ubuntu container (docker-remote\Dockerfile) as a remotes.conf remote reached by docker exec, so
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
function Start-DockerRemote([string]$state, [switch]$Ssh, [switch]$NoInstall) {
    # a failure of an earlier case's preparation is not this one's
    $dockerRemote.Failure = $null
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
        $line = Format-Remote $dockerRemoteName ("`"$tty`" exec -i -u agterm -w /home/agterm " +
            "-e XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid $($dockerRemote.Container)")
        [IO.File]::WriteAllText((Join-Path $config "remotes.conf"), "# seeded by the docker-remote case`n$line`n")

        if ($NoInstall) { return }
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
        # the container's own output is empty: agterm-server, a systemd user unit, logs to the journal and zmx to files
        Invoke-Docker @("exec", $dockerRemote.Container, "/bin/sh", "-c", 'mkdir -p /tmp/agterm-logs && journalctl -o short-iso-precise --no-pager _SYSTEMD_USER_UNIT=agterm-server.service > /tmp/agterm-logs/agterm-server.journal; for d in /run/user/*/agterm-zmx-*; do cp -r $d/logs /tmp/agterm-logs/zmx-$(basename $d); done; true') | Out-Null
        Invoke-Docker @("cp", "$($dockerRemote.Container):/tmp/agterm-logs", (Join-Path $Shell.Dir "server-logs")) | Out-Null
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
function New-DockerSession([string]$State, [string]$Remote = $dockerRemoteName) {
    $created = Invoke-Ctl $State @("session", "new", "--remote", $Remote)
    if (-not $created.ok) { return [pscustomobject]@{ Failure = "session new --remote replied $($created | ConvertTo-Json -Compress)" } }
    $id = $created.result.id
    $node = Wait-Until { Get-Node $State $id } 30
    if (-not $node) { return [pscustomobject]@{ Failure = "session $id never showed in the tree" } }
    if ($node.remoteHost -ne $Remote) { return [pscustomobject]@{ Failure = "session $id reads remoteHost '$($node.remoteHost)'" } }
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

    # the window's tint is this PC's own: window list reports it, agterm-server never receives it (#847)
    $remoteWindow = (Get-DockerRemoteWindow $state).id
    $tinted = Invoke-Ctl $state @("window", "tint", $remoteWindow, "red", "--on", "name")
    if (-not $tinted.ok) { $failures += "window tint on the server window replied $($tinted | ConvertTo-Json -Compress)" }
    else {
        $w = Get-DockerRemoteWindow $state
        if ($w.tint -ne "red" -or "$($w.tintOn)" -ne "name") { $failures += "window list reads the tint as $($w | ConvertTo-Json -Compress -Depth 4)" }
        $served = Invoke-InContainer '$HOME/.local/bin/agtermctl window list --json'
        if ($served.Code -ne 0 -or ($served.Out | ConvertFrom-Json).result.windows[0].tint) { $failures += "agterm-server holds a window tint: $($served.Out)" }
        Invoke-Ctl $state @("window", "tint", $remoteWindow, "clear") | Out-Null
        Note "server window tint set and cleared on the PC"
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

    # a session kept open across the stop: with its host gone nothing reads its pane, so input is refused (upstream d1696328f)
    $held = New-DockerSession $state
    if ($held.Failure) { $failures += "before the stop: $($held.Failure)" }
    $stopped = Invoke-Docker @("stop", "-t", "15", $dockerRemote.Container)
    if ($stopped.Code -ne 0) { return $failures + @("docker stop failed: $($stopped.Out)") }
    $down = Wait-Until { $w = Get-DockerRemoteWindow $state; if ($w -and $w.remote.state -ne "connected") { $w } } 60
    if (-not $down) { $failures += "the remote still reads connected 60 s after the container stopped" }
    $remote = (Get-DockerRemoteWindow $state).remote
    Note "container stopped; remote reads $($remote.state)"
    if (-not $held.Failure) {
        $box = @{}
        $refused = Wait-Until { $box.Reply = Invoke-Ctl $state @("session", "type", "--target", $held.Id, "echo lost`r"); -not $box.Reply.ok } 60
        $typed = $box.Reply
        if (-not $refused) { $failures += "session type into a pane whose host stopped still answered ok" }
        elseif ($typed.error -notmatch "not connected") { $failures += "session type into a pane whose host stopped replied '$($typed.error)', not a not-connected refusal" }
        else { Note "input refused: $($typed.error)" }
        Save-Snapshot $Shell "docker-remote-input-refused"
    }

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
    if (-not $held.Failure) { Invoke-Ctl $state @("session", "close", "--target", $held.Id) | Out-Null }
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
    # a HUD's frame lets the pointer through (HTTRANSPARENT); a program overlay's takes it
    [AgtermWin32]::VisibleChildren($Window, "agterm-overlay") | ? { [long][AgtermWin32]::SendMessageW($_, 0x0084, [IntPtr]::Zero, [IntPtr]::Zero) -eq -1 } |
        Select-Object -First 1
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
# docker-ssh-remote (#380, #350): the container reached over ssh through the cookbook recipe windows-remote-hosts. A
# remotes.conf line running Windows OpenSSH, and one running a portable plink.exe, each with the recipe's {tty} and
# {cmd}, list and attach its session as docker-attach-remote does over docker exec (needs Docker with Linux
# containers, ssh.exe, and the network for plink.exe). An ssh destination no record names, a Host in the user's
# ssh config, does the same and opens the server's window.
$dockerSshName = "agterm-docker-ssh"
$dockerPlinkName = "agterm-docker-plink"
$dockerSshDestination = "agterm-docker-destination"
# the destination's Host block in the user's ssh config, between these lines, which the teardown removes
$sshConfigMarks = @("# agterm integration $dockerSshDestination begin", "# agterm integration $dockerSshDestination end")
# Add-SshBlock and Remove-SshBlock add and remove one marked block in the user's ssh config, byte for byte: the rest of the
# file is never rewritten (no encoding or newline change, no copy restored over it), and a config that did not exist
# before is gone again after. A block left by a run that died is removed at the next run's start.
$sshConfigFile = Join-Path $env:USERPROFILE ".ssh\config"
$sshConfigCreated = @{}
function Get-SshConfigHash { if (Test-Path $sshConfigFile) { (Get-FileHash $sshConfigFile -Algorithm SHA256).Hash } else { "(no file)" } }
function Remove-SshBlock([string[]]$Marks) {
    if (-not (Test-Path $sshConfigFile)) { return }
    $latin = [Text.Encoding]::GetEncoding(28591)
    $text = $latin.GetString([IO.File]::ReadAllBytes($sshConfigFile))
    $start = $text.IndexOf($Marks[0])
    if ($start -lt 0) { return }
    $end = $text.IndexOf($Marks[1], $start)
    if ($end -lt 0) { return }
    $end += $Marks[1].Length
    # the newline Add-SshBlock put before the block and the one after it go with it
    if ($start -ge 2 -and $text.Substring($start - 2, 2) -eq "`r`n") { $start -= 2 }
    if ($end + 2 -le $text.Length -and $text.Substring($end, 2) -eq "`r`n") { $end += 2 }
    $kept = $text.Remove($start, $end - $start)
    if ($kept.Length -eq 0 -and $sshConfigCreated[$Marks[0]] -ne $false) { Remove-Item -LiteralPath $sshConfigFile -Force; return }
    [IO.File]::WriteAllBytes($sshConfigFile, $latin.GetBytes($kept))
}
function Add-SshBlock([string[]]$Marks, [string[]]$Lines) {
    Remove-SshBlock $Marks
    New-Item -ItemType Directory -Force (Split-Path $sshConfigFile) | Out-Null
    $sshConfigCreated[$Marks[0]] = -not (Test-Path $sshConfigFile)
    $block = "`r`n" + ((@($Marks[0]) + $Lines + @($Marks[1])) -join "`r`n") + "`r`n"
    $stream = [IO.File]::Open($sshConfigFile, [IO.FileMode]::Append, [IO.FileAccess]::Write)
    try { $bytes = [Text.Encoding]::ASCII.GetBytes($block); $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Close() }
}
function Remove-SshDestination { Remove-SshBlock $sshConfigMarks }
function Add-SshDestination([string]$port, [string]$key, [string]$known) {
    Add-SshBlock $sshConfigMarks @("Host $dockerSshDestination", "    HostName 127.0.0.1", "    Port $port", "    User agterm",
        "    IdentityFile `"$key`"", "    IdentitiesOnly yes", "    BatchMode yes", "    StrictHostKeyChecking accept-new",
        "    UserKnownHostsFile `"$known`"")
}
# Start-DockerSshRemote starts the remote with its sshd published on loopback, authorizes a fresh key and adds
# `$dockerSshName` to remote.properties; $dockerSsh keeps the port, the key and its public line for the cases.
$dockerSsh = @{ Port = $null; Key = $null; Public = $null; Known = $null }
function Start-DockerSshRemote([string]$state) {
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
        $known = Join-Path $dir "ssh-known-hosts"
        $line = Format-Remote $dockerSshName ("ssh {tty} -p $port -i `"$key`" -o BatchMode=yes -o StrictHostKeyChecking=accept-new " +
            "-o `"UserKnownHostsFile=$known`" agterm@127.0.0.1 {cmd}")
        Add-Content (Join-Path $state "config\remotes.conf") $line
        Add-SshDestination $port $key $known
        $dockerSsh.Port = $port; $dockerSsh.Key = $key; $dockerSsh.Public = $public; $dockerSsh.Known = $known
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}
$shellPreparations["docker-ssh-remote"] = {
    param($state)
    Start-DockerSshRemote $state
    if ($dockerRemote.Failure) { return }
    try {
        $dir = Split-Path $state
        $escape = { param($path) $path -replace '\\', '\\' }
        $port = $dockerSsh.Port

        # plink takes no OpenSSH key, so the account gets a password; -hostkey pins the container's key under -batch
        $plink = Join-Path $dir "plink.exe"
        Invoke-WebRequest -UseBasicParsing "https://the.earth.li/~sgtatham/putty/latest/w64/plink.exe" -OutFile $plink
        $password = [guid]::NewGuid().ToString("N").Substring(0, 12)
        $set = Invoke-Docker @("exec", $dockerRemote.Container, "/bin/sh", "-c", "echo agterm:$password | chpasswd")
        if ($set.Code -ne 0) { throw "chpasswd failed: $($set.Out)" }
        $fingerprint = ((Invoke-Docker @("exec", $dockerRemote.Container, "ssh-keygen", "-lf", "/etc/ssh/ssh_host_ed25519_key.pub", "-E", "sha256")).Out -split " ")[1]
        if ($fingerprint -notmatch '^SHA256:') { throw "no host key fingerprint: $fingerprint" }
        Add-Content (Join-Path $state "config\remotes.conf") (Format-Remote $dockerPlinkName ("`"$plink`" -batch {tty} -P $port " +
            "-pw $password -hostkey $fingerprint agterm@127.0.0.1 {cmd}"))
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}
# Test-AttachOver attaches the server session through the remote `$Name`, types into it and reads the server's answer
# back, then closes the row; it returns the failures.
function Test-AttachOver($Shell, $Local, [string]$Name, [string]$Session, [string]$Label) {
    $state = $Shell.State
    Note "zmx attach over $Label"
    $attached = Invoke-Ctl $state @("zmx", "attach", $Name, $Session)
    if (-not $attached.ok) { return @("zmx attach $Name replied $($attached | ConvertTo-Json -Compress -Depth 5)") }
    $row = $attached.result.id
    $node = Wait-Until { Get-Node $state $row } 30
    if (-not $node) { return @("the row attached over $Label never showed in the tree") }
    $failures = @()
    if ($node.remoteHost -ne $Name) { $failures += "the row attached over $Label reads remoteHost '$($node.remoteHost)'" }
    $nonce = [guid]::NewGuid().ToString("N").Substring(0, 8)
    if (-not (Wait-SessionText $state $row $dockerPrompt)) { $failures += "no shell prompt in the row attached over ${Label}: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)" }
    else {
        Invoke-Ctl $state @("session", "type", "--target", $row, "echo $Label-$nonce-`$((6*7)) on-`$(hostname)`r") | Out-Null
        if (-not (Wait-SessionText $state $row "$Label-$nonce-42 on-agterm-remote")) {
            $failures += "the row attached over $Label did not run on the server: $((Invoke-Ctl $state @("session", "text", "--target", $row)).result.text)"
        }
        else { Note "typed and read back in the row attached over $Label" }
    }
    Save-Snapshot $Shell "$Label-attached-row" $Local
    Invoke-Ctl $state @("session", "close", "--target", $row) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $row) } 15)) { $failures += "the row attached over $Label did not close" }
    $failures
}

$shellCaseLimits["docker-ssh-remote"] = 480
$shellTeardowns["docker-ssh-remote"] = { param($Shell) Remove-SshDestination; Stop-DockerRemote $Shell }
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

    $failures += Test-AttachOver $Shell $local $dockerSshName $session "ssh"

    Note "listed and attached over plink"
    $plinked = Invoke-Ctl $state @("zmx", "tree", $dockerPlinkName)
    if (-not $plinked.ok -or -not @($plinked.result.remote.sessions | ? { $_.id -eq $session })) {
        $failures += "zmx tree $dockerPlinkName replied $($plinked | ConvertTo-Json -Compress -Depth 5)"
    }
    else { $failures += Test-AttachOver $Shell $local $dockerPlinkName $session "plink" }

    Note "an ssh destination with no record: listed, attached, and its server's window opened"
    $named = Invoke-Ctl $state @("zmx", "tree", $dockerSshDestination)
    if (-not $named.ok -or -not @($named.result.remote.sessions | ? { $_.id -eq $session })) {
        $failures += "zmx tree $dockerSshDestination replied $($named | ConvertTo-Json -Compress -Depth 5)"
    }
    else { $failures += Test-AttachOver $Shell $local $dockerSshDestination $session "destination" }
    if ((Get-Content (Join-Path $state "config\remotes.conf") -Raw).Contains($dockerSshDestination)) {
        $failures += "the destination was written to remotes.conf"
    }
    $opened = Invoke-Ctl $state @("window", "remote", "open", $dockerSshDestination)
    if (-not $opened.ok) { return $failures + "window remote open $dockerSshDestination replied $($opened | ConvertTo-Json -Compress)" }
    $connected = Wait-Until {
        $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $opened.result.id } | Select-Object -First 1
        if ($w.open -and $w.remote.state -eq "connected") { $w }
    } 90
    if (-not $connected) {
        $failures += "$dockerSshDestination did not connect: $((Invoke-Ctl $state @("window", "list")).result.windows | ConvertTo-Json -Compress -Depth 4)"
    }
    elseif ($connected.remote.host -ne $dockerSshDestination) { $failures += "the window reads host '$($connected.remote.host)'" }
    else {
        Note "the destination's server window connected"
        $server = Get-ServerShellWindow $Shell
        if ($server) { Save-Snapshot $Shell "destination-server-window" $server }
    }

    $failures
}

# A server window's tint is this PC's own (#847): the title bar's menu and the palette tint it as they tint a local
# window, it comes back when agterm-win restores the window, and agterm-server never holds it.
$shellPreparations["docker-remote-tint-ui"] = { param($state) Start-DockerRemote $state }
$shellCases["docker-remote-tint-ui"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $name = $dockerServerBackend.Name
    $open = Open-ServerWindow $Shell $name
    if ($open.Failure) { return @($open.Failure) }
    $id = (Get-RemoteWindow $Shell.State $name).id
    $failures = @(Invoke-WindowTintUi $Shell $open.Window $id)
    if (-not (Invoke-Ctl $Shell.State @("window", "tint", $id, "purple", "--on", "icon,name")).ok) { return $failures + @("window tint purple failed") }

    Note "restart with the server window restored"
    Stop-Shell $Shell
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{}
    try {
        if (-not $again.Ready) { return $failures + @("the restarted agterm-win never answered") }
        $window = Get-ServerShellWindow $again
        if (-not $window) { return $failures + @("the server window was not restored") }
        $restored = Wait-Until { $w = Get-RemoteWindow $again.State $name; if ($w.remote.state -eq "connected") { $w } } 60
        if (-not $restored) { $failures += "the restored server window did not connect: $((Get-RemoteWindow $again.State $name) | ConvertTo-Json -Compress -Depth 4)" }
        elseif ($restored.tint -ne "purple" -or (@($restored.tintOn) -join ",") -ne "icon,name") {
            $failures += "the restored server window lost its tint: $($restored | ConvertTo-Json -Compress -Depth 4)"
        }
        $served = Invoke-InContainer '$HOME/.local/bin/agtermctl window list --json'
        if ($served.Code -ne 0 -or ($served.Out | ConvertFrom-Json).result.windows[0].tint) { $failures += "agterm-server holds a window tint: $($served.Out)" }
        Save-Snapshot $again "server-window-tint-restored" $window
    } finally { Stop-Shell $again }
    $failures
}
# Get-SshLogins reads the container's sshd journal since `$Since` (VERBOSE): each login's connect and accept time by
# client port, and the most logins that were connected but not yet authenticated at once, which is how many signing
# requests a confirming agent (1Password, Secretive, Pageant with confirm) would see together (upstream #1299).
function Get-SshLogins([string]$Since) {
    $journal = (Invoke-Docker @("exec", $dockerRemote.Container, "journalctl", "-u", "ssh", "--since", $Since, "-o", "short-iso-precise", "--no-pager")).Out
    $logins = @{}
    foreach ($line in $journal -split "`n") {
        if ($line -notmatch '^(\S+)\s.*?(Connection from \S+ port (\d+)|Accepted publickey for \S+ from \S+ port (\d+))') { continue }
        $at = [DateTimeOffset]::Parse($Matches[1])
        if ($Matches[3]) { $logins[$Matches[3]] = @{ Start = $at; Auth = $null } }
        elseif ($logins.ContainsKey($Matches[4])) { $logins[$Matches[4]].Auth = $at }
    }
    $events = foreach ($l in $logins.Values) { if ($l.Auth) { @{ At = $l.Start; D = 1 }; @{ At = $l.Auth; D = -1 } } }
    $now = 0; $peak = 0
    foreach ($e in @($events | Sort-Object { $_.At }, { $_.D })) { $now += $e.D; if ($now -gt $peak) { $peak = $now } }
    $spans = @($logins.Values | ? { $_.Auth } | % { ($_.Auth - $_.Start).TotalMilliseconds })
    [pscustomobject]@{ Logins = $logins.Count; Authenticated = $spans.Count; PeakPreAuth = $peak
                       Journal = $journal }
}

# #864 (upstream #1299): a server window over Windows OpenSSH logs in one login at a time, on open and on Retry after
# every connection dropped, so a confirming agent never sees two signing requests together. The counts go to the notes.
$shellCaseLimits["docker-ssh-logins"] = 480
$shellTeardowns["docker-ssh-logins"] = { param($Shell) Remove-SshDestination; Stop-DockerRemote $Shell }
$shellPreparations["docker-ssh-logins"] = { param($state) Start-DockerSshRemote $state }
$shellCases["docker-ssh-logins"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $verbose = Invoke-InContainer "printf 'LogLevel VERBOSE\n' | sudo tee /etc/ssh/sshd_config.d/zz-verbose.conf >/dev/null && sudo systemctl restart ssh"
    if ($verbose.Code -ne 0) {
        $verbose = Invoke-Docker @("exec", $dockerRemote.Container, "/bin/sh", "-c", "printf 'LogLevel VERBOSE\n' > /etc/ssh/sshd_config.d/zz-verbose.conf && systemctl restart ssh")
        if ($verbose.Code -ne 0) { return @("could not set sshd LogLevel VERBOSE: $($verbose.Out)") }
    }
    foreach ($n in 1..4) {
        $made = Invoke-InContainer "`$HOME/.local/bin/agtermctl session new --workspace-name logins --create-workspace --name pane-$n --json"
        if ($made.Code -ne 0) { return @("session new pane-$n on the server replied: $($made.Out)") }
    }
    $failures = @()
    $report = @()
    $since = (Invoke-Docker @("exec", $dockerRemote.Container, "date", "+%Y-%m-%d %H:%M:%S.%N")).Out.Trim()
    $opened = Invoke-Ctl $state @("window", "remote", "open", $dockerSshName)
    if (-not $opened.ok) { return @("window remote open replied $($opened | ConvertTo-Json -Compress)") }
    $window = $opened.result.id
    $state1 = { ((Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $window } | Select-Object -First 1).remote.state }
    foreach ($round in @("open", "reconnect")) {
        if ($round -eq "reconnect") {
            # every login of the window dropped at once, as a network change or a sleep does, then Retry
            $since = (Invoke-Docker @("exec", $dockerRemote.Container, "date", "+%Y-%m-%d %H:%M:%S.%N")).Out.Trim()
            Invoke-Docker @("exec", $dockerRemote.Container, "pkill", "-f", "sshd: agterm") | Out-Null
            Wait-Until { (& $state1) -ne "connected" } 30 | Out-Null
            Note "after the drop the window reads '$(& $state1)'"
            Start-Sleep 3
            $retry = Invoke-Ctl $state @("window", "remote", "reconnect", $window)
            Note "window remote reconnect replied $($retry | ConvertTo-Json -Compress)"
        }
        if (-not (Wait-Until { (& $state1) -eq "connected" } 90)) { $failures += "the server window did not connect on $round (state '$(& $state1)')"; continue }
        # the panes attach after the catalog; let every stream of the window log in
        Start-Sleep 15
        $server = Get-ServerShellWindow $Shell
        if ($server) { Save-Snapshot $Shell "logins-$round" $server }
        $logins = Get-SshLogins $since
        $line = "${round}: $($logins.Logins) ssh logins, $($logins.Authenticated) authenticated, at most $($logins.PeakPreAuth) authenticating at once"
        Note $line
        $report += $line
        Set-Content (Join-Path (Split-Path $state) "ssh-journal-$round.txt") $logins.Journal
        if ($logins.PeakPreAuth -gt 1) { $failures += "$round started $($logins.PeakPreAuth) logins at once; a confirming agent would see them together (#864)" }
    }
    Set-Content (Join-Path (Split-Path $state) "ssh-logins.txt") $report
    $failures
}

# Measure-ServerOpen opens remote `$Name`'s window over the server's t-* sessions and times it: to connected, to every
# pane at its prompt, and to every pane printing the same load at once. A measurement for #864; it fails only on no answer.
$loadSessions = 8
$loadBytes = 6MB
function Measure-ServerOpen($Shell, [string]$Name) {
    $state = $Shell.State
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $opened = Invoke-Ctl $state @("window", "remote", "open", $Name)
    if (-not $opened.ok) { return @("window remote open $Name replied $($opened | ConvertTo-Json -Compress)") }
    $window = $opened.result.id
    if (-not (Wait-Until { ((Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $window }).remote.state -eq "connected" } 90)) {
        return @("$Name did not connect")
    }
    $connected = $clock.Elapsed.TotalSeconds
    $tree = Invoke-Ctl $state @("tree", "--window", $window)
    $ids = @($tree.result.tree.workspaces | % { $_.sessions } | ? { $_.name -like "t-*" -and $_.remoteHost -eq $Name } | % { $_.id })
    if ($ids.Count -lt $loadSessions) { return @("$Name lists $($ids.Count) t-* sessions") }
    foreach ($id in $ids) { Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null }
    $ready = Wait-Until {
        $all = $true
        foreach ($id in $ids) { if ((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -notmatch $dockerPrompt) { $all = $false; break } }
        if ($all) { $true }
    } 120
    if (-not $ready) { foreach ($id in $ids) { Note "$id`: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)" } }
    # load: every session's pane prints the same output at once, each over its own ssh/exec stream; the time to the
    # last marker is the window's throughput with that many connections busy
    $load = [Diagnostics.Stopwatch]::StartNew()
    foreach ($id in $ids) {
        Invoke-Ctl $state @("session", "type", "--target", $id, "head -c $loadBytes /dev/urandom | base64 -w 200; echo load-`$((40+2))-done`r") | Out-Null
    }
    $loaded = Wait-Until {
        $all = $true
        foreach ($id in $ids) { if ((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -notmatch "load-42-done") { $all = $false; break } }
        if ($all) { $true }
    } 200
    $mb = [math]::Round($ids.Count * $loadBytes * 4 / 3 / 1MB, 1)
    $loadLine = "$($ids.Count) panes printed $mb MB in $([math]::Round($load.Elapsed.TotalSeconds, 1)) s$(if (-not $loaded) { ' (not all)' })"
    $line = "${Name}: $loadLine; connected in $([math]::Round($connected, 1)) s; $($ids.Count) sessions' panes at their prompt in $([math]::Round($clock.Elapsed.TotalSeconds, 1)) s$(if (-not $ready) { ' (not all)' })"
    Note $line
    Add-Content (Join-Path (Split-Path $state) "open-timing.txt") $line
    # the next name for this server opens a window of its own only once this one is gone (docker-server-two-names)
    Invoke-Ctl $state @("window", "close", $window) | Out-Null
    Wait-Until { -not ((Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $window -and $_.open }) } 15 | Out-Null
    @()
}
$shellCaseLimits["docker-open-timing"] = 600
$shellTeardowns["docker-open-timing"] = { param($Shell) Remove-SshDestination; Stop-DockerRemote $Shell }
$shellPreparations["docker-open-timing"] = { param($state) Start-DockerSshRemote $state }
$shellCases["docker-open-timing"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    # docker exec first, a transport with no login to confirm; then Windows OpenSSH
    foreach ($n in 1..$loadSessions) {
        $made = Invoke-InContainer "`$HOME/.local/bin/agtermctl session new --workspace-name timing --create-workspace --name t-$n --json"
        if ($made.Code -ne 0) { return @("session new t-$n on the server replied: $($made.Out)") }
    }
    $failures = @(Measure-ServerOpen $Shell $dockerRemoteName)
    $failures + @(Measure-ServerOpen $Shell $dockerSshName)
}

# docker-server-two-names: agterm-docker (docker exec) and agterm-docker-ssh (ssh) are two names for one agterm-server. The second
# name's window is refused, as a Mac refuses it: `window remote open` answers with the first window's id, no window of
# the second name stays open or is kept, and the first window keeps its connection (before this, the second window's
# subscription took over and the first answered "no connection").
$shellPreparations["docker-server-two-names"] = { param($state) Start-DockerSshRemote $state }
$shellCaseLimits["docker-server-two-names"] = 300
$shellTeardowns["docker-server-two-names"] = { param($Shell) Remove-SshDestination; Stop-DockerRemote $Shell }
$shellCases["docker-server-two-names"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $windows = { (Invoke-Ctl $state @("window", "list")).result.windows }
    Note "the first name's window"
    $first = Invoke-Ctl $state @("window", "remote", "open", $dockerRemoteName)
    if (-not $first.ok) { return @("window remote open $dockerRemoteName replied $($first | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { (& $windows | ? { $_.id -eq $first.result.id }).remote.state -eq "connected" } 90)) { return @("$dockerRemoteName did not connect") }
    $failures = @()

    Note "the second name for the same server"
    $second = Invoke-Ctl $state @("window", "remote", "open", $dockerSshName)
    if (-not $second.ok) { return @("window remote open $dockerSshName replied $($second | ConvertTo-Json -Compress)") }
    if ($second.result.id -ne $first.result.id) { $failures += "window remote open $dockerSshName answered $($second.result.id), not the first window $($first.result.id)" }
    $gone = Wait-Until { -not (& $windows | ? { $_.remote.host -eq $dockerSshName -and $_.open }) } 15
    if (-not $gone) { $failures += "a window of $dockerSshName is still open: $(& $windows | ? { $_.remote.host -eq $dockerSshName } | ConvertTo-Json -Compress -Depth 5)" }
    $book = Get-Content (Join-Path $state "windows.json") -Raw -ErrorAction SilentlyContinue
    if ($book -and $book.Contains("`"$dockerSshName`"")) { $failures += "windows.json keeps the refused $dockerSshName window" }

    Note "the first window still has its connection"
    Start-Sleep -Seconds 3
    $state1 = (& $windows | ? { $_.id -eq $first.result.id }).remote.state
    if ($state1 -ne "connected") { $failures += "the first window reads $state1 after the second name was refused" }
    $made = New-DockerSession $state $dockerRemoteName
    if ($made.Failure) { $failures += "a session through the first window: $($made.Failure)" }

    Note "once the first window closes, the second name opens its own"
    Invoke-Ctl $state @("window", "close", $first.result.id) | Out-Null
    Wait-Until { -not (& $windows | ? { $_.id -eq $first.result.id -and $_.open }) } 15 | Out-Null
    $third = Invoke-Ctl $state @("window", "remote", "open", $dockerSshName)
    if (-not $third.ok -or $third.result.id -eq $first.result.id) { $failures += "with the first window closed, window remote open $dockerSshName replied $($third | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { (& $windows | ? { $_.id -eq $third.result.id }).remote.state -eq "connected" } 90)) { $failures += "$dockerSshName did not connect once the first window was closed" }
    $failures
}

# docker-restart-lead (#851): agterm-win killed and started again leads its server panes again. Over docker exec the killed
# PC's attach stays in the container holding the lead, so each pane takes it back with the attach nonce the window saved;
# over ssh that attach is gone. A pane another client claimed and typed into meanwhile stays that client's.
$shellPreparations["docker-restart-lead"] = { param($state) Start-DockerSshRemote $state }
$shellLaunches["docker-restart-lead"] = @{ Minimized = $true }
$shellCaseLimits["docker-restart-lead"] = 480
$shellTeardowns["docker-restart-lead"] = { param($Shell) Remove-SshDestination; Stop-DockerRemote $Shell }
$shellCases["docker-restart-lead"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    # one transport at a time: a second name for an open server's window is refused (docker-server-two-names)
    $failures = @(Test-RestartLead $Shell $dockerRemoteName -Claimed)
    $next = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ Minimized = $true }
    if (-not $next.Ready) { Stop-Shell $next; return $failures + @("the app did not answer for the $dockerSshName pass") }
    $failures + @(Test-RestartLead $next $dockerSshName)
}

# Test-RestartLead opens $Remote's window alone, kills agterm-win once its panes lead, starts it again and checks the
# panes lead again; with -Claimed another client takes one pane meanwhile, and that pane stays its. It ends with the
# window closed and the app stopped, so the next transport's pass restores no window of this one.
function Test-RestartLead($Shell, [string]$Remote, [switch]$Claimed) {
    $state = $Shell.State
    $lead = { param($id) ((Get-Node $state $id).surfaces | ? { $_.kind -eq "left" }).lead }
    $connected = { $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.remote.host -eq $Remote }; if ($w.remote.state -eq "connected") { $w } }
    Note "${Remote}: its window alone"
    $opened = Invoke-Ctl $state @("window", "remote", "open", $Remote)
    if (-not $opened.ok) { return @("window remote open $Remote replied $($opened | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until $connected 60)) { return @("$Remote did not connect") }
    $sessions = [ordered]@{}
    foreach ($name in @("mine") + @(if ($Claimed) { "used" })) {
        $made = New-DockerSession $state $Remote
        if ($made.Failure) { return @("$Remote $name session: $($made.Failure)") }
        $sessions[$name] = $made.Id
    }
    foreach ($name in $sessions.Keys) {
        if (-not (Wait-Until { (& $lead $sessions[$name]) -eq "leader" } 15)) { return @("$Remote $name pane never led: $(& $lead $sessions[$name])") }
    }
    if ($Claimed) {
        $daemon = @((Get-ServerZmxTree).sessions | ? { $_.id -eq $sessions["used"] } | % { $_.panes } | % { $_.daemon } | ? { $_ })[0]
        $endpoint = (Get-ServerZmxTree).endpoint
        if (-not $daemon) { return @("the server's zmx tree does not list the used session") }
    }

    Note "${Remote}: kill agterm-win as soon as every pane leads"
    Stop-Shell $Shell
    Note "${Remote}: attaches left in the container: $((Invoke-InContainer 'pgrep -fc zmx.attach.agterm').Out)"

    if ($Claimed) {
        Note "another client claims the used pane and types into it, and stays"
        $nonce = [guid]::NewGuid().ToString("N").Substring(0, 8)
        $other = "(printf 'echo other-$nonce\r'; sleep 900) | ZMX_DIR=$($endpoint.socketDirectory) ZMX_MANAGED=other$nonce ZMX_MANAGED_CLAIM=1 " +
            "script -qfec '$($endpoint.executable) attach $daemon /bin/false' /dev/null"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($other))
        Invoke-InContainer "echo $encoded | base64 -d > /tmp/other.sh && (setsid sh /tmp/other.sh >/dev/null 2>&1 &)" | Out-Null
        if (-not (Wait-Until { (Invoke-InContainer "$($endpoint.executable) screen $daemon" @{ ZMX_DIR = $endpoint.socketDirectory }).Out -match "(?m)^other-$nonce" } 20)) {
            return @("the other client's typing never reached the used pane")
        }
    }

    $failures = @()
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ Minimized = $true }
    try {
        if (-not $again.Ready) { return @("the relaunched app did not answer") }
        $window = Wait-Until $connected 60
        if (-not $window) { return @("the relaunch did not restore and connect the $Remote window") }
        $id = $sessions["mine"]
        if (-not (Wait-Until { (& $lead $id) -eq "leader" } 20)) { $failures += "after the relaunch the $Remote pane reads lead '$(& $lead $id)'" }
        else {
            $typed = Invoke-Ctl $state @("session", "type", "--target", $id, "echo back-`$((6*7))`r")
            if (-not $typed.ok) { $failures += "typing into the $Remote pane after the relaunch replied $($typed | ConvertTo-Json -Compress)" }
            elseif (-not (Wait-SessionText $state $id "back-42")) { $failures += "the $Remote pane did not read back what was typed after the relaunch" }
            else { Note "${Remote}: the pane leads and takes typing after the relaunch" }
        }
        if ($Claimed) {
            $used = $sessions["used"]
            if (-not (Wait-Until { (& $lead $used) -eq "follower" } 20)) { $failures += "the pane the other client used reads lead '$(& $lead $used)'" }
            else {
                $typed = Invoke-Ctl $state @("session", "type", "--target", $used, "x")
                if ($typed.ok) { $failures += "typing into the pane the other client leads went through" } else { Note "the pane the other client used stays its" }
            }
        }
        Save-Snapshot $again "restart-lead-$Remote"
        Invoke-Ctl $state @("window", "close", $window.id) | Out-Null
        if (-not (Wait-Until { $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $window.id }; -not $w.open } 15)) {
            $failures += "the $Remote window stayed open after window close"
        }
    } finally {
        Stop-Shell $again
    }
    $failures
}

# docker-server-new-session: a Linux server's Session ▸ New Session lists its bash, zsh and fish, the account's bash as
# the default; Zsh starts a zsh there, and Edit Profiles… creates the server's profiles.properties and opens it in nano.
# The shells are installed and the server restarted before the window opens, since the server reads /etc/shells at start.
$shellPreparations["docker-server-new-session"] = {
    param($state)
    Start-DockerRemote $state
    if ($dockerRemote.Failure) { return }
    $shells = Invoke-Docker @("exec", $dockerRemote.Container, "/bin/sh", "-c",
        "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends zsh fish nano >/dev/null")
    if ($shells.Code -ne 0) { $dockerRemote.Failure = "preparation: installing zsh, fish and nano exited $($shells.Code): $($shells.Out)"; return }
    $restart = Invoke-InContainer "systemctl --user restart agterm-server"
    if ($restart.Code -ne 0) { $dockerRemote.Failure = "preparation: restarting agterm-server exited $($restart.Code): $($restart.Out)" }
}
$shellCaseLimits["docker-server-new-session"] = 480
$shellTeardowns["docker-server-new-session"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-new-session"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $dockerRemoteName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $remote = (Get-RemoteWindow $state $dockerRemoteName).id
    Invoke-Ctl $state @("window", "resize", $remote, "--width", "1000", "--height", "560") | Out-Null
    $sessions = { @((Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.workspaces | % { $_.sessions } | ? { $_ }) }
    $failures = @()

    function Open-NewSession {
        $sidebarPts = (Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.sidebarWidth
        $bar = Get-Bar $window $(if ($sidebarPts) { $sidebarPts } else { 220 })
        Send-Click $window (Get-Centre $bar "session") $bar.MenuMiddle
        $file = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
        if (-not $file) { return $null }
        Open-Submenu $Shell $file "New Session"
    }

    Note "Session > New Session lists the server's bash, zsh and fish"
    $menu = Wait-Until { $m = Open-NewSession; if ($m -and ([AgtermWin32]::MenuTitles($m) -contains "Default Profile")) { $m } elseif ($m) { Send-Escape $m; Send-Escape $m; $null } } 30
    if (-not $menu) { return @("the server window's Session > New Session never listed the server's profiles") }
    $titles = @([AgtermWin32]::MenuTitles($menu) | ? { $_ })
    Save-ScreenSnapshot $Shell "docker-server-new-session-menu"
    if (($titles[0..2] -join ",") -ne "Bash,Zsh,Fish") { $failures += "New Session lists '$($titles -join ', ')', not Bash, Zsh, Fish first" }
    if ($titles[-1] -ne "Edit Profiles…") { $failures += "New Session ends with '$($titles[-1])', not Edit Profiles…" }
    $default = Open-Submenu $Shell $menu "Default Profile"
    if ($default) { Start-Sleep -Milliseconds 300; Save-ScreenSnapshot $Shell "docker-server-default-profile" }
    Send-Escape $menu; Send-Escape $menu; Send-Escape $menu

    Note "Zsh starts a zsh on the server"
    # the menus the three escapes close take a moment to go, and a click on Session before then opens nothing
    $menu = Wait-Until { Open-NewSession } 15
    if (-not $menu) { return $failures + "Session > New Session did not open again" }
    $before = @(& $sessions | % { $_.id })
    if (-not (Choose-MenuItem $Shell $menu "Zsh")) { return $failures + "New Session has no Zsh" }
    $zsh = Wait-Until { & $sessions | ? { $before -notcontains $_.id } | Select-Object -First 1 } 30
    if (-not $zsh) { return $failures + "picking Zsh started no session" }
    if (-not (Wait-SessionText $state $zsh.id '\S')) { $failures += "the Zsh session shows nothing" }
    Invoke-Ctl $state @("session", "type", "--target", $zsh.id, ('echo shell=$ZSH_NAME' + "`r")) | Out-Null
    if (-not (Wait-SessionText $state $zsh.id 'shell=zsh')) {
        $failures += "the Zsh session runs no zsh: $((Invoke-Ctl $state @("session", "text", "--target", $zsh.id)).result.text)"
    }

    Note "Edit Profiles… opens the server's profiles.properties in nano"
    $menu = Open-NewSession
    if (-not $menu) { return $failures + "Session > New Session did not open a third time" }
    if (-not (Choose-MenuItem $Shell $menu "Edit Profiles…")) { return $failures + "New Session has no Edit Profiles…" }
    $editor = Wait-Until { & $sessions | ? { $_.name -eq "profiles.properties" } | Select-Object -First 1 } 30
    if (-not $editor) { return $failures + "Edit Profiles… started no profiles.properties session on the server" }
    if (-not (Wait-SessionText $state $editor.id "this agterm-server's launch profiles")) {
        $failures += "the editor session shows: $((Invoke-Ctl $state @("session", "text", "--target", $editor.id)).result.text)"
    }
    Save-Snapshot $Shell "docker-server-edit-profiles" $window
    $failures
}
