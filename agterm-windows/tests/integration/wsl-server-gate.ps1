# Optional integration gate for a real WSL distribution with agterm-server. GitHub-hosted CI does not run this; it uses the
# agterm-test-absent cases in wsl-cases.ps1 instead; gate.ps1 runs it (docs/windows-gate.md).
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Results,
    [Parameter(Mandatory)][string]$Distribution,
    [ValidateRange(30, 600)][int]$CaseTimeoutSeconds = 180,
    [string[]]$Cases = @("wsl-ensure-live", "wsl-phone-held", "wsl-local-agent-target", "wsl-local-agent-off")
)
$ErrorActionPreference = "Stop"
$exe = Join-Path (Resolve-Path $App) "agterm.exe"
if (-not (Test-Path $exe)) { throw "no agterm.exe in $App" }
# wsl.exe lists in UTF-16, which PowerShell 5.1 reads with a NUL after every character
$list = (& wsl.exe -l -q 2>&1 | Out-String) -replace "`0", ""
if ($list -notmatch [regex]::Escape($Distribution)) { throw "WSL distribution '$Distribution' is not installed" }
# the server's own reply, as the app's probe reads it: systemctl can lose the user bus under WSL; a distribution WSL
# had stopped boots on this call and its user manager starts the server a few seconds later
$ErrorActionPreference = "Continue"
for ($try = 0; $try -lt 20; $try++) {
    $version = (& wsl.exe -d $Distribution -e /bin/sh -c '"$HOME/.local/bin/agtermctl" version --json' 2>&1 | Out-String)
    if ($version -match '"server"') { break }
    Start-Sleep -Seconds 1
}
$ErrorActionPreference = "Stop"
if ($version -notmatch '"server"') { throw "agterm-server does not answer in $Distribution ($($version.Trim())); install it first" }

New-Item -ItemType Directory -Force $Results | Out-Null
$Results = (Resolve-Path $Results).Path
. (Join-Path $PSScriptRoot "shell-cases.ps1")

# no remotes.conf: the first launch writes it from wsl -l -q before the start at launch resolves the name
$shellPreparations["wsl-ensure-live"] = {
    param($state) Set-Content (Join-Path $state "native.json") "{`"serverLaunch`": {`"$Distribution`": `"atLaunch`"}}"
}
$shellCases["wsl-ensure-live"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $null = Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30
    $server = Wait-Until { $s = Get-WSLServer $state $Distribution; if ($s.started -and $s.connected) { $s } } 60
    if (-not $server) {
        return @("$Distribution did not connect; check agterm-win.log and the sidebar notice")
    }
    $log = Get-AgtermWinLog $state
    if (-not $log.Contains("remote inspect $Distribution")) { $failures += "log lacks remote inspect" }
    if ($log.Contains("not defined in remotes.conf")) { $failures += "the start found $Distribution undefined" }
    $notice = (Get-WSLBootstrapNotices $Shell) -join "`n"
    if ($notice -match "not reachable|failed") { $failures += "the notice bar shows '$notice'" }
    if ($log -match "downloading https://github\.com/[^/]+/[^/]+/releases" -and $log -notmatch "needs ") {
        # a matching install is fine after a version bump; a probe-only launch should not download needlessly
    }
    $created = Invoke-Ctl $state @("session", "new", "--remote", $Distribution, "--workspace-name", "gate")
    if (-not $created.ok) { return $failures + @("session new --remote replied $($created | ConvertTo-Json -Compress)") }
    $node = Wait-Until { Get-Node $state $created.result.id } 30
    if ($node.remoteHost -ne $Distribution) { $failures += "the new session reads remoteHost '$($node.remoteHost)'" }
    $id = $created.result.id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    # the shell's own arithmetic into a file read back through wsl.exe: a window started minimized has a 1x1 grid
    $marker = "/tmp/agterm-gate-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo `$((6*7)) > $marker`r") | Out-Null
    $ran = Wait-Until { (& wsl.exe -d $Distribution -e cat $marker 2>$null | Out-String).Trim() -eq "42" } 30
    & wsl.exe -d $Distribution -e rm -f $marker
    if (-not $ran) { $failures += "the new session never ran a command at its prompt: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)" }
    Save-Snapshot $Shell "live-connected"
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    $failures
}

