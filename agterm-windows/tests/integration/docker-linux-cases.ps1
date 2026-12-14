# A headless agterm-linux host (linux-desktop\Dockerfile) as a remotes.conf remote reached by docker exec (#396).
# Linux's agtermctl has no `server` commands, so agterm-win's own agtermctl drives server probe/start here.
#   docker-linux-probe     server probe/start: installed and stopped, then running with and without Live sessions
#   docker-linux-terminal  with Live sessions the server window connects with no dialog and installs no agterm-server
#   docker-linux-server-start  cases 4-5: --start-server starts an installed agterm-server, and a terminal started
#                          beside it wins the probe while the server keeps running on its own state
#   docker-linux-server-other  case 6: an installed agterm-server of another version is started as it is
#   docker-linux-server-plain  case 4 on the plain variant: the same image with no systemd as pid 1 (docker --init),
#                          where the installer starts agterm-server as a detached process
# Dot-sourced by shell-cases.ps1 after docker-remote-cases.ps1, whose helpers it uses.

$linuxRemoteName = "agterm-linux"
$linuxRemoteImage = "agterm-linux-desktop:gate"
# Runtime: the exec environment, the user manager's runtime directory on the systemd variant and none on the plain one,
# where no session manager makes it
$linuxRemote = [pscustomobject]@{ Container = $null; Failure = $null; Runtime = @() }

function Invoke-InLinuxBox([string]$Line) {
    Invoke-Docker (@("exec", "-u", "agterm", "-w", "/home/agterm") + $linuxRemote.Runtime + @($linuxRemote.Container, "/bin/sh", "-c", $Line))
}

