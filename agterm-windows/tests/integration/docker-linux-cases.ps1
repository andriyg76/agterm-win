# A headless agterm-linux host (linux-desktop\Dockerfile) as a remote.properties remote reached by docker exec (#396).
# Linux's agtermctl has no `server` commands, so agterm-win's own agtermctl drives server probe/start here.
#   docker-linux-probe     server probe/start: installed and stopped, then running with and without Live sessions
#   docker-linux-terminal  with Live sessions the server window connects with no dialog and installs no agterm-server
#   docker-linux-server-start  cases 4-5: --start-server starts an installed agterm-server, and a terminal started
#                          beside it wins the probe while the server keeps running on its own state
#   docker-linux-server-other  case 6: an installed agterm-server of another version is started as it is
#   docker-linux-server-plain  case 4 on the plain variant: the same image with no systemd as pid 1 (docker --init),
#                          where the installer starts agterm-server as a detached process
#   docker-linux-ask-wait  case 3 in agterm-win: opening the server window asks Start agterm-server or Wait; Wait polls
#                          until agterm-linux answers and installs nothing
#   docker-linux-ask-start the same question answered Start: agterm-server is installed and the window connects to it
# Dot-sourced by shell-cases.ps1 after docker-remote-cases.ps1, whose helpers it uses; the ask cases also use
# server-version-cases.ps1's card helpers, defined by the time a case runs.

$linuxRemoteName = "agterm-linux"
$linuxRemoteImage = "agterm-linux-desktop:gate"
# Runtime: the exec environment, the user manager's runtime directory on the systemd variant and none on the plain one,
# where no session manager makes it
$linuxRemote = [pscustomobject]@{ Container = $null; Failure = $null; Runtime = @(); Recorder = $null }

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
        $line = "$linuxRemoteName = `"$($tty -replace '\\', '\\')`" exec -i -u agterm -w /home/agterm " +
            "$($linuxRemote.Runtime -join ' ') $($linuxRemote.Container)"
        [IO.File]::WriteAllText((Join-Path $stateConfig "remote.properties"), "# seeded by the docker-linux-terminal case`n$line`n")

        # $ServerVersion installs agterm-server and stops it: "" the shipped release, any other value the release
        # answering `agterm-server --version` with it
        if ($PSBoundParameters.ContainsKey("ServerVersion")) {
            $install = Invoke-Server $state @("install", $linuxRemoteName, "--if-different", "replace")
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

# Invoke-Server runs agtermctl server ARGS against the case's remote.properties, returning its exit code and output.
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
        $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.remote.host -eq $linuxRemoteName } | Select-Object -First 1
        if ($w.open -and $w.remote.state -eq "connected") { $w }
    } 90
    if (-not $connected) {
        return @("$linuxRemoteName did not connect: $((Invoke-Ctl $state @("window", "list")).result.windows | ConvertTo-Json -Compress -Depth 4)")
    }
    Note "connected"
    $server = Get-ServerShellWindow $Shell
    if ($server) { Save-Snapshot $Shell "linux-terminal-window" $server }

    $created = Invoke-Ctl $state @("session", "new", "--remote", $linuxRemoteName)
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

    $linuxTree = Invoke-InLinuxBox "agtermctl tree --json"
    if ($linuxTree.Out -notmatch [regex]::Escape($id)) { $failures += "agterm-linux's own tree does not list session $id" }
    if ((Invoke-InLinuxBox "test -e `$HOME/.local/lib/agterm-server/agterm-server").Code -eq 0) { $failures += "an agterm-server got installed" }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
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

# the Start/Wait question (TerminalQuestion): Start agterm-server is the card's first button and the default
$terminalStartButton = 100; $terminalWaitButton = 101