# phone-cases.ps1's held-question body on this distribution's server; the distribution's own authorized_keys is set
# aside for the case and put back after it
function Invoke-InDistribution([string]$Line) {
    $ErrorActionPreference = "Continue"
    $out = (& wsl.exe -d $Distribution -e /bin/sh -c $Line 2>&1 | Out-String).Trim()
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}
$wslServerBackend = [pscustomobject]@{
    Name = $Distribution
    # session text comes trimmed, so the prompt's trailing space is gone
    # any user: the gate's own distribution signs in as agterm, an existing one as its own user
    Prompt = '[^\s@]+@\S+:\S*\$'
    Ctl = {
        param([string[]]$Arguments, [hashtable]$Environment = @{})
        $words = @($Arguments | % { "'" + ($_ -replace "'", "'\''") + "'" })
        Invoke-InDistribution ('"$HOME/.local/bin/agtermctl" ' + ($words -join ' '))
    }
}
$shellPreparations["wsl-phone-held"] = $shellPreparations["wsl-ensure-live"]
$shellCaseLimits["wsl-phone-held"] = 360
$shellCases["wsl-phone-held"] = {
    param($Shell)
    if (-not (Wait-Until { $s = Get-WSLServer $Shell.State $Distribution; $s.started -and $s.connected } 60)) {
        return @("$Distribution did not connect")
    }
    # the distribution outlives every case before this one: a session left on its server is what the window shows once
    # the case detaches its own, and a viewer in use holds nothing, so the case starts on a server with no sessions
    $tree = & $wslServerBackend.Ctl @("tree", "--json")
    $left = try { @(($tree.Out | ConvertFrom-Json).result.tree.workspaces | % { $_.sessions } | % { $_.id }) } catch { @() }
    if ($left) {
        $closed = & $wslServerBackend.Ctl (@("session", "close", "--json") + @($left | % { "--target"; $_ }))
        if ($closed.Code -ne 0) { return @("closing the sessions left on $Distribution replied $($closed.Out)") }
    }
    Invoke-InDistribution 'mkdir -p "$HOME/.ssh"; [ -e "$HOME/.ssh/authorized_keys" ] && mv "$HOME/.ssh/authorized_keys" "$HOME/.ssh/authorized_keys.agterm-gate"; true' | Out-Null
    try {
        $write = {
            param([string]$Text)
            $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))
            Invoke-InDistribution "echo $encoded | base64 -d > `"`$HOME/.ssh/authorized_keys`"" | Out-Null
        }
        Invoke-ServerHeldQuestions $Shell $wslServerBackend $write
    } finally {
        Invoke-InDistribution 'rm -f "$HOME/.ssh/authorized_keys"; [ -e "$HOME/.ssh/authorized_keys.agterm-gate" ] && mv "$HOME/.ssh/authorized_keys.agterm-gate" "$HOME/.ssh/authorized_keys"; true' | Out-Null
    }
}