function Start-LinuxRemote([string]$state, [bool]$Terminal, [string]$ServerVersion, [switch]$Plain) {
    try {
        $dir = Split-Path $state
        $tty = Join-Path $dir "docker-tty.exe"
        $csc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
        $compiled = (& $csc /nologo /out:$tty (Join-Path $PSScriptRoot "docker-remote\DockerTty.cs") 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE) { throw "csc DockerTty.cs exited ${LASTEXITCODE}: $compiled" }

        $context = Join-Path $PSScriptRoot "linux-desktop"
        $config = Join-Path $dir "docker-config"
        New-Item -ItemType Directory -Force $config | Out-Null
        $built = Invoke-Docker @("build", "-q", "-t", $linuxRemoteImage, $context) @{ DOCKER_CONFIG = $config }
        if ($built.Code -ne 0) { throw "docker build failed: $($built.Out)" }

        $linuxRemote.Container = "agterm-linux-test-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $common = @("run", "-d", "--name", $linuxRemote.Container, "--hostname", "agterm-linux", "--label", "agterm-remote-test")
        if ($Plain) {
            $linuxRemote.Runtime = @()
            $run = Invoke-Docker ($common + @("--init", $linuxRemoteImage, "sleep", "infinity"))
        } else {
            $linuxRemote.Runtime = @("-e", "XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid")
            $run = Invoke-Docker ($common + @("--privileged", "--cgroupns=private", "--tmpfs", "/run", "--tmpfs", "/run/lock", $linuxRemoteImage))
        }
        if ($run.Code -ne 0) { $linuxRemote.Container = $null; throw "docker run failed: $($run.Out)" }
        if (-not $Plain) {
            $booted = Wait-Until {
                $s = (Invoke-Docker @("exec", $linuxRemote.Container, "systemctl", "is-system-running")).Out
                ($s -eq "running" -or $s -eq "degraded") -and (Invoke-InLinuxBox "test -S /run/user/$dockerRemoteUid/systemd/private").Code -eq 0
            } 60
            if (-not $booted) { throw "the container's systemd and user manager did not come up within 60 s" }
        }

        if ($Terminal) {
            $live = Invoke-InLinuxBox "/usr/local/bin/linux-desktop.sh live on"
            if ($live.Code -ne 0) { throw "linux-desktop.sh live on exited $($live.Code): $($live.Out)" }
            Note "agterm-linux up with Live sessions"
        }

        $stateConfig = Join-Path $state "config"
        New-Item -ItemType Directory -Force $stateConfig | Out-Null
        $line = Format-Remote $linuxRemoteName ("`"$tty`" exec -i -u agterm -w /home/agterm " +
            "$($linuxRemote.Runtime -join ' ') $($linuxRemote.Container)")
        [IO.File]::WriteAllText((Join-Path $stateConfig "remotes.conf"), "# seeded by the docker-linux-terminal case`n$line`n")

        # $ServerVersion installs agterm-server and stops it: "" the shipped release, any other value the release
        # answering `agterm-server --version` with it
        if ($PSBoundParameters.ContainsKey("ServerVersion")) {
            $install = Invoke-Server $state (@("install", $linuxRemoteName, "--if-different", "replace") + (ServerFrom))
            Set-Content (Join-Path $dir "server-install.txt") $install.Out
            if ($install.Code -ne 0 -and $install.Code -ne 3) { throw "agtermctl server install exited $($install.Code): $($install.Out)" }
            # the plain variant's server is a detached process: stop it by its executable, as the installer does
            $stopLine = if ($Plain) {
                'lib=$HOME/.local/lib/agterm-server; for e in /proc/[0-9]*/exe; do case "$(readlink $e)" in $lib/agterm-server*) p=${e#/proc/}; kill ${p%/exe};; esac; done; ' +
                'for i in $(seq 50); do $lib/agtermctl version >/dev/null 2>&1 || exit 0; sleep 0.2; done; exit 1'
            } else { "systemctl --user stop agterm-server" }
            $stop = Invoke-InLinuxBox $stopLine
            if ($stop.Code -ne 0) { throw "stopping agterm-server exited $($stop.Code): $($stop.Out)" }
            if ($ServerVersion) {
                $script = "#!/bin/sh`nif [ `"`$1`" = --version ]; then echo $ServerVersion; exit 0; fi`nexec `"`$0.real`" `"`$@`"`n"
                $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script))
                $fake = Invoke-InLinuxBox ('bin=$HOME/.local/lib/agterm-server/agterm-server && mv $bin $bin.real && echo ' + $encoded + ' | base64 -d > $bin && chmod +x $bin')
                if ($fake.Code -ne 0) { throw "could not fake the installed server version: $($fake.Out)" }
            }
            Note "agterm-server installed and stopped$(if ($ServerVersion) { ", answering --version with $ServerVersion" })"
        }
    } catch {
        $linuxRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}

function Stop-LinuxRemote($Shell) {
    if ($linuxRemote.Container) {
        Invoke-InLinuxBox "tail -n 200 ~/.cache/linux-desktop/agterm-linux.log" | % { Set-Content (Join-Path $Shell.Dir "agterm-linux.log") $_.Out }
        Invoke-Docker @("rm", "-f", $linuxRemote.Container) | Out-Null
    }
    Invoke-Docker @("rmi", $linuxRemoteImage) | Out-Null
}

$shellPreparations["docker-linux-terminal"] = { param($state) Start-LinuxRemote $state $true }
$shellCaseLimits["docker-linux-terminal"] = 480
$shellTeardowns["docker-linux-terminal"] = { param($Shell) Stop-LinuxRemote $Shell }
$shellPreparations["docker-linux-probe"] = { param($state) Start-LinuxRemote $state $false }
$shellCaseLimits["docker-linux-probe"] = 480
$shellTeardowns["docker-linux-probe"] = { param($Shell) Stop-LinuxRemote $Shell }
$shellPreparations["docker-linux-server-start"] = { param($state) Start-LinuxRemote $state $false "" }
$shellCaseLimits["docker-linux-server-start"] = 600
$shellTeardowns["docker-linux-server-start"] = { param($Shell) Stop-LinuxRemote $Shell }
$shellPreparations["docker-linux-server-plain"] = { param($state) Start-LinuxRemote $state $false "" -Plain }
$shellCaseLimits["docker-linux-server-plain"] = 480
$shellTeardowns["docker-linux-server-plain"] = { param($Shell) Stop-LinuxRemote $Shell }
$shellPreparations["docker-linux-server-other"] = { param($state) Start-LinuxRemote $state $false "0.0.1" }
$shellCaseLimits["docker-linux-server-other"] = 600
$shellTeardowns["docker-linux-server-other"] = { param($Shell) Stop-LinuxRemote $Shell }

# Invoke-Server runs agtermctl server ARGS against the case's remotes.conf, returning its exit code and output.
# ServerFrom is `--from <tarball>` for a build whose agterm-server has no release (a windows.yml run's own, which gate.ps1
# downloads into AGTERM_WIN_SERVER_LINUX), and nothing for a release, whose server install downloads it
function ServerFrom {
    if (-not $env:AGTERM_WIN_SERVER_LINUX) { return @() }
    $tarball = @(Get-ChildItem $env:AGTERM_WIN_SERVER_LINUX -Recurse -Filter "agterm-server-*-linux-x86_64.tar.gz")
    if ($tarball.Count -ne 1) { throw "expected one x86_64 agterm-server tarball under $env:AGTERM_WIN_SERVER_LINUX, found $($tarball.Count)" }
    @("--from", $tarball[0].FullName)
}

function Invoke-Server([string]$State, [string[]]$Arguments) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    try { $out = (& $ctl server @Arguments 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE } finally { Remove-Item Env:AGTERM_STATE_DIR }
    [pscustomobject]@{ Code = $code; Out = $out }
}

function Get-LinuxProbe([string]$State) {
    $probe = Invoke-Server $State @("probe", $linuxRemoteName, "--json")
    try { $probe.Out | ConvertFrom-Json } catch { [pscustomobject]@{ Raw = $probe.Out } }
}

$shellCases["docker-linux-probe"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $failures = @()

    $probe = Get-LinuxProbe $state
    if ($probe.action.step -ne "start-server-or-wait" -or -not $probe.terminalInstalled) { $failures += "stopped: probe reads $($probe | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "stopped: start-server-or-wait" }
    $start = Invoke-Server $state @("start", $linuxRemoteName)
    if ($start.Code -ne 5 -or $start.Out -notmatch "--start-server" -or $start.Out -notmatch "--wait-terminal") { $failures += "stopped: start exited $($start.Code): $($start.Out)" }
    $start = Invoke-Server $state @("start", $linuxRemoteName, "--start-server")
    if ($start.Code -ne 1 -or $start.Out -notmatch "server install") { $failures += "stopped: start --start-server exited $($start.Code): $($start.Out)" }
    Invoke-Docker (@("exec", "-d", "-u", "agterm") + $linuxRemote.Runtime + @($linuxRemote.Container,
        "/bin/sh", "-c", "sleep 10; /usr/local/bin/linux-desktop.sh live on")) | Out-Null
    $start = Invoke-Server $state @("start", $linuxRemoteName, "--wait-terminal", "120")
    if ($start.Code -ne 0) { $failures += "stopped: start --wait-terminal 120 exited $($start.Code): $($start.Out)" }
    else { Note "waited for agterm-linux: $($start.Out)" }

    $live = Wait-Until { $p = Get-LinuxProbe $state; if ($p.running.kind -eq "terminal") { $p } } 60
    if (-not $live -or $live.action.step -ne "attach") { $failures += "Live sessions: probe reads $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "Live sessions: running terminal, attach" }
    $start = Invoke-Server $state @("start", $linuxRemoteName)
    if ($start.Code -ne 0) { $failures += "Live sessions: start exited $($start.Code): $($start.Out)" }

    $off = Invoke-InLinuxBox "/usr/local/bin/linux-desktop.sh live off"
    if ($off.Code -ne 0) { $failures += "linux-desktop.sh live off exited $($off.Code): $($off.Out)" }
    # agterm-linux advertises macCatalog with or without Live sessions (live: false), so the probe still reads a
    # running terminal; Live is checked later, when a remote session is created.
    $probe = Wait-Until { $p = Get-LinuxProbe $state; if ($p.running.kind -eq "terminal") { $p } } 60
    if (-not $probe -or $probe.action.step -ne "attach") { $failures += "no Live sessions: probe reads $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "no Live sessions: running terminal, attach" }
    $start = Invoke-Server $state @("start", $linuxRemoteName)
    if ($start.Code -ne 0) { $failures += "no Live sessions: start exited $($start.Code): $($start.Out)" }

    if ((Invoke-InLinuxBox "test -e `$HOME/.local/lib/agterm-server/agterm-server").Code -eq 0) { $failures += "an agterm-server got installed" }
    $failures
}

$shellCases["docker-linux-terminal"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $failures = @()

    $opened = Invoke-Ctl $state @("window", "remote", "open", $linuxRemoteName)
    if (-not $opened.ok) { return @("window remote open replied $($opened | ConvertTo-Json -Compress)") }
    $connected = Wait-Until {
        $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $opened.result.id } | Select-Object -First 1
        if ($w.open -and $w.remote.state -eq "connected") { $w }
    } 90
    if (-not $connected) {
        return @("$linuxRemoteName did not connect: $((Invoke-Ctl $state @("window", "list")).result.windows | ConvertTo-Json -Compress -Depth 4)")
    }
    Note "connected"
    if (-not $connected.remote.originWindow -or $connected.remote.host -ne $linuxRemoteName) {
        $failures += "the window does not mirror an origin window: $($connected | ConvertTo-Json -Compress -Depth 4)"
    }
    $again = Invoke-Ctl $state @("window", "remote", "open", $linuxRemoteName, "--origin-window", $connected.remote.originWindow.Substring(0, 8))
    if ($again.result.id -ne $opened.result.id) { $failures += "opening the same origin window again replied $($again | ConvertTo-Json -Compress)" }
    $server = Get-ServerShellWindow $Shell
    if ($server) { Save-Snapshot $Shell "linux-terminal-window" $server }

    $linuxIds = { param($json) @(([regex]::Matches($json, '"id"\s*:\s*"([0-9A-Fa-f-]{36})"')) | % { $_.Groups[1].Value }) }
    $before = & $linuxIds (Invoke-InLinuxBox "agtermctl tree --json").Out
    $local = ((Invoke-Ctl $state @("window", "list")).result.windows | ? { -not $_.remote } | Select-Object -First 1).id
    # session new --remote waits for the new session's pane in agterm-linux's zmx tree, and agterm-linux starts no pane
    # for a --no-select session until it is shown there, so the case selects it on the host, as a user there would
    $info = New-Object Diagnostics.ProcessStartInfo $ctl
    $info.Arguments = (@("session", "new", "--remote", $linuxRemoteName, "--origin-window", $connected.remote.originWindow, "--window", $local, "--json") | % { '"' + $_ + '"' }) -join " "
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.CreateNoWindow = $true
    $info.EnvironmentVariables["AGTERM_STATE_DIR"] = $state
    $creating = [Diagnostics.Process]::Start($info)
    $replyText = $creating.StandardOutput.ReadToEndAsync()
    # a new workspace's id is listed too; selecting it is refused, so every new id is tried
    $hostNew = Wait-Until { $n = @(& $linuxIds (Invoke-InLinuxBox "agtermctl tree --json").Out | ? { $before -notcontains $_ }); if ($n.Count) { ,$n } } 15
    foreach ($new in @($hostNew)) { if ((Invoke-InLinuxBox "agtermctl session select --target $new").Code -eq 0) { Note "selected $new on agterm-linux" } }
    if (-not $creating.WaitForExit(40000)) { $creating.Kill(); return $failures + "session new --remote did not answer in 40 s" }
    try { $created = $replyText.Result | ConvertFrom-Json } catch { $created = [pscustomobject]@{ ok = $false; error = $replyText.Result } }
    if (-not $created.ok) { return $failures + "session new --remote replied $($created | ConvertTo-Json -Compress)" }
    $id = $created.result.id
    $nonce = [guid]::NewGuid().ToString("N").Substring(0, 8)
    $typedBack = Wait-Until {
        Invoke-Ctl $state @("session", "type", "--target", $id, "echo linux-$nonce-`$((6*7)) on-`$(hostname)`r") | Out-Null
        Wait-SessionText $state $id "linux-$nonce-42 on-agterm-linux" 5
    } 60
    if (-not $typedBack) { $failures += "typing into the agterm-linux session did not read back: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)" }
    else { Note "typed and read back" }
    if ($server) { Save-Snapshot $Shell "linux-terminal-session" $server }

    # the session is created on agterm-linux and attached here, as agterm-linux's own session new --remote does
    $added = @(& $linuxIds (Invoke-InLinuxBox "agtermctl tree --json").Out | ? { $before -notcontains $_ })
    if ($added.Count -eq 0) { $failures += "agterm-linux's own tree lists no new session" }
    if ((Invoke-InLinuxBox "test -e `$HOME/.local/lib/agterm-server/agterm-server").Code -eq 0) { $failures += "an agterm-server got installed" }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null

    # a closed mirror stays listed, as a Mac's library keeps it, and window select opens it again; agterm-linux is
    # listed by its own windows only, never as an agterm-server window
    $window = $opened.result.id
    Invoke-Ctl $state @("window", "close", $window) | Out-Null
    $listed = Wait-Until { $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $window }; if ($w -and -not $w.open) { $w } } 15
    if (-not $listed) { $failures += "the closed mirror left window list: $((Invoke-Ctl $state @("window", "list")).result.windows | ConvertTo-Json -Compress -Depth 4)" }
    $hosts = @((Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.remote.host -eq $linuxRemoteName })
    if ($hosts.Count -ne 1) { $failures += "agterm-linux is listed as $($hosts.Count) windows: $($hosts | ConvertTo-Json -Compress -Depth 4)" }
    Invoke-Ctl $state @("window", "select", $window) | Out-Null
    $back = Wait-Until { $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $window }; if ($w.open -and $w.remote.state -eq "connected") { $w } } 90
    if (-not $back) { $failures += "window select did not reopen and connect the closed mirror" }
    $failures
}

