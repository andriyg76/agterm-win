# docker-remote-setup: `server probe --json`'s setup steps (#532) on a fresh docker-remote container, before the server is
# installed, after the install, with its service stopped and after `server start`. Dot-sourced by shell-cases.ps1 after
# docker-remote-cases.ps1 and docker-linux-cases.ps1, whose helpers it uses.

$shellPreparations["docker-remote-setup"] = { param($state) Start-DockerRemote $state -NoInstall }
$shellLaunches["docker-remote-setup"] = @{ Minimized = $true }
$shellCaseLimits["docker-remote-setup"] = 420
$shellTeardowns["docker-remote-setup"] = { param($Shell) Stop-DockerRemote $Shell }

# Test-Setup returns a failure when the probe's setup is not $Want.
function Test-Setup([string]$State, [string]$Label, [string]$Want) {
    $got = Get-Setup $State
    if ($got -ne $Want) { return "${Label}: setup reads '$got', expected '$Want'" }
    Note "${Label}: $got"
}

# Get-Setup returns the probe's setup as "next" plus one "id:state[:reason]" word per step.
function Get-Setup([string]$State) {
    $probe = Invoke-Server $State @("probe", $dockerRemoteName, "--json")
    try { $setup = ($probe.Out | ConvertFrom-Json).setup } catch { return "unparsed: $($probe.Out)" }
    if (-not $setup) { return "no setup: $($probe.Out)" }
    (@("next:$($setup.next)") + @($setup.steps | % { ($_.id, $_.state, $_.reason | ? { $_ }) -join ":" })) -join " "
}

$shellCases["docker-remote-setup"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $failures = @()

    $failures += @(Test-Setup $state "fresh" "next:install reachable:done release:done server:action:notInstalled running:skipped:notInstalled userManager:done")

    $install = Invoke-Server $state (@("install", $dockerRemoteName, "--if-different", "replace") + (ServerFrom))
    if ($install.Code -ne 0 -and $install.Code -ne 3) { return $failures + "server install exited $($install.Code): $($install.Out)" }
    $failures += @(Test-Setup $state "installed" "next:none reachable:done release:done server:done running:done userManager:done")

    $stopped = Invoke-InContainer 'systemctl --user stop agterm-server'
    if ($stopped.Code -ne 0) { return $failures + "systemctl --user stop exited $($stopped.Code): $($stopped.Out)" }
    $failures += @(Test-Setup $state "stopped" "next:start reachable:done release:done server:done running:action:stopped userManager:done")

    $start = Invoke-Server $state @("start", $dockerRemoteName)
    if ($start.Code -ne 0) { $failures += "server start exited $($start.Code): $($start.Out)" }
    $failures += @(Test-Setup $state "started" "next:none reachable:done release:done server:done running:done userManager:done")
    $failures
}
