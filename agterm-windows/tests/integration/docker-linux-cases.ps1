# A headless agterm-linux host (linux-desktop\Dockerfile) as a remote.properties remote reached by docker exec (#396).
# Linux's agtermctl has no `server` commands, so agterm-win's own agtermctl drives server probe/start here.
#   docker-linux-probe     server probe/start: installed and stopped, then running with and without Live sessions
#   docker-linux-terminal  with Live sessions the server window connects with no dialog and installs no agterm-server
# Dot-sourced by shell-cases.ps1 after docker-remote-cases.ps1, whose helpers it uses.

$linuxRemoteName = "agterm-linux"
$linuxRemoteImage = "agterm-linux-desktop:gate"
$linuxRemote = [pscustomobject]@{ Container = $null; Failure = $null }

function Invoke-InLinuxBox([string]$Line) {
    Invoke-Docker @("exec", "-u", "agterm", "-w", "/home/agterm", "-e", "XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid",
        $linuxRemote.Container, "/bin/sh", "-c", $Line)
}

function Start-LinuxRemote([string]$state, [bool]$Terminal) {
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
        $run = Invoke-Docker @("run", "-d", "--name", $linuxRemote.Container, "--hostname", "agterm-linux", "--privileged",
            "--cgroupns=private", "--tmpfs", "/run", "--tmpfs", "/run/lock", "--label", "agterm-remote-test", $linuxRemoteImage)
        if ($run.Code -ne 0) { $linuxRemote.Container = $null; throw "docker run failed: $($run.Out)" }
        $booted = Wait-Until {
            $s = (Invoke-Docker @("exec", $linuxRemote.Container, "systemctl", "is-system-running")).Out
            ($s -eq "running" -or $s -eq "degraded") -and (Invoke-InLinuxBox "test -S /run/user/$dockerRemoteUid/systemd/private").Code -eq 0
        } 60
        if (-not $booted) { throw "the container's systemd and user manager did not come up within 60 s" }

        if ($Terminal) {
            $live = Invoke-InLinuxBox "/usr/local/bin/linux-desktop.sh live on"
            if ($live.Code -ne 0) { throw "linux-desktop.sh live on exited $($live.Code): $($live.Out)" }
            Note "agterm-linux up with Live sessions"
        }

        $stateConfig = Join-Path $state "config"
        New-Item -ItemType Directory -Force $stateConfig | Out-Null
        $line = "$linuxRemoteName = `"$($tty -replace '\\', '\\')`" exec -i -u agterm -w /home/agterm " +
            "-e XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid $($linuxRemote.Container)"
        [IO.File]::WriteAllText((Join-Path $stateConfig "remote.properties"), "# seeded by the docker-linux-terminal case`n$line`n")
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
    Invoke-Docker @("exec", "-d", "-u", "agterm", "-e", "XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid", $linuxRemote.Container,
        "/bin/sh", "-c", "sleep 10; /usr/local/bin/linux-desktop.sh live on") | Out-Null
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