# Get-VersionReply runs an agtermctl in the box and returns its `version --json` result, or $null.
function Get-VersionReply([string]$Agtermctl) {
    $out = (Invoke-InLinuxBox "$Agtermctl version --json").Out
    try { ($out | ConvertFrom-Json).result } catch { $null }
}

$shellCases["docker-linux-server-start"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $failures = @()

    # case 4: the terminal is installed, so the probe offers both; --start-server starts the installed server
    $probe = Get-LinuxProbe $state
    if ($probe.action.step -ne "start-server-or-wait" -or -not $probe.installedServer) { $failures += "stopped: probe reads $($probe | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "stopped: start-server-or-wait, agterm-server $($probe.installedServer) installed" }
    $start = Invoke-Server $state @("start", $linuxRemoteName, "--start-server")
    if ($start.Code -ne 0) { return $failures + "start --start-server exited $($start.Code): $($start.Out)" }
    $server = Wait-Until { $p = Get-LinuxProbe $state; if ($p.running.kind -eq "server") { $p } } 60
    if (-not $server -or $server.action.step -ne "attach") { return $failures + "started: probe reads $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    Note "started: running agterm-server $($server.running.version), attach"
    $serverVersion = (Get-VersionReply '$HOME/.local/lib/agterm-server/agtermctl').versions.server

    # case 5: a terminal started beside the server wins the probe; each keeps its own socket and the server runs on
    $live = Invoke-InLinuxBox "/usr/local/bin/linux-desktop.sh live on"
    if ($live.Code -ne 0) { return $failures + "linux-desktop.sh live on exited $($live.Code): $($live.Out)" }
    $both = Wait-Until { $p = Get-LinuxProbe $state; if ($p.running.kind -eq "terminal") { $p } } 60
    if (-not $both -or $both.action.step -ne "attach") { $failures += "both running: probe reads $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "both running: terminal, attach" }
    $start = Invoke-Server $state @("start", $linuxRemoteName)
    if ($start.Code -ne 0 -or $start.Out -notmatch "terminal") { $failures += "both running: start exited $($start.Code): $($start.Out)" }
    $bare = (Invoke-InLinuxBox "command -v agtermctl").Out
    if ($bare -ne "/usr/bin/agtermctl") { $failures += "the bare agtermctl is '$bare', not /usr/bin/agtermctl" }
    $terminal = Get-VersionReply "agtermctl"
    if (-not $terminal.macCatalog) { $failures += "the bare agtermctl does not reach agterm-linux: $($terminal | ConvertTo-Json -Compress -Depth 4)" }
    $served = Get-VersionReply '$HOME/.local/lib/agterm-server/agtermctl'
    if (-not $served -or $served.versions.server -ne $serverVersion -or $served.macCatalog) {
        $failures += "agterm-server's agtermctl no longer reaches its own server: $($served | ConvertTo-Json -Compress -Depth 4)"
    }
    $active = (Invoke-InLinuxBox "systemctl --user is-active agterm-server").Out
    if ($active -ne "active") { $failures += "agterm-server reads '$active' beside the terminal" }
    else { Note "agterm-server keeps running beside the terminal" }
    $failures
}

$shellCases["docker-linux-server-other"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $failures = @()

    # case 6: with the terminal installed the probe offers both steps whatever the installed version, so it never
    # asks about it; --start-server starts the installed one and replaces nothing
    $probe = Get-LinuxProbe $state
    if ($probe.action.step -ne "start-server-or-wait" -or $probe.installedServer -ne "0.0.1") { $failures += "stopped: probe reads $($probe | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "stopped: start-server-or-wait, agterm-server 0.0.1 installed" }
    $start = Invoke-Server $state @("start", $linuxRemoteName)
    if ($start.Code -ne 5) { $failures += "stopped: start exited $($start.Code): $($start.Out)" }
    $start = Invoke-Server $state @("start", $linuxRemoteName, "--start-server")
    if ($start.Code -ne 0) { return $failures + "start --start-server exited $($start.Code): $($start.Out)" }
    $server = Wait-Until { $p = Get-LinuxProbe $state; if ($p.running.kind -eq "server") { $p } } 60
    if (-not $server -or $server.action.step -ne "attach") { $failures += "started: probe reads $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "started: running agterm-server $($server.running.version), attach" }
    if ($server.installedServer -ne "0.0.1") { $failures += "the installed server reads $($server.installedServer) after the start, not 0.0.1: it was replaced" }
    $failures
}

$shellCases["docker-linux-server-plain"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $failures = @()

    # case 4 with no systemd as pid 1: the installer's start runs agterm-server as a detached process
    $init = (Invoke-InLinuxBox "cat /proc/1/comm").Out
    if ($init -eq "systemd") { return @("pid 1 is systemd; the plain variant needs another init") }
    $probe = Get-LinuxProbe $state
    if ($probe.action.step -ne "start-server-or-wait" -or -not $probe.installedServer) { $failures += "stopped: probe reads $($probe | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "stopped (pid 1 $init): start-server-or-wait, agterm-server $($probe.installedServer) installed" }
    $start = Invoke-Server $state @("start", $linuxRemoteName, "--start-server")
    if ($start.Code -ne 0) { return $failures + "start --start-server exited $($start.Code): $($start.Out)" }
    if ($start.Out -notmatch "detached process") { $failures += "start did not report a detached start: $($start.Out)" }
    $server = Wait-Until { $p = Get-LinuxProbe $state; if ($p.running.kind -eq "server") { $p } } 60
    if (-not $server -or $server.action.step -ne "attach") { $failures += "started: probe reads $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "started: running agterm-server $($server.running.version) as a detached process, attach" }
    $failures
}