# #890: an agent in a local WSL session reports to that session through the AGTERM_* and AGTERMCTL the pane passes into
# bash, with the WSLENV an older wsl.html asked for still in the user's environment; a server started by hand from that
# pane gives its own sessions no AGTERMCTL
$shellLaunches["wsl-local-agent-target"] = @{
    Environment = { param($state) @{ WSLENV = "AGTERM_SESSION_ID/u:AGTERM_SOCKET/up:AGTERM_STATE_DIR/up:AGTERM_GATE_KEPT/u"; AGTERM_GATE_KEPT = "kept" } }
}
$shellCaseLimits["wsl-local-agent-target"] = 300
# Settings ▸ System ▸ Agents in local WSL sessions, off by default
$shellPreparations["wsl-local-agent-target"] = { param($state) Set-Content (Join-Path $state "native.json") '{"general": {"wslAgentTarget": true}}' }
$shellCases["wsl-local-agent-target"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $file = "/tmp/agterm-gate-$tag"
    $server = "$file-server"
    # the steps the pane runs, as the installed hooks do: ${AGTERMCTL:-agtermctl} with the pane's own ids; typed lines
    # carry no quotes, which Windows PowerShell would mangle on the way to agtermctl.exe
    $steps = @"
ctl() { "`${AGTERMCTL:-agtermctl}" "`$@" --target "`$AGTERM_SESSION_ID" --socket "`$AGTERM_SOCKET"; }
step_env() { env | grep -E '^(AGTERM|WSLENV)' | sort > $file.env; }
step_status() { s=`$(date +%s%N); ctl session status blocked --pane-id "`$AGTERM_PANE_ID"; echo `$(( (`$(date +%s%N) - s) / 1000000 )) > $file.ms; }
step_hud() { ctl session hud 'from WSL bash'; }
step_ask() { ctl ask 'Asked from WSL bash $tag' --button yes --button no & }
step_server() { ~/.local/bin/agterm-server --state-dir $server > /dev/null 2>&1 & echo `$! > $file.pid; }
step_inner() { AGTERM_STATE_DIR=$server ~/.local/bin/agtermctl session new --command "sh -c 'env > $file.inner'" > /dev/null; }
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($steps -replace "`r", "")))
    & wsl.exe -d $Distribution -e /bin/sh -c "echo $encoded | base64 -d > $file.sh"
    $made = Invoke-Ctl $state @("session", "new", "--window", (Get-LocalWindowId $state), "--profile", "WSL $Distribution", "--name", "wsl-agent")
    if (-not $made.ok) { return @("session new --profile 'WSL $Distribution' replied $($made | ConvertTo-Json -Compress)") }
    $id = $made.result.id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $read = { param($Path) ((& wsl.exe -d $Distribution -e cat $Path 2>$null | Out-String) -replace "`r", "").Trim() }
    $run = { param($Step) Invoke-Ctl $state @("session", "type", "--target", $id, ". $file.sh; $Step`r") | Out-Null }
    & $run "step_env"
    $seen = Wait-Until { $t = & $read "$file.env"; if ($t) { $t } } 30
    if (-not $seen) { return @("the WSL session never ran a command: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)") }
    Write-Host "wsl-local-agent-target: bash has`n$seen"
    $vars = @{}
    foreach ($line in $seen -split "`n") { $k, $v = $line -split '=', 2; $vars[$k] = $v }
    if ($vars["AGTERM_SESSION_ID"] -ne $id) { $failures += "AGTERM_SESSION_ID in bash is '$($vars["AGTERM_SESSION_ID"])', not $id" }
    if ($vars["AGTERM_SOCKET"] -notmatch '^[A-Za-z]:\\') { $failures += "AGTERM_SOCKET in bash is '$($vars["AGTERM_SOCKET"])', not a Windows path" }
    if ($vars["AGTERMCTL"] -notmatch '^/mnt/[a-z]/.*/agtermctl\.exe$') { $failures += "AGTERMCTL in bash is '$($vars["AGTERMCTL"])'" }
    if ($vars.ContainsKey("AGTERM_STATE_DIR")) { $failures += "bash has AGTERM_STATE_DIR '$($vars["AGTERM_STATE_DIR"])'" }
    if ($vars["AGTERM_GATE_KEPT"] -ne "kept") { $failures += "the user's own WSLENV entry did not reach bash" }
    foreach ($name in "AGTERM_PANE_ID", "AGTERM_WINDOW_ID", "AGTERM_ENABLED") { if (-not $vars[$name]) { $failures += "bash has no $name" } }
    & $run "step_status"
    if (-not (Wait-Until { (Get-Node $state $id).status -eq "blocked" } 20)) { $failures += "the status from bash never reached the session: $((Get-Node $state $id).status)" }
    Write-Host "wsl-local-agent-target: one status call through interop took $(Wait-Until { & $read "$file.ms" } 10) ms"
    & $run "step_hud"
    if (-not (Wait-Until { (Get-Node $state $id).hud.message -eq "from WSL bash" } 20)) { $failures += "the HUD from bash never reached the session" }
    Save-Snapshot $Shell "wsl-status-hud"
    Invoke-Ctl $state @("session", "hud", "close", "--target", $id) | Out-Null
    & $run "step_ask"
    if (-not (Wait-Until { (Get-Node $state $id).ask } 20)) { $failures += "the ask from bash never reached the session" }
    Save-Snapshot $Shell "wsl-ask"
    Get-CimInstance Win32_Process -Filter "Name = 'agtermctl.exe'" | ? { $_.CommandLine -like "*$tag*" } | % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Wait-Until { -not (Get-Node $state $id).ask } 10 | Out-Null
    # a server typed into this pane inherits AGTERMCTL; the shells it starts must not
    & $run "step_server"
    $started = Wait-Until { (& wsl.exe -d $Distribution -e /bin/sh -c "AGTERM_STATE_DIR=$server ~/.local/bin/agtermctl tree --json" 2>$null | Out-String) -match '"ok"\s*:\s*true' } 30
    if (-not $started) { $failures += "the server started from the WSL session never answered" }
    else {
        & $run "step_inner"
        $inner = Wait-Until { $t = & $read "$file.inner"; if ($t) { $t } } 30
        if (-not $inner) { $failures += "the hand-started server's session never wrote its environment" }
        elseif ($inner -match '(?m)^AGTERMCTL=') { $failures += "the hand-started server gave its session $(@($inner -split "`n") -match '^AGTERMCTL=')" }
        elseif ($inner -notmatch "(?m)^AGTERM_STATE_DIR=$([regex]::Escape($server))$") { $failures += "the hand-started server's session names another state directory" }
        else { Write-Host "wsl-local-agent-target: the hand-started server's session has no AGTERMCTL and its own AGTERM_STATE_DIR" }
    }
    & wsl.exe -d $Distribution -e /bin/sh -c "kill `$(cat $file.pid) 2>/dev/null; sleep 1; pkill -f $server 2>/dev/null; rm -rf $file.* $server; true" | Out-Null
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    $failures
}

# wsl-local-agent-off: with the switch off (the default) a WSL pane is 0.50.1's: the user's WSLENV and the folder report
# only, no AGTERMCTL
$shellLaunches["wsl-local-agent-off"] = $shellLaunches["wsl-local-agent-target"]
$shellCaseLimits["wsl-local-agent-off"] = 120
$shellCases["wsl-local-agent-off"] = {
    param($Shell)
    $state = $Shell.State
    $file = "/tmp/agterm-gate-off-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $made = Invoke-Ctl $state @("session", "new", "--window", (Get-LocalWindowId $state), "--profile", "WSL $Distribution", "--name", "wsl-agent-off")
    if (-not $made.ok) { return @("session new --profile 'WSL $Distribution' replied $($made | ConvertTo-Json -Compress)") }
    $id = $made.result.id
    Invoke-Ctl $state @("session", "type", "--target", $id, "env | grep -E '^(AGTERM|WSLENV)' | sort > $file`r") | Out-Null
    $seen = Wait-Until { $t = ((& wsl.exe -d $Distribution -e cat $file 2>$null | Out-String) -replace "`r", "").Trim(); if ($t) { $t } } 30
    & wsl.exe -d $Distribution -e rm -f $file | Out-Null
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    if (-not $seen) { return @("the WSL session never ran a command") }
    Write-Host "wsl-local-agent-off: bash has`n$seen"
    $failures = @()
    $expected = "AGTERM_SESSION_ID/u:AGTERM_SOCKET/up:AGTERM_STATE_DIR/up:AGTERM_GATE_KEPT/u:PROMPT_COMMAND/u"
    if ($seen -notmatch "(?m)^WSLENV=$([regex]::Escape($expected))$") { $failures += "WSLENV in bash is not the user's plus PROMPT_COMMAND/u" }
    if ($seen -match '(?m)^AGTERMCTL=') { $failures += "bash has AGTERMCTL with the switch off" }
    if ($seen -match '(?m)^AGTERM_PANE_ID=') { $failures += "bash has AGTERM_PANE_ID, which only the switch passes" }
    $failures
}

$failed = $false
foreach ($name in @($Cases | % { $_ -split "," } | % { $_.Trim() } | ? { $_ })) {
    if (-not $shellCases[$name]) { throw "no case $name in wsl-server-gate.ps1" }
    $failures = Invoke-ShellCase $name
    if ($failures) { Write-Host "FAIL $name`: $($failures -join '; ')"; $failed = $true }
    else { Write-Host "PASS $name" }
}
if ($failed) { exit 1 }
Write-Host "PASS wsl-server-gate ($Distribution connected)"
exit 0