# wsl-sim-heal: agterm-win starts a WSL server whose systemd user bus WSLg has hidden, on a wsl-sim distribution
# (wsl-sim\README.md) with WSLG=after. agterm-server is installed and stopped, so the start meets the hidden bus and must
# restore it through agterm-server heal-user-manager instead of offering Restart WSL (#143). Dot-sourced by
# shell-cases.ps1. It needs Docker running Linux containers and a stage whose SERVER_RELEASE names an agterm-win release,
# since upstream's agterm-server has no heal-user-manager; it skips without either.

$wslSim = [pscustomobject]@{ Name = "agterm-wslsim"; Container = $null; Failure = $null }
$wslSimImage = "agterm-wsl-sim:gate"
$wslSimProbe = 'systemctl --user show-environment >/dev/null 2>&1 && exit 0; pgrep -u "$(id -u)" -x systemd >/dev/null && exit 4; exit 3'

function WslSimSkipReason {
    $docker = DockerRemoteSkipReason
    if ($docker) { return $docker }
    $release = Get-Content (Join-Path (Split-Path $ctl) "SERVER_RELEASE") -TotalCount 1 -ErrorAction SilentlyContinue
    if ($release -notmatch '^andriyg76/agterm-win ') {
        return "the stage installs '$release', whose agterm-server has no heal-user-manager; run it on an agterm-win release's stage"
    }
    $null
}

# Invoke-WslSim runs a shell line the way wsl.exe -e does, through wsl-enter, as the distribution's default user.
function Invoke-WslSim([string]$Line) {
    Invoke-Docker @("exec", $wslSim.Container, "/usr/local/sbin/wsl-enter", "-e", "/bin/sh", "-c", $Line)
}

function Invoke-WslSimRoot([string]$Line) {
    Invoke-Docker @("exec", $wslSim.Container, "/bin/sh", "-c", $Line)
}

# Restart-WslSim boots the distribution again and opens the default user's session, as the first wsl.exe after a
# wsl --terminate does.
function Restart-WslSim {
    $restarted = Invoke-Docker @("restart", "-t", "15", $wslSim.Container)
    if ($restarted.Code -ne 0) { throw "docker restart failed: $($restarted.Out)" }
    $booted = Wait-Until {
        $s = (Invoke-Docker @("exec", $wslSim.Container, "systemctl", "is-system-running")).Out
        $s -eq "running" -or $s -eq "degraded"
    } 60
    if (-not $booted) { throw "the distribution's systemd did not come up within 60 s" }
    Invoke-WslSim "true" | Out-Null
}

# Start-WslSim makes the distribution, installs agterm-server over a visible bus as a user would, then stops it and boots
# again with WSLg's mount landing after the user manager's, so the window's start finds the bus hidden.
function Start-WslSim([string]$state) {
    # a chosen launch keeps the first-start question, which holds the main thread and waits for a person, out of this case,
    # so it is written before anything that can fail: the window starts even when the preparation does not finish
    New-Item -ItemType Directory -Force $state | Out-Null
    Set-Content (Join-Path $state "native.json") "{`"serverLaunch`": {`"$($wslSim.Name)`": `"manual`"}}"
    try {
        $dir = Split-Path $state
        $tty = Join-Path $dir "docker-tty.exe"
        # PowerShell 7's Add-Type builds only libraries; .NET Framework's compiler builds the console executable on either
        $csc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
        $compiled = (& $csc /nologo /out:$tty (Join-Path $PSScriptRoot "docker-remote\DockerTty.cs") 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE) { throw "csc DockerTty.cs exited ${LASTEXITCODE}: $compiled" }
        $built = Invoke-Docker @("build", "-q", "-t", $wslSimImage, (Join-Path $PSScriptRoot "wsl-sim"))
        if ($built.Code -ne 0) { throw "docker build failed: $($built.Out)" }

        # the tmpfs /run and /mnt/wslg start empty at each boot, as a WSL distribution's do
        $wslSim.Container = "agterm-wslsim-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
        $run = Invoke-Docker @("run", "-d", "--name", $wslSim.Container, "--hostname", $wslSim.Name, "--label", "agterm-wsl-sim=$($wslSim.Name)",
            "-e", "WSL_DISTRO_NAME=$($wslSim.Name)", "--privileged", "--cgroupns=private", "--tmpfs", "/run", "--tmpfs", "/run/lock",
            "--tmpfs", "/mnt/wslg", $wslSimImage)
        if ($run.Code -ne 0) { $wslSim.Container = $null; throw "docker run failed: $($run.Out)" }
        # the OOBE's user, lingering as an administrator sets it (the image has no polkit), and no WSLg for the install
        $setup = Invoke-WslSimRoot 'wsl-oobe agterm && mkdir -p /var/lib/systemd/linger && touch /var/lib/systemd/linger/agterm && sed -i s/^WSLG=.*/WSLG=off/ /etc/wsl-sim.conf'
        if ($setup.Code -ne 0) { throw "setting the distribution up failed: $($setup.Out)" }
        Restart-WslSim

        $config = Join-Path $state "config"
        New-Item -ItemType Directory -Force $config | Out-Null
        $line = "$($wslSim.Name) = `"$($tty -replace '\\', '\\')`" exec -i $($wslSim.Container) /usr/local/sbin/wsl-enter -e"
        [IO.File]::WriteAllText((Join-Path $config "remote.properties"), "# seeded by the wsl-sim-heal case`n$line`n")

        $ErrorActionPreference = "Continue"
        $env:AGTERM_STATE_DIR = $state
        try { $install = (& $ctl server install $wslSim.Name @(if ($env:AGTERM_WIN_GATE_SERVER) { "--from", $env:AGTERM_WIN_GATE_SERVER }) 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE } finally { Remove-Item Env:AGTERM_STATE_DIR }
        Set-Content (Join-Path $dir "server-install.txt") $install
        if ($code -ne 0 -and $code -ne 3) { throw "agtermctl server install $($wslSim.Name) exited $code`: $install" }
        # stopped and not started by the user manager, which would heal the bus itself before the window could
        $stopped = Invoke-WslSim 'systemctl --user disable --now agterm-server'
        if ($stopped.Code -ne 0) { throw "stopping agterm-server failed: $($stopped.Out)" }

        Invoke-WslSimRoot 'sed -i s/^WSLG=.*/WSLG=after/ /etc/wsl-sim.conf' | Out-Null
        Restart-WslSim
        if (-not (Wait-Until { (Invoke-WslSim $wslSimProbe).Code -eq 4 } 30)) {
            throw "wsl-sim did not hide the user bus: probe exits $((Invoke-WslSim $wslSimProbe).Code)"
        }
        Note "the user bus is hidden"
    } catch {
        $wslSim.Failure = "preparation: $($_.Exception.Message)"
    }
}

