# Phone host support (#489, upstream umputun/agterm#1179): what the official iPhone app reaches on this terminal and on a
# server. No phone is needed: the cases write the phone's key line as `phone redeem` would, and drive what the phone sends.
# phone-cli and phone-probe run against the terminal; server-phone-held on a local agterm-server-win in hosted CI and its
# docker- twin in the gate. Dot-sourced by shell-cases.ps1 after server-twin-cases.ps1, whose helpers it uses.

$phoneKeyBlob = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
$phoneKey = "ecdsa-sha2-nistp256 $phoneKeyBlob"
$phoneId = "0d2c6a8e-4f1b-4c55-9a3e-6b1f0e2a7c41"
$phoneName = "ci-phone"
# the line `phone redeem` writes for a confirmed phone
$phoneLine = "restrict,pty $phoneKey agterm-phone:${phoneId}:2026-12-08:$phoneName"
$foreignLine = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl someone@elsewhere"

# Invoke-PhoneCtl runs the staged agtermctl with the case's keys home and state directory, `$Stdin` piped in when given.
function Invoke-PhoneCtl([string]$State, [string]$Fixture, [string[]]$Arguments, [string]$Stdin = $null) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    $env:AGTERM_SSH_FIXTURE = $Fixture
    try {
        $out = if ($null -ne $Stdin) { ($Stdin | & $ctl @Arguments 2>&1 | Out-String).Trim() } else { (& $ctl @Arguments 2>&1 | Out-String).Trim() }
    } finally { Remove-Item Env:AGTERM_STATE_DIR, Env:AGTERM_SSH_FIXTURE }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function ConvertFrom-PhoneList([string]$Out) { try { @($Out | ConvertFrom-Json) } catch { $null } }

