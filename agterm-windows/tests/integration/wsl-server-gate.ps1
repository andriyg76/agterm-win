# Optional integration gate for a real WSL distribution with agterm-server. GitHub-hosted CI does not run this; it uses the
# agterm-test-absent cases in wsl-cases.ps1 instead; gate.ps1 runs it (docs/windows-gate.md).
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Results,
    [Parameter(Mandatory)][string]$Distribution,
    [ValidateRange(30, 600)][int]$CaseTimeoutSeconds = 180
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

$failed = $false
foreach ($name in @("wsl-ensure-live", "wsl-phone-held")) {
    $failures = Invoke-ShellCase $name
    if ($failures) { Write-Host "FAIL $name`: $($failures -join '; ')"; $failed = $true }
    else { Write-Host "PASS $name" }
}
if ($failed) { exit 1 }
Write-Host "PASS wsl-server-gate ($Distribution connected)"
exit 0