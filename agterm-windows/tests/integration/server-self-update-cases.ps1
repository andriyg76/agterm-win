# server-self-update (#609): a local agterm-server from this build with a live session in a window on it. Installing
# the same build again leaves the busy zmx.exe in place; `agterm-server update` then brings it to agterm-win's latest
# release from GitHub. The session's zmx daemon and its shell outlive both, and the window types into it after each.
# Dot-sourced by shell-cases.ps1 after local-server-cases.ps1.

function Get-LocalZmx {
    $root = $localServer.Home.TrimEnd('\') + '\'
    @(Get-CimInstance Win32_Process -Filter "Name = 'zmx.exe'" | ? { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) })
}

function Invoke-LocalServerExe([string[]]$Arguments) {
    $ErrorActionPreference = "Continue"
    $saved = [Environment]::GetEnvironmentVariable("AGTERM_SERVER_HOME")
    [Environment]::SetEnvironmentVariable("AGTERM_SERVER_HOME", $localServer.Home)
    try { $out = (& (Join-Path $localServer.Home ".local\lib\agterm-server\agterm-server.exe") @Arguments 2>&1 | Out-String).Trim() }
    finally { [Environment]::SetEnvironmentVariable("AGTERM_SERVER_HOME", $saved) }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function Get-LocalServerVersion {
    $reply = Invoke-LocalServerCtl @("version")
    if ($reply.Code -eq 0 -and $reply.Out -match "server: (\S+)") { $Matches[1] }
}

# Test-SessionAnswers types a line into the server session and waits for its output in the window's copy of the screen.
function Test-SessionAnswers([string]$State, [string]$Id, [string]$Word) {
    Invoke-Ctl $State @("session", "type", "--target", $Id, "echo $Word-%COMPUTERNAME%`r") | Out-Null
    Wait-SessionText $State $Id ([regex]::Escape("$Word-$env:COMPUTERNAME")) 60
}

$shellPreparations["server-self-update"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-self-update"] = $localServerLaunch
$shellCaseLimits["server-self-update"] = 420
$shellTeardowns["server-self-update"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-self-update"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $remote = (Get-RemoteWindow $state $localServerName).id
    $created = Invoke-Ctl $state @("session", "new", "--window", $remote)
    if (-not $created.ok) { return @("session new on the server window replied $($created | ConvertTo-Json -Compress)") }
    $id = $created.result.id
    if (-not (Wait-SessionText $state $id $localServerPrompt)) { return @("server session $id never reached its prompt") }
    if (-not (Test-SessionAnswers $state $id "before")) { return @("the server session did not answer before the update") }
    $daemons = Get-LocalZmx
    if (-not $daemons) { return @("no zmx.exe runs from the server's home") }
    $installed = Get-LocalServerVersion
    Note "agterm-server $installed, zmx $($daemons.ProcessId -join ',')"
    Save-Snapshot $Shell "server-self-update-before" $window
    $failures = @()
    $lib = Join-Path $localServer.Home ".local\lib\agterm-server"

    Note "install the same build again"
    $new = "$lib.new"
    Remove-Item -Recurse -Force $new -ErrorAction SilentlyContinue
    Expand-Archive -LiteralPath (LocalServerZip) -DestinationPath $new -Force
    $saved = [Environment]::GetEnvironmentVariable("AGTERM_SERVER_HOME")
    [Environment]::SetEnvironmentVariable("AGTERM_SERVER_HOME", $localServer.Home)
    try { $again = (& (Join-Path $new "agterm-server.exe") install 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE }
    finally { [Environment]::SetEnvironmentVariable("AGTERM_SERVER_HOME", $saved) }
    if ($code -ne 0) { $failures += "the second install exited $code`: $again" }
    $aside = @(Get-ChildItem $lib -Filter "zmx.exe.old-*" -ErrorAction SilentlyContinue)
    if ($aside) { $failures += "the second install set the unchanged zmx.exe aside: $($aside.Name -join ', ')" }
    if (-not (Wait-Until { (Get-RemoteWindow $state $localServerName).remote.state -eq "connected" } 60)) { $failures += "the window did not reconnect after the second install" }
    elseif (-not (Test-SessionAnswers $state $id "reinstalled")) { $failures += "the session did not answer after the second install" }

    Note "update --check"
    $check = Invoke-LocalServerExe @("update", "--check")
    Set-Content (Join-Path $Shell.Dir "update-check.txt") $check.Out
    if ($check.Code -ne 0) { return $failures + @("update --check exited $($check.Code): $($check.Out)") }
    if ($check.Out -match "is up to date; the latest release ships (\S+)") {
        Note "this build is not older than the latest release $($Matches[1]); nothing to update to"
        return $failures
    }
    if ($check.Out -notmatch "agterm-server (\S+) is available; this is") { return $failures + @("update --check said: $($check.Out)") }
    $latest = $Matches[1]

    Note "update to $latest"
    $update = Invoke-LocalServerExe @("update")
    Set-Content (Join-Path $Shell.Dir "update.txt") $update.Out
    if ($update.Code -ne 0) { return $failures + @("update exited $($update.Code): $($update.Out)") }
    if (-not (Wait-Until { (Get-LocalServerVersion) -eq $latest } 120)) {
        $log = Join-Path $localServer.State "agterm-server-update.log"
        $tail = if (Test-Path $log) { (Get-Content $log -Tail 20) -join " | " } else { "no update log" }
        return $failures + @("the server answers $(Get-LocalServerVersion), not $latest, after update: $tail")
    }
    $alive = @(Get-LocalZmx | ? { $_.ProcessId -in $daemons.ProcessId })
    if ($alive.Count -ne $daemons.Count) { $failures += "zmx daemons $($daemons.ProcessId -join ',') ended with the update; $($alive.ProcessId -join ',') remain" }
    if (-not (Wait-Until { (Get-RemoteWindow $state $localServerName).remote.state -eq "connected" } 90)) { $failures += "the window did not reconnect to agterm-server $latest" }
    elseif (-not (Test-SessionAnswers $state $id "updated")) { $failures += "the session did not answer after the update to $latest" }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "server-self-update-after" $window
    $failures
}