# Start-Recording records the desktop into the case's folder while its GUI runs, where the box has ffmpeg; a case
# without ffmpeg runs unrecorded. Stop-Recording asks ffmpeg to finish the file.
function Start-Recording([string]$Path) {
    $ffmpeg = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
    if (-not $ffmpeg) { $ffmpeg = @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\ffmpeg.exe") | ? { Test-Path $_ } | Select-Object -First 1 }
    if (-not $ffmpeg) { return $null }
    $info = [Diagnostics.ProcessStartInfo]::new($ffmpeg,
        "-hide_banner -loglevel error -y -f gdigrab -framerate 5 -i desktop -vf scale=trunc(iw/2)*2:trunc(ih/2)*2 " +
        "-c:v libx264 -preset ultrafast -pix_fmt yuv420p `"$Path`"")
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.CreateNoWindow = $true
    [Diagnostics.Process]::Start($info)
}

function Stop-Recording($Recorder) {
    if (-not $Recorder -or $Recorder.HasExited) { return }
    try { $Recorder.StandardInput.Write("q"); $Recorder.StandardInput.Close() } catch {}
    if (-not $Recorder.WaitForExit(20000)) { $Recorder.Kill() }
}

function Start-LinuxAskWindow([string]$State) {
    Start-LinuxRemote $State $false
    $linuxRemote.Recorder = Start-Recording (Join-Path (Split-Path $State) "recording.mp4")
    # a chosen launch keeps the first-start question out, so the card on screen is the Start/Wait one
    Set-Content (Join-Path $State "native.json") "{`"serverLaunch`": {`"$linuxRemoteName`": `"manual`"}}"
}

function Read-TerminalQuestion($Shell) {
    $question = Read-VersionQuestion $Shell
    if (-not $question) { return @{ Failure = "no Start/Wait question appeared" } }
    Save-Snapshot $Shell "ask" $question.Card
    $failures = @()
    if (-not $question.Text.Contains("agterm-linux is installed on $linuxRemoteName but not running")) { $failures += "the question reads '$($question.Text)'" }
    if ($question.Default -ne $terminalStartButton) { $failures += "the default button is $($question.Default), not Start agterm-server" }
    @{ Question = $question; Failures = $failures }
}

function Get-LinuxWindow([string]$State) {
    (Invoke-Ctl $State @("window", "list")).result.windows | ? { $_.remote.host -eq $linuxRemoteName } | Select-Object -First 1
}

foreach ($name in @("docker-linux-ask-wait", "docker-linux-ask-start")) {
    $shellPreparations[$name] = { param($state) Start-LinuxAskWindow $state }
    $shellLaunches[$name] = @{ Arguments = "--wsl $linuxRemoteName"; CaseWaits = $true }
    $shellCaseLimits[$name] = 600
    $shellTeardowns[$name] = { param($Shell) Stop-Recording $linuxRemote.Recorder; $linuxRemote.Recorder = $null; Stop-LinuxRemote $Shell }
}

$shellCases["docker-linux-ask-wait"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $read = Read-TerminalQuestion $Shell
    if ($read.Failure) { return @($read.Failure) }
    $failures = @($read.Failures)
    Note "asked: Start agterm-server (default) or Wait"

    # agterm-linux starts 15 s after Wait, so the wait shows before it ends
    Invoke-Docker (@("exec", "-d", "-u", "agterm") + $linuxRemote.Runtime + @($linuxRemote.Container,
        "/bin/sh", "-c", "sleep 15; /usr/local/bin/linux-desktop.sh live on")) | Out-Null
    if (-not (Answer-VersionQuestion $read.Question $terminalWaitButton)) { return $failures + "the question stayed up after Wait" }
    if (-not (Wait-Until { (Get-AgtermWinLog $state) -match "agterm-linux stopped on ${linuxRemoteName}: wait" } 15)) {
        $failures += "the log does not record Wait"
    }
    Start-Sleep 5
    $server = Get-ServerShellWindow $Shell 10
    if ($server) { Save-Snapshot $Shell "waiting" $server }
    $up = Wait-Until { (Get-LinuxProbe $state).running.kind -eq "terminal" } 90
    if (-not $up) { $failures += "agterm-linux did not come up: $(Get-LinuxProbe $state | ConvertTo-Json -Compress -Depth 4)" }
    else { Note "agterm-linux answers; the wait ends" }
    Start-Sleep 5
    $log = Get-AgtermWinLog $state
    if ($log -match "did not start within") { $failures += "the wait gave up: $((($log -split "`n") | Select-String 'did not start within' | Select-Object -Last 1))" }
    if ($server) { Save-Snapshot $Shell "after-wait" $server }
    # connecting to the terminal itself waits for #352; record where the window stands
    Note "window after the wait: $(Get-LinuxWindow $state | ConvertTo-Json -Compress -Depth 4)"
    if ((Invoke-InLinuxBox "test -e `$HOME/.local/lib/agterm-server/agterm-server").Code -eq 0) { $failures += "Wait installed an agterm-server" }
    $failures
}

$shellCases["docker-linux-ask-start"] = {
    param($Shell)
    $state = $Shell.State
    if ($linuxRemote.Failure) { return @($linuxRemote.Failure) }
    $read = Read-TerminalQuestion $Shell
    if ($read.Failure) { return @($read.Failure) }
    $failures = @($read.Failures)
    Note "asked: Start agterm-server (default) or Wait"

    if (-not (Answer-VersionQuestion $read.Question $terminalStartButton)) { return $failures + "the question stayed up after Start agterm-server" }
    if (-not (Wait-Until { (Get-AgtermWinLog $state) -match "agterm-linux stopped on ${linuxRemoteName}: start agterm-server" } 15)) {
        $failures += "the log does not record Start agterm-server"
    }
    # with no server installed, Start installs it, which starts it
    if (-not (Wait-Until { (Get-AgtermWinLog $state) -match "server install exited [03]\b" } 240)) {
        return $failures + "the install did not finish: $(((Get-AgtermWinLog $state) -split "`n" | Select-String 'server install' | Select-Object -Last 3) -join ' | ')"
    }
    Note "agterm-server installed"
    $connected = Wait-Until { $w = Get-LinuxWindow $state; if ($w.open -and $w.remote.state -eq "connected") { $w } } 90
    if (-not $connected) {
        # what the window's own `agtermctl version` runs into, with the PATH agtermCore's remote commands append
        # Invoke-Ctl reads the script's $ctl, so these names stay distinct from it
        $remotePath = 'PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin"'
        $remoteCli = Invoke-InLinuxBox ("$remotePath; command -v agtermctl; ls -la `$HOME/.local/state/agterm; agtermctl version --json 2>&1; echo exit `$?; " +
            "`$HOME/.local/bin/agtermctl version --json 2>&1 | head -c 300; echo; echo exit `$?")
        Note "agtermctl on the remote's PATH: $($remoteCli.Out)"
        $failures += "the server window did not connect: $(Get-LinuxWindow $state | ConvertTo-Json -Compress -Depth 4)"
    }
    else { Note "the server window connected" }
    $server = Get-ServerShellWindow $Shell 10
    if ($server) { Save-Snapshot $Shell "connected" $server }
    $probe = Get-LinuxProbe $state
    if ($probe.running.kind -ne "server") { $failures += "after Start the probe reads $($probe | ConvertTo-Json -Compress -Depth 4)" }
    $failures
}