# phone-cli: list, push, remove and the refusals of pair and redeem on Windows, which the core's POSIX-only tests skip:
# the keys file is replaced under LockFileEx and MoveFileEx, a foreign line survives byte for byte, and the push book lands
# in the state directory
$shellCases["phone-cli"] = {
    param($Shell)
    $state = $Shell.State
    $fixture = Join-Path $Shell.Dir "ssh-home"
    $keys = Join-Path $fixture ".ssh\authorized_keys"
    New-Item -ItemType Directory -Force (Split-Path $keys) | Out-Null
    $failures = @()

    Note "no phones"
    $empty = Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")
    if ($empty.Code -ne 0 -or @(ConvertFrom-PhoneList $empty.Out).Count -ne 0) { return @("phone list on no keys file replied $($empty.Code): $($empty.Out)") }

    [IO.File]::WriteAllText($keys, "$foreignLine`n$phoneLine`n")
    $listed = Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")
    $phone = ConvertFrom-PhoneList $listed.Out | ? { $_.id -eq $phoneId }
    # the fixture is honored only by a debug build; a release one would read this user's own file, so stop before any write
    if (-not $phone) { return @("phone list does not read the fixture's keys file (AGTERM_SSH_FIXTURE needs a debug build): $($listed.Out)") }
    if ($phone.name -ne $phoneName -or $phone.paired -ne "2026-12-08" -or $phone.push) { $failures += "phone list reads $($phone | ConvertTo-Json -Compress)" }

    Note "push"
    $filed = Invoke-PhoneCtl $state $fixture @("phone", "push", "--key", $phoneKey) "registration-ci-1"
    if ($filed.Code -ne 0 -or $filed.Out -notmatch '"push":true') { $failures += "phone push replied $($filed.Code): $($filed.Out)" }
    $book = Join-Path $state "phone-push.json"
    if (-not (Test-Path $book)) { $failures += "phone push wrote no $book" }
    elseif ((Get-Content $book -Raw) -notmatch "registration-ci-1") { $failures += "the push book does not hold the registration: $(Get-Content $book -Raw)" }
    if (-not ((ConvertFrom-PhoneList (Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")).Out) | ? { $_.id -eq $phoneId }).push) {
        $failures += "phone list does not read the filed registration"
    }
    $stranger = Invoke-PhoneCtl $state $fixture @("phone", "push", "--key", "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ=") "registration-ci-2"
    if ($stranger.Code -eq 0) { $failures += "phone push for a key no phone has replied ok: $($stranger.Out)" }
    $cleared = Invoke-PhoneCtl $state $fixture @("phone", "push", "--key", $phoneKey, "--clear")
    if ($cleared.Code -ne 0 -or $cleared.Out -notmatch '"push":false') { $failures += "phone push --clear replied $($cleared.Code): $($cleared.Out)" }

    Note "refusals"
    $pair = Invoke-PhoneCtl $state $fixture @("phone", "pair") ""
    if ($pair.Code -eq 0 -or $pair.Out -notmatch "needs a terminal") { $failures += "phone pair without a console replied $($pair.Code): $($pair.Out)" }
    $notInvite = Invoke-PhoneCtl $state $fixture @("phone", "redeem", "not-an-id") "{}"
    if ($notInvite.Code -eq 0 -or $notInvite.Out -notmatch "not an invite id") { $failures += "phone redeem of a bad id replied $($notInvite.Code): $($notInvite.Out)" }
    $garbage = Invoke-PhoneCtl $state $fixture @("phone", "redeem", $phoneId) "not json"
    if ($garbage.Code -eq 0 -or $garbage.Out -notmatch "expected") { $failures += "phone redeem of a malformed request replied $($garbage.Code): $($garbage.Out)" }

    Note "remove"
    Invoke-PhoneCtl $state $fixture @("phone", "push", "--key", $phoneKey) "registration-ci-3" | Out-Null
    $removed = Invoke-PhoneCtl $state $fixture @("phone", "remove", $phoneName)
    if ($removed.Code -ne 0 -or $removed.Out -notmatch "removed $phoneName") { $failures += "phone remove replied $($removed.Code): $($removed.Out)" }
    if (@(ConvertFrom-PhoneList (Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")).Out).Count -ne 0) { $failures += "the removed phone is still listed" }
    $left = [IO.File]::ReadAllText($keys)
    if ($left -notmatch [regex]::Escape($foreignLine)) { $failures += "phone remove lost the line agterm did not write: $left" }
    if ($left -match "agterm-phone") { $failures += "phone remove left the phone's line: $left" }
    $again = Invoke-PhoneCtl $state $fixture @("phone", "remove", $phoneName)
    if ($again.Code -eq 0 -or $again.Out -notmatch "no phone") { $failures += "removing a removed phone replied $($again.Code): $($again.Out)" }
    $failures
}

# phone-probe: the phone reads `agtermctl version` over ssh; a Mac-like host must offer every window's catalog on one
# stream (`macCatalog.windows`), or the phone asks to update agterm there instead of listing its sessions
$shellCases["phone-probe"] = {
    param($Shell)
    $version = Invoke-Ctl $Shell.State @("version")
    if (-not $version.ok) { return @("version replied $($version | ConvertTo-Json -Compress)") }
    $failures = @()
    if ($version.result.versions) { $failures += "the terminal answers versions, so the phone would take it for agterm-server" }
    if (-not $version.result.macCatalog) { $failures += "version has no macCatalog, so the phone cannot serve this host" }
    elseif ($version.result.macCatalog.windows -ne $true) {
        $failures += "macCatalog.windows is not true, so the phone asks to update agterm: $($version.result.macCatalog | ConvertTo-Json -Compress)"
    }
    $failures
}

# Invoke-BackendAgentAsk asks the server as Claude's question hook does; the reply is the held id and token, or the refusal.
function Invoke-BackendAgentAsk($Backend, [string]$Id, [hashtable]$Environment) {
    $reply = & $Backend.Ctl @("ask", "open", "deploy?", "--agent-question", "--pane", "left", "--target", $Id, "--button", "yes=Yes",
        "--timeout", "300", "--no-block", "--json") $Environment
    $parsed = try { $reply.Out | ConvertFrom-Json } catch { $null }
    [pscustomobject]@{ Held = ($reply.Code -eq 0 -and $parsed.id); Id = $parsed.id; Out = $reply.Out }
}

function Get-BackendAskResult($Backend, [string]$AskId, [hashtable]$Environment) {
    $reply = & $Backend.Ctl @("ask", "result", $AskId, "--json") $Environment
    if ($reply.Out -match '"result"\s*:\s*"(\w+)"') { $Matches[1] } else { $reply.Out }
}

# Invoke-ServerHeldQuestions: an agent's question is held for a paired phone's list only while no terminal shows the pane.
# The window's attach counts as one; a detach lets the next question be held, and a reattach hands it back on the sweep.
function Invoke-ServerHeldQuestions($Shell, $Backend, [scriptblock]$WriteKeys, [hashtable]$Environment = @{}) {
    $state = $Shell.State
    # the docker and WSL remotes install the published agterm-server, which predates phone support until a release has it
    $support = & $Backend.Ctl @("phone", "list", "--json") $Environment
    if ($support.Code -ne 0) { return @("the installed agterm-server has no phone support: $(@($support.Out -split "`n")[0])") }
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    $failures = @()

    Note "no phone"
    $unpaired = Invoke-BackendAgentAsk $Backend $id $Environment
    if ($unpaired.Held -or $unpaired.Out -notmatch "not presented") { $failures += "with no phone paired ask --agent-question replied $($unpaired.Out)" }

    Note "phone paired, pane shown"
    & $WriteKeys "$foreignLine`n$phoneLine`n"
    $listed = & $Backend.Ctl @("phone", "list", "--json") $Environment
    if (-not ((ConvertFrom-PhoneList $listed.Out) | ? { $_.id -eq $phoneId })) { return $failures + "the server's phone list does not read the written phone: $($listed.Out)" }
    $shown = Invoke-BackendAgentAsk $Backend $id $Environment
    if ($shown.Held) { $failures += "a question on a pane the window shows was held: $($shown.Out)" }

    Note "detached"
    $detached = Invoke-Ctl $state @("session", "detach", "--target", $id)
    if (-not $detached.ok) { return $failures + "session detach replied $($detached | ConvertTo-Json -Compress)" }
    # the server judges the pane on a daemon listing at most 5 seconds old, refreshed while it watches its panes
    $held = Wait-Until { $ask = Invoke-BackendAgentAsk $Backend $id $Environment; if ($ask.Held) { $ask } } 45
    if (-not $held) { return $failures + "a question on a pane nobody shows was never held" }
    if ((Get-BackendAskResult $Backend $held.Id $Environment) -ne "pending") { $failures += "the hook's poll does not read the held question as pending" }
    $cancelled = & $Backend.Ctl @("ask", "cancel", $held.Id, "--json") $Environment
    if ($cancelled.Code -ne 0 -or (Get-BackendAskResult $Backend $held.Id $Environment) -ne "cancelled") {
        $failures += "ask cancel of a held question replied $($cancelled.Out)"
    }

    Note "reattach hands back"
    $second = Invoke-BackendAgentAsk $Backend $id $Environment
    if (-not $second.Held) { return $failures + "a second question on the detached pane was not held: $($second.Out)" }
    $reattached = Invoke-Ctl $state @("session", "reattach", "--target", $id)
    if (-not $reattached.ok) { return $failures + "session reattach replied $($reattached | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Get-BackendAskResult $Backend $second.Id $Environment) -eq "cancelled" } 45)) {
        $failures += "the held question was not handed back once the window showed the pane: $(Get-BackendAskResult $Backend $second.Id $Environment)"
    }

    Note "phone removed"
    $removed = & $Backend.Ctl @("phone", "remove", $phoneId) $Environment
    if ($removed.Code -ne 0) { $failures += "phone remove on the server replied $($removed.Out)" }
    Invoke-Ctl $state @("session", "detach", "--target", $id) | Out-Null
    Start-Sleep -Seconds 6
    $gone = Invoke-BackendAgentAsk $Backend $id $Environment
    if ($gone.Held) { $failures += "a question was held with no phone paired any more: $($gone.Out)" }
    Save-Snapshot $Shell "server-phone-held" $open.Window
    $failures
}

# the local server reads the runner's own `~\.ssh\authorized_keys`, as `phone redeem` writes it: overriding USERPROFILE
# also moves the server's socket and the window's profile, so the case sets the file aside and puts it back instead
$phoneKeys = @{ File = (Join-Path $env:USERPROFILE ".ssh\authorized_keys"); Saved = $null; Existed = $false; Made = $false }
function Save-PhoneKeys {
    $dir = Split-Path $phoneKeys.File
    $phoneKeys.Made = -not (Test-Path $dir)
    $phoneKeys.Existed = Test-Path $phoneKeys.File
    $phoneKeys.Saved = if ($phoneKeys.Existed) { [IO.File]::ReadAllBytes($phoneKeys.File) } else { $null }
}
function Restore-PhoneKeys {
    if ($phoneKeys.Existed) { [IO.File]::WriteAllBytes($phoneKeys.File, $phoneKeys.Saved) }
    else { Remove-Item -LiteralPath $phoneKeys.File -Force -ErrorAction SilentlyContinue }
    if ($phoneKeys.Made) { Remove-Item -LiteralPath (Split-Path $phoneKeys.File) -Force -ErrorAction SilentlyContinue }
    $phoneKeys.Saved = $null
}
$shellPreparations["server-phone-held"] = { param($state) Save-PhoneKeys; Start-LocalServer $state }
$shellLaunches["server-phone-held"] = $localServerLaunch
$shellCaseLimits["server-phone-held"] = 360
$shellTeardowns["server-phone-held"] = { param($Shell) Stop-LocalServer $Shell; Restore-PhoneKeys }
$shellCases["server-phone-held"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $write = {
        param([string]$Text)
        New-Item -ItemType Directory -Force (Split-Path $phoneKeys.File) | Out-Null
        [IO.File]::WriteAllText($phoneKeys.File, $Text)
    }
    Invoke-ServerHeldQuestions $Shell $localServerBackend $write
}

$shellPreparations["docker-server-phone-held"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-server-phone-held"] = 480
$shellTeardowns["docker-server-phone-held"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-phone-held"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $write = {
        param([string]$Text)
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))
        Invoke-InContainer "mkdir -p `$HOME/.ssh && echo $encoded | base64 -d > `$HOME/.ssh/authorized_keys" | Out-Null
    }
    Invoke-ServerHeldQuestions $Shell $dockerServerBackend $write
}

# docker-server-phone-pair: `phone pair` typed into a server pane, with phone-sim.py playing the iPhone app inside the
# container: it reads the code, checks the host key, logs in with the code's invite seed and sends the phone's key.
# The pane's digits must match the redeem's, and only the typed y adds the phone.
$shellPreparations["docker-server-phone-pair"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-server-phone-pair"] = 480
$shellTeardowns["docker-server-phone-pair"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-phone-pair"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $state = $Shell.State
    $failures = @()
    $open = Open-ServerWindow $Shell $dockerRemoteName
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $dockerServerBackend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    $sim = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot "phone-sim.py")))
    Invoke-InContainer "echo $sim | base64 -d > /tmp/phone-sim.py && rm -f /tmp/pair.out /tmp/phone.out" | Out-Null

    Note "pair"
    # tee keeps a copy of the code for the simulated phone; pair only needs stdin to be the terminal
    Invoke-Ctl $state @("session", "type", "--target", $id, "`$HOME/.local/bin/agtermctl phone pair --address 127.0.0.1 --show-code | tee /tmp/pair.out`r") | Out-Null
    if (-not (Wait-SessionText $state $id "Scan this with the agterm app" 30)) {
        return @("phone pair showed no code: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)")
    }
    Save-Snapshot $Shell "phone-pair-qr" $open.Window

    Note "phone scans"
    Invoke-InContainer "setsid python3 /tmp/phone-sim.py /tmp/pair.out '$phoneKey' $phoneName > /tmp/phone.out 2>&1 < /dev/null &" | Out-Null
    $digits = Wait-Until { $out = (Invoke-InContainer "cat /tmp/phone.out").Out; if ($out -match '"confirm"\s*:\s*"(\d{6})"') { $Matches[1] } elseif ($out -match "done") { "failed" } } 60
    if (-not $digits -or $digits -eq "failed") {
        return @("the simulated phone got no digits: $((Invoke-InContainer "cat /tmp/phone.out").Out)")
    }
    $shown = "$($digits.Substring(0, 3)) $($digits.Substring(3))"
    if (-not (Wait-SessionText $state $id "asks to pair\. Check that the phone shows $shown" 30)) {
        $failures += "the pane does not ask about $shown`: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)"
    }
    Save-Snapshot $Shell "phone-pair-confirm" $open.Window

    Note "confirm"
    Invoke-Ctl $state @("session", "type", "--target", $id, "y`r") | Out-Null
    if (-not (Wait-SessionText $state $id "added $phoneName" 30)) { $failures += "the pane never said the phone was added" }
    $done = Wait-Until { $out = (Invoke-InContainer "cat /tmp/phone.out").Out; if ($out -match "done") { $out } } 30
    if ($done -notmatch '"added"\s*:\s*true') { $failures += "the redeem did not report the phone added: $done" }
    $listed = & $dockerServerBackend.Ctl @("phone", "list", "--json")
    if ($listed.Code -ne 0 -or -not ((ConvertFrom-PhoneList $listed.Out) | ? { $_.name -eq $phoneName })) {
        $failures += "phone list does not read the paired phone: $($listed.Out)"
    }
    if ((Invoke-InContainer "grep -c 'phone redeem' `$HOME/.ssh/authorized_keys").Out.Trim() -ne "0") {
        $failures += "the invite line outlived the pairing"
    }
    Save-Snapshot $Shell "phone-pair-added" $open.Window
    $failures
}
