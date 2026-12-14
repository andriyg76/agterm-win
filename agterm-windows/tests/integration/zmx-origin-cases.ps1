# zmx tree and agterm-ssh.exe (#331): a Live session is offered to another machine by its portable daemon name, the
# shim runs the lines an upstream Mac sends over ssh, a Mac's remote window subscribes to a window's catalog, and a Mac
# presents a session. Dot-sourced by shell-cases.ps1.

$shellPreparations["zmx-tree-origin"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
}

# Invoke-Shim runs agterm-ssh.exe as sshd runs its DefaultShell, `agterm-ssh.exe -c <line>`; with -Forced, as a key's forced
# command, with the line in SSH_ORIGINAL_COMMAND.
function Invoke-Shim([string]$State, [string]$Line, [switch]$Forced) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    $shim = Join-Path (Split-Path $ctl) "agterm-ssh.exe"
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

    Note "agterm-ssh.exe runs a Mac's zmx tree line as DefaultShell and as a forced command"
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

# Get-StreamSnapshot runs a Mac's streaming line (`catalog subscribe`, `zmx present <id>`) through agterm-ssh.exe as sshd's
# DefaultShell, sends the viewer's `$Hello` frame and returns the first snapshot frame's body (an all-windows hello's
# `catalog.windows` list with -Windows), or $null within 15 s.
function Get-StreamSnapshot([string]$State, [string]$Command, [hashtable]$Hello, [switch]$Windows) {
    $info = New-Object System.Diagnostics.ProcessStartInfo (Join-Path (Split-Path $ctl) "agterm-ssh.exe")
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