function Stop-WslSim($Shell) {
    if ($wslSim.Container) {
        Invoke-Docker @("logs", "--tail", "200", $wslSim.Container) | % { Set-Content (Join-Path $Shell.Dir "container.log") $_.Out }
        Invoke-WslSimRoot 'journalctl -b -o cat -u "wslg@*" -u "wsl-session@*" _SYSTEMD_USER_UNIT=agterm-server.service' |
            % { Set-Content (Join-Path $Shell.Dir "journal.txt") $_.Out }
        Invoke-Docker @("rm", "-f", $wslSim.Container) | Out-Null
    }
    Invoke-Docker @("rmi", $wslSimImage) | Out-Null
}

$shellPreparations["wsl-sim-heal"] = { param($state) Start-WslSim $state }
$shellLaunches["wsl-sim-heal"] = @{ Arguments = "--wsl $($wslSim.Name)"; Minimized = $true }
$shellCaseLimits["wsl-sim-heal"] = 420
$shellTeardowns["wsl-sim-heal"] = { param($Shell) Stop-WslSim $Shell }
$shellCases["wsl-sim-heal"] = {
    param($Shell)
    $state = $Shell.State
    if ($wslSim.Failure) { return @($wslSim.Failure) }
    $failures = @()

    $healed = Wait-Until { if ((Get-AgtermWinLog $state) -match "heal-user-manager left the systemd user manager (\w+)") { $Matches[1] } } 90
    if (-not $healed) { $failures += "agterm-win never ran heal-user-manager: $((Get-AgtermWinLog $state) -split "`n" | Select-String $wslSim.Name | Select-Object -Last 5)" }
    elseif ($healed -ne "ready") { $failures += "heal-user-manager left the user manager $healed" }
    Note "heal: $healed"

    if (-not (Wait-Until { (Invoke-WslSim 'systemctl --user is-active --quiet agterm-server').Code -eq 0 } 60)) {
        $failures += "agterm-server is not active after the start"
    }
    if ((Invoke-WslSim $wslSimProbe).Code -ne 0) { $failures += "the user bus is still hidden after the start" }
    $notices = (Get-WSLBootstrapNotices $Shell) -join "`n"
    if ($notices -match "Restart WSL|hides the systemd user bus\.|install failed") { $failures += "the notice bar still reports a problem: $notices" }
    Save-Snapshot $Shell "after-heal"

    $opened = Invoke-Ctl $state @("window", "remote", "open", $wslSim.Name)
    if (-not $opened.ok) { $failures += "window remote open replied $($opened | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { $w = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.remote.host -eq $wslSim.Name }; $w.remote.state -eq "connected" } 60)) {
        $failures += "$($wslSim.Name) did not connect after the heal"
    }
    $failures
}
