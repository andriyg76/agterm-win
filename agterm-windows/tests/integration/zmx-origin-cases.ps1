# zmx tree and agterm-ssh.exe (#331): a Live session is offered to another machine by its portable daemon name, and the
# shim runs the lines an upstream Mac sends over ssh. Dot-sourced by shell-cases.ps1.

$shellPreparations["zmx-tree-origin"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
}

# Invoke-Shim runs agterm-ssh.exe as sshd runs a forced command, with the client's line in SSH_ORIGINAL_COMMAND.
function Invoke-Shim([string]$State, [string]$Line) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    $env:SSH_ORIGINAL_COMMAND = $Line
    try { $out = (& (Join-Path (Split-Path $ctl) "agterm-ssh.exe") 2>&1 | Out-String).Trim() }
    finally { Remove-Item Env:AGTERM_STATE_DIR, Env:SSH_ORIGINAL_COMMAND }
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

    Note "agterm-ssh.exe runs a Mac's zmx tree line"
    $mac = "'/bin/sh' '-c' 'PATH=`"`$PATH:/opt/homebrew/bin:/usr/local/bin:`$HOME/.local/bin`" && agtermctl zmx tree --json'"
    $shim = Invoke-Shim $state $mac
    $remote = try { ($shim.Out | ConvertFrom-Json).result.remote } catch { $null }
    if ($shim.Code -ne 0 -or -not ($remote.sessions | ? { $_.id -eq $id })) { $failures += "the shim's zmx tree exited $($shim.Code): $($shim.Out)" }

    Note "the probe exits 0 and any other line goes to cmd"
    $probe = Invoke-Shim $state "true"
    if ($probe.Code -ne 0) { $failures += "the shim's probe exited $($probe.Code): $($probe.Out)" }
    $echo = Invoke-Shim $state "echo agterm-shim-passthrough"
    if ($echo.Code -ne 0 -or $echo.Out -ne "agterm-shim-passthrough") { $failures += "cmd passthrough exited $($echo.Code): $($echo.Out)" }
    $failures
}

# the daemons outlive the window in Live mode, so the case ends the ones it started
$shellTeardowns["zmx-tree-origin"] = {
    param($Shell)
    $endpoint = $Shell.ZmxEndpoint
    if (-not $endpoint) { return }
    $ErrorActionPreference = "Continue"
    $env:ZMX_DIR = $endpoint.socketDirectory
    try {
        foreach ($line in @(& $endpoint.executable list 2>$null)) {
            if ($line -match '^name=([^\t]+)') { & $endpoint.executable kill $Matches[1] --force 2>&1 | Out-Null }
        }
    } finally { Remove-Item Env:ZMX_DIR }
}
