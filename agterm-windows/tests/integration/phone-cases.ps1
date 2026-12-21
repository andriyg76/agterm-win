# Phone host support (#489, upstream umputun/agterm#1179): what the official iPhone app reaches on this terminal and on a
# server. No phone is needed: the cases write the phone's key line as `phone redeem` would, and drive what the phone sends.
# phone-cli and phone-probe run against the terminal; server-phone-held on a local agterm-server in hosted CI and its
# docker- twin in the gate. Dot-sourced by shell-cases.ps1 after server-twin-cases.ps1, whose helpers it uses.

$phoneKeyBlob = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
$phoneKey = "ecdsa-sha2-nistp256 $phoneKeyBlob"
$phoneId = "0d2c6a8e-4f1b-4c55-9a3e-6b1f0e2a7c41"
$phoneName = "ci-phone"
# the token's account: USERNAME reads SYSTEM on a hosted runner, as in agterm-server's panes
$runnerUser = [Environment]::UserName
# the line `phone redeem` writes for a confirmed phone
$phoneLine = "restrict,pty $phoneKey agterm-phone:${phoneId}:2026-12-08:$phoneName"
$foreignLine = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl someone@elsewhere"

# Invoke-PhoneCtl runs the staged agtermctl with the case's keys home and state directory, `$Stdin` piped in when given.
function Invoke-PhoneCtl([string]$State, [string]$Fixture, [string[]]$Arguments, [string]$Stdin = $null) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    $env:AGTERM_SSH_FIXTURE = $Fixture
    $env:AGTERM_TEST_HOOKS = "ssh-fixture"
    try {
        $out = if ($null -ne $Stdin) { ($Stdin | & $ctl @Arguments 2>&1 | Out-String).Trim() } else { (& $ctl @Arguments 2>&1 | Out-String).Trim() }
    } finally { Remove-Item Env:AGTERM_STATE_DIR, Env:AGTERM_SSH_FIXTURE, Env:AGTERM_TEST_HOOKS }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function ConvertFrom-PhoneList([string]$Out) { try { @($Out | ConvertFrom-Json) } catch { $null } }

# phone-cli: list, push, remove and the refusals of pair (a chosen sshd's Windows paths, #625) and redeem on Windows, which the core's POSIX-only tests skip:
# the keys file is replaced under LockFileEx and MoveFileEx, a foreign line survives byte for byte, and the push book lands
# in the state directory
$shellCases["phone-cli"] = {
    param($Shell)
    $state = $Shell.State
    $fixture = Join-Path $Shell.Dir "ssh-home"
    $keys = Join-Path $fixture ".ssh\authorized_keys"
    New-Item -ItemType Directory -Force (Split-Path $keys) | Out-Null
    $failures = @()

    # every call below reads the fixture's keys file only through the ssh-fixture hook; without it they would read this
    # user's own (#670)
    $hooks = Invoke-PhoneCtl $state $fixture @("test-hooks")
    if ($hooks.Code -ne 0 -or $hooks.Out -notmatch '"ssh-fixture"') { return @("agtermctl does not honor the ssh-fixture test hook: $($hooks.Out)") }

    Note "no phones"
    $empty = Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")
    if ($empty.Code -ne 0 -or @(ConvertFrom-PhoneList $empty.Out).Count -ne 0) { return @("phone list on no keys file replied $($empty.Code): $($empty.Out)") }

    [IO.File]::WriteAllText($keys, "$foreignLine`n$phoneLine`n")
    $listed = Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")
    $phone = ConvertFrom-PhoneList $listed.Out | ? { $_.id -eq $phoneId }
    if (-not $phone) { return @("phone list does not read the fixture's keys file: $($listed.Out)") }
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
    # a chosen sshd (#625, umputun/agterm#1204) is a Windows path: absolute, an .exe, there; the config absolute and readable
    $relative = Invoke-PhoneCtl $state $fixture @("phone", "pair", "--sshd", "sshd.exe") ""
    if ($relative.Code -eq 0 -or $relative.Out -notmatch "--sshd: the sshd must be an absolute path") { $failures += "phone pair --sshd sshd.exe replied $($relative.Code): $($relative.Out)" }
    $notExe = Invoke-PhoneCtl $state $fixture @("phone", "pair", "--sshd", "$env:SystemRoot\System32\OpenSSH\sshd") ""
    if ($notExe.Code -eq 0 -or $notExe.Out -notmatch "is not an \.exe") { $failures += "phone pair --sshd without .exe replied $($notExe.Code): $($notExe.Out)" }
    $config = Invoke-PhoneCtl $state $fixture @("phone", "pair", "--sshd-config", "sshd_config") ""
    if ($config.Code -eq 0 -or $config.Out -notmatch "--sshd-config: the sshd config must be an absolute path") { $failures += "phone pair --sshd-config sshd_config replied $($config.Code): $($config.Out)" }
    $port = Invoke-PhoneCtl $state $fixture @("phone", "pair", "--port", "70000") ""
    if ($port.Code -eq 0 -or $port.Out -notmatch "--port must be 1 to 65535") { $failures += "phone pair --port 70000 replied $($port.Code): $($port.Out)" }
    # a real sshd.exe passes the check and reaches the console refusal
    $system = Get-Command sshd.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($system) {
        $chosen = Invoke-PhoneCtl $state $fixture @("phone", "pair", "--sshd", $system.Source) ""
        if ($chosen.Code -eq 0 -or $chosen.Out -notmatch "needs a terminal") { $failures += "phone pair --sshd $($system.Source) replied $($chosen.Code): $($chosen.Out)" }
    } else { Note "no sshd.exe on this runner: an accepted --sshd is not checked" }
    $notInvite = Invoke-PhoneCtl $state $fixture @("phone", "redeem", "not-an-id") "{}"
    if ($notInvite.Code -eq 0 -or $notInvite.Out -notmatch "not an invite id") { $failures += "phone redeem of a bad id replied $($notInvite.Code): $($notInvite.Out)" }
    $garbage = Invoke-PhoneCtl $state $fixture @("phone", "redeem", $phoneId) "not json"
    if ($garbage.Code -eq 0 -or $garbage.Out -notmatch "expected") { $failures += "phone redeem of a malformed request replied $($garbage.Code): $($garbage.Out)" }

    Note "upgrade"
    # a phone asks for the current options before a localhost page forward (umputun/agterm#1215, #626)
    $upgraded = Invoke-PhoneCtl $state $fixture @("phone", "upgrade", "--key", $phoneKey)
    if ($upgraded.Code -ne 0 -or $upgraded.Out -ne "changed") { $failures += "phone upgrade replied $($upgraded.Code): $($upgraded.Out)" }
    $again = Invoke-PhoneCtl $state $fixture @("phone", "upgrade", "--key", $phoneKey)
    if ($again.Code -ne 0 -or $again.Out -ne "current") { $failures += "a second phone upgrade replied $($again.Code): $($again.Out)" }
    $text = [IO.File]::ReadAllText($keys)
    if ($text -notmatch [regex]::Escape($foreignLine)) { $failures += "phone upgrade lost the line agterm did not write: $text" }
    if ($text -notmatch "(?m)^restrict,pty,port-forwarding,permitopen=.* $([regex]::Escape($phoneKey)) agterm-phone:$phoneId") { $failures += "the upgraded line reads: $text" }
    if (-not ((ConvertFrom-PhoneList (Invoke-PhoneCtl $state $fixture @("phone", "list", "--json")).Out) | ? { $_.id -eq $phoneId })) {
        $failures += "phone list does not read the upgraded line"
    }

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
    if ($version.result.macCatalog -and $version.result.macCatalog.checkedClose -ne $true) {
        $failures += "macCatalog.checkedClose is not true, so the phone offers no Close Session: $($version.result.macCatalog | ConvertTo-Json -Compress)"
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
    # the WSL distribution outlives the case: a session left on its server would be the next case's viewer in use
    try {
        Note "no phone"
        $unpaired = Invoke-BackendAgentAsk $Backend $id $Environment
        if ($unpaired.Held -or $unpaired.Out -notmatch "not presented") { $failures += "with no phone paired ask --agent-question replied $($unpaired.Out)" }

        Note "phone paired, pane shown"
        & $WriteKeys "$foreignLine`n$phoneLine`n"
        $listed = & $Backend.Ctl @("phone", "list", "--json") $Environment
        if (-not ((ConvertFrom-PhoneList $listed.Out) | ? { $_.id -eq $phoneId })) { return $failures + "the server's phone list does not read the written phone: $($listed.Out)" }
        # agterm-win reports a pane viewed only on a PC in use, which a hosted runner's desktop never reads as
        if ([AgtermPhoneInput]::Nudge()) {
            $shown = Invoke-BackendAgentAsk $Backend $id $Environment
            if ($shown.Held) { $failures += "a question on a pane the window shows was held: $($shown.Out)" }
        } else { Note "SendInput is refused on this desktop: the shown pane's refusal is left to an interactive session" }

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
    } finally { & $Backend.Ctl @("session", "close", "--target", $id) $Environment | Out-Null }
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
    # only while nothing else landed there: a case's ssh run can leave known_hosts beside it
    $dir = Split-Path $phoneKeys.File
    if ($phoneKeys.Made -and -not (Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
        try { [IO.Directory]::Delete($dir) } catch { }
    }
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

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermPhoneInput {
    [StructLayout(LayoutKind.Sequential)] struct MouseInput { public int Dx, Dy; public uint Data, Flags, Time; public IntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)] struct Input { public uint Type; public MouseInput Mouse; public long Pad; }
    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] inputs, int size);
    // Nudge is a zero-length relative mouse move: input the session counts, which leaves the pointer where it was
    public static bool Nudge() {
        var input = new Input { Type = 0, Mouse = new MouseInput { Flags = 0x0001 } };
        return SendInput(1, new[] { input }, Marshal.SizeOf(typeof(Input))) == 1;
    }
}
'@

# Invoke-TerminalAgentAsk asks agterm-win as Claude's question hook does; the reply is the held id, or the refusal.
function Invoke-TerminalAgentAsk([string]$State, [string]$Id) {
    $reply = Invoke-Ctl $State @("ask", "open", "deploy?", "--agent-question", "--pane", "left", "--target", $Id, "--button", "yes=Yes",
        "--timeout", "300", "--no-block")
    # --no-block --json prints the held id object alone
    [pscustomobject]@{ Held = [bool]$reply.id; Id = $reply.id; Out = ($reply | ConvertTo-Json -Compress -Depth 6) }
}

# Start-AskPoller polls a held question in the background as its hook would: a hold unpolled for HeldQuestions.pollGrace ends
function Start-AskPoller([string]$State, [string]$AskId) {
    Start-Job -ArgumentList $ctl, $State, $AskId {
        param($Ctl, $State, $AskId)
        $env:AGTERM_STATE_DIR = $State
        foreach ($i in 1..60) { & $Ctl ask result $AskId --json 2>&1 | Out-Null; Start-Sleep -Seconds 2 }
    }
}

function Get-TerminalAskResult([string]$State, [string]$AskId) {
    $out = Invoke-Ctl $State @("ask", "result", $AskId) | ConvertTo-Json -Compress -Depth 6
    if ($out -match '"result"\s*:\s*"(\w+)"') { $Matches[1] } else { $out }
}

# phone-held: agterm-win holds an agent's question for a paired phone only while nobody is at the PC, as a Mac does since
# umputun/agterm#1197 (#624): refused unpaired and, on a desktop that takes input, while the PC is in use, held once it has
# been idle past Settings ▸ Phones' inactivity timer (2 minutes here; with no timer an unlocked PC is always in use), listed
# in the phone's activity catalog, answered or cancelled there, and handed back when the PC comes into use or a key lands in
# the pane
$shellPreparations["phone-held"] = {
    param($state)
    Save-PhoneKeys
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}, "phoneIdleMinutes": 2}'
}
$shellCaseLimits["phone-held"] = 480
$shellTeardowns["phone-held"] = { param($Shell) Stop-LiveDaemons $Shell; Restore-PhoneKeys }
$shellCases["phone-held"] = {
    param($Shell)
    $state = $Shell.State
    $refused = Start-LiveCase $Shell
    if ($refused) { return @($refused) }
    $id = New-ReadySession $state
    if (-not $id) { return @("the session showed no prompt") }
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no agterm window") }
    $pane = [AgtermWin32]::VisibleChildren($window, "agterm-native") | Select-Object -First 1
    $failures = @()
    $write = {
        param([string]$Text)
        New-Item -ItemType Directory -Force (Split-Path $phoneKeys.File) | Out-Null
        [IO.File]::WriteAllText($phoneKeys.File, $Text)
    }
    $minimize = { [AgtermWin32]::ShowWindow($window, 6) | Out-Null }
    $restore = { [AgtermWin32]::ShowWindow($window, 9) | Out-Null; [AgtermPhoneInput]::Nudge() | Out-Null }

    Note "no phone"
    & $write $foreignLine
    & $minimize
    $unpaired = Invoke-TerminalAgentAsk $state $id
    if ($unpaired.Held -or $unpaired.Out -notmatch "not presented") { $failures += "with no phone paired ask --agent-question replied $($unpaired.Out)" }

    Note "phone paired, pane shown"
    & $write "$foreignLine`n$phoneLine`n"
    & $restore
    # a hosted runner's desktop takes no SendInput, so it never reads as in use; the gate's interactive session does
    if ([AgtermPhoneInput]::Nudge()) {
        $shown = Invoke-TerminalAgentAsk $state $id
        if ($shown.Held) { $failures += "a question on a pane the window shows on a PC in use was held: $($shown.Out)" }
    } else { Note "SendInput is refused on this desktop: the in-use refusal is left to an interactive session" }

    Note "idle past the inactivity timer"
    & $minimize
    # the timer runs from the last input on this desktop, which the nudges above just made
    $held = Wait-Until { $ask = Invoke-TerminalAgentAsk $state $id; if ($ask.Held) { $ask } } 170
    if (-not $held) { return $failures + "a question was never held once the PC was idle past the inactivity timer" }
    if ((Get-TerminalAskResult $state $held.Id) -ne "pending") { $failures += "the hook's poll does not read the held question as pending" }
    $poller = Start-AskPoller $state $held.Id
    $served = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.open } | Select-Object -First 1
    $listed = Get-StreamSnapshot $state "agtermctl catalog subscribe" @{ version = 1; window = $served.id; activity = $true }
    $session = @($listed.workspaces.sessions) | ? { $_.id -eq $id } | Select-Object -First 1
    if ($session.question.ask.id -ne $held.Id) { $failures += "the phone's activity catalog does not list the held question: $($session | ConvertTo-Json -Compress -Depth 8)" }
    $answer = @{ id = $held.Id; owner = $session.question.ask.owner; button = "yes" } | ConvertTo-Json -Compress
    $answered = Invoke-PhoneCtl $state $null @("question", "answer", "--pane-id", "$($session.question.pane)") $answer
    if ($answered.Code -ne 0) { $failures += "question answer replied $($answered.Code): $($answered.Out)" }
    elseif ((Get-TerminalAskResult $state $held.Id) -ne "answered") { $failures += "the answered question reads $(Get-TerminalAskResult $state $held.Id)" }
    Remove-Job $poller -Force

    Note "cancel"
    $second = Invoke-TerminalAgentAsk $state $id
    if (-not $second.Held) { return $failures + "a second question on the idle PC was not held: $($second.Out)" }
    $cancelled = Invoke-Ctl $state @("ask", "cancel", $second.Id)
    if (-not $cancelled.ok -or (Get-TerminalAskResult $state $second.Id) -ne "cancelled") {
        $failures += "ask cancel of a held question replied $($cancelled | ConvertTo-Json -Compress)"
    }

    Note "a key hands back"
    $third = Invoke-TerminalAgentAsk $state $id
    if (-not $third.Held) { return $failures + "a third question was not held: $($third.Out)" }
    [AgtermWin32]::PostMessageW($pane, 0x0100, [IntPtr]0x41, [IntPtr]::Zero) | Out-Null  # WM_KEYDOWN A
    [AgtermWin32]::PostMessageW($pane, 0x0101, [IntPtr]0x41, [IntPtr]0xC0000001) | Out-Null  # WM_KEYUP
    if (-not (Wait-Until { (Get-TerminalAskResult $state $third.Id) -eq "cancelled" } 10)) {
        $failures += "a key in the pane did not hand the held question back: $(Get-TerminalAskResult $state $third.Id)"
    }

    Note "the PC in use hands back"
    $fourth = Invoke-TerminalAgentAsk $state $id
    if (-not $fourth.Held) { return $failures + "a fourth question was not held: $($fourth.Out)" }
    & $restore
    if (-not [AgtermPhoneInput]::Nudge()) {
        Note "SendInput is refused on this desktop: hand-back on a PC in use is left to an interactive session"
    } elseif (-not (Wait-Until { [AgtermPhoneInput]::Nudge() | Out-Null; (Get-TerminalAskResult $state $fourth.Id) -eq "cancelled" } 15)) {
        $failures += "the held question was not handed back once the PC was in use: $(Get-TerminalAskResult $state $fourth.Id)"
    }
    Save-Snapshot $Shell "phone-held"

    Note "phone removed"
    & $write $foreignLine
    & $minimize
    $gone = Invoke-TerminalAgentAsk $state $id
    if ($gone.Held) { $failures += "a question was held with no phone paired any more: $($gone.Out)" }
    & $restore
    $failures
}

# The docker cases reach the server the way a phone and a remote terminal do: its sshd, published on loopback. The window
# is `$dockerSshName`, so detaching ends a real ssh client; the container's own docker exec only seeds files.
$dockerSshServerBackend = [pscustomobject]@{ Name = $dockerSshName; Prompt = $dockerPrompt; Ctl = $dockerServerBackend.Ctl }
# Write-ContainerKeys replaces the remote's authorized_keys, keeping the window's own ssh key first
function Write-ContainerKeys([string]$Text) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$($dockerSsh.Public)`n$Text"))
    Invoke-InContainer "echo $encoded | base64 -d > `$HOME/.ssh/authorized_keys" | Out-Null
}

$shellPreparations["docker-server-phone-held"] = { param($state) Start-DockerSshRemote $state }
$shellCaseLimits["docker-server-phone-held"] = 480
$shellTeardowns["docker-server-phone-held"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-phone-held"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    Invoke-ServerHeldQuestions $Shell $dockerSshServerBackend { param([string]$Text) Write-ContainerKeys $Text }
}

# --- the simulated iPhone app for docker-server-phone-pair ---

function Add-SshString([IO.MemoryStream]$Stream, [byte[]]$Bytes) {
    $length = [BitConverter]::GetBytes([uint32]$Bytes.Length)
    [Array]::Reverse($length)
    $Stream.Write($length, 0, 4)
    $Stream.Write($Bytes, 0, $Bytes.Length)
}

# New-InviteKey writes the code's ed25519 seed as the unencrypted openssh-key-v1 file ssh.exe reads. The app derives the
# public half from the seed; PowerShell has no ed25519, so the case passes the invite line's, which sshd then checks
# against the seed's signature.
function New-InviteKey([byte[]]$Seed, [byte[]]$Public, [string]$Path) {
    $type = [Text.Encoding]::ASCII.GetBytes("ssh-ed25519")
    $blob = New-Object IO.MemoryStream
    Add-SshString $blob $type; Add-SshString $blob $Public
    $inner = New-Object IO.MemoryStream
    $check = [byte[]](0x2A, 0x2A, 0x2A, 0x2A)
    $inner.Write($check, 0, 4); $inner.Write($check, 0, 4)
    Add-SshString $inner $type; Add-SshString $inner $Public
    Add-SshString $inner ([byte[]]($Seed + $Public)); Add-SshString $inner ([Text.Encoding]::ASCII.GetBytes("ci-phone-invite"))
    for ($pad = 1; $inner.Length % 8; $pad++) { $inner.WriteByte($pad) }
    $body = New-Object IO.MemoryStream
    $magic = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0")
    $body.Write($magic, 0, $magic.Length)
    $none = [Text.Encoding]::ASCII.GetBytes("none")
    Add-SshString $body $none; Add-SshString $body $none; Add-SshString $body ([byte[]]@())
    $one = [byte[]](0, 0, 0, 1); $body.Write($one, 0, 4)
    Add-SshString $body $blob.ToArray(); Add-SshString $body $inner.ToArray()
    $text = [Convert]::ToBase64String($body.ToArray()) -replace '(.{70})', "`$1`n"
    [IO.File]::WriteAllText($Path, "-----BEGIN OPENSSH PRIVATE KEY-----`n$($text.TrimEnd())`n-----END OPENSSH PRIVATE KEY-----`n")
    # Windows OpenSSH refuses a key file anyone but its owner can read
    & icacls.exe $Path /inheritance:r /grant:r "$($runnerUser):F" | Out-Null
}

# Read-PairingCode splits the agterm:// code into its query fields
function Read-PairingCode([string]$Url) {
    $fields = @{}
    foreach ($pair in ([Uri]$Url).Query.TrimStart('?') -split '&') {
        $name, $value = $pair -split '=', 2
        $fields[$name] = [Uri]::UnescapeDataString($value)
    }
    $fields
}

# ConvertTo-Fingerprints turns ssh-keyscan lines into their keys' SHA256 fingerprints
function ConvertTo-Fingerprints([string[]]$Scan) {
    $sha = [Security.Cryptography.SHA256]::Create()
    @($Scan | ? { $_ -and -not $_.StartsWith('#') } | % {
        "SHA256:" + [Convert]::ToBase64String($sha.ComputeHash([Convert]::FromBase64String(($_ -split ' ')[2]))).TrimEnd('=')
    })
}

# Get-HostFingerprints scans the ssh server at 127.0.0.1:$Port
function Get-HostFingerprints([string]$Port) { ConvertTo-Fingerprints @(& ssh-keyscan.exe -p $Port 127.0.0.1 2>$null) }

# Complete-PhonePairing starts the phone's login ($Info, stdio redirected here), sends the phone's key, and checks the
# digits it gets back against the pane's prompt before a typed y adds the phone.
function Complete-PhonePairing($Shell, [string]$Id, $Window, [Diagnostics.ProcessStartInfo]$Info) {
    $state = $Shell.State
    $failures = @()
    $Info.UseShellExecute = $false
    $Info.RedirectStandardInput = $Info.RedirectStandardOutput = $Info.RedirectStandardError = $true
    $redeem = [Diagnostics.Process]::Start($Info)
    $redeem.StandardInput.Write("{`"key`": `"$phoneKey`", `"name`": `"$phoneName`"}")
    $redeem.StandardInput.Close()
    $first = $redeem.StandardOutput.ReadLineAsync()
    if (-not $first.Wait(30000) -or $first.Result -notmatch '"confirm"\s*:\s*"(\d{6})"') {
        if (-not $redeem.HasExited) { $redeem.Kill() }
        return @("the phone's login got no digits: $($first.Result) $($redeem.StandardError.ReadToEnd())")
    }
    $digits = $Matches[1]
    $shown = "$($digits.Substring(0, 3)) $($digits.Substring(3))"
    if (-not (Wait-SessionText $state $Id "asks to pair\. Check that the phone shows $shown" 30)) {
        $failures += "the pane does not ask about $shown`: $((Invoke-Ctl $state @("session", "text", "--target", $Id)).result.text)"
    }
    Save-Snapshot $Shell "phone-pair-confirm" $Window

    Note "confirm"
    Invoke-Ctl $state @("session", "type", "--target", $Id, "y`r") | Out-Null
    if (-not (Wait-SessionText $state $Id "added $phoneName" 30)) { $failures += "the pane never said the phone was added" }
    $rest = $redeem.StandardOutput.ReadToEndAsync()
    if (-not $rest.Wait(30000)) { $redeem.Kill(); $failures += "the phone's login did not end after the confirmation" }
    elseif ($rest.Result -notmatch '"added"\s*:\s*true') { $failures += "the redeem did not report the phone added: $($rest.Result)" }
    $failures
}

# docker-server-phone-pair: `phone pair` typed into the server window's pane, the window reaching the server over ssh,
# and the phone played from Windows over the same published sshd: it takes the code (the case reads the --show-code
# text where a camera would read the QR), checks the host key against the code's fingerprints, logs in with the code's
# invite seed and sends the phone's key. The code names the container's port 22, which docker publishes elsewhere, so
# the phone dials the published port as it would through a port forward. The pane's digits must match the redeem's,
# and only the typed y adds the phone.
$shellPreparations["docker-server-phone-pair"] = { param($state) Start-DockerSshRemote $state }
$shellCaseLimits["docker-server-phone-pair"] = 480
$shellTeardowns["docker-server-phone-pair"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-phone-pair"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $state = $Shell.State
    $failures = @()
    $open = Open-ServerWindow $Shell $dockerSshName
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $dockerSshServerBackend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-InContainer "rm -f /tmp/pair.out" | Out-Null

    Note "pair"
    # tee keeps the code's text for the phone; pair only needs stdin to be the terminal
    Invoke-Ctl $state @("session", "type", "--target", $id, "`$HOME/.local/bin/agtermctl phone pair --address 127.0.0.1 --show-code | tee /tmp/pair.out`r") | Out-Null
    if (-not (Wait-SessionText $state $id "Scan this with the agterm app" 30)) {
        return @("phone pair showed no code: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)")
    }
    Save-Snapshot $Shell "phone-pair-qr" $open.Window

    Note "phone scans"
    $url = [regex]::Match((Invoke-InContainer "cat /tmp/pair.out").Out, 'agterm://host\?\S+').Value
    if (-not $url) { return @("no pairing code in pair's output") }
    $code = Read-PairingCode $url
    if ($code.u -ne "agterm" -or $code.c -ne "1" -or -not $code.k) { $failures += "the code is not a confirm invite for agterm: $url" }
    # ssh-keyscan.exe read nothing from the container's mapped port on the gate VM, so the container scans its own sshd
    $scan = @((Invoke-InContainer "ssh-keyscan 127.0.0.1 2>/dev/null").Out -split "`r?`n" | ? { $_ -and -not $_.StartsWith('#') })
    $offered = ConvertTo-Fingerprints $scan
    if (-not ($offered | ? { ($code.fp -split ',') -contains $_ })) {
        return $failures + "the server presents none of the code's fingerprints ($($code.fp)): $($offered -join ' ')"
    }
    $invite = [regex]::Match((Invoke-InContainer "grep 'phone redeem' `$HOME/.ssh/authorized_keys").Out, 'ssh-ed25519 ([A-Za-z0-9+/=]+)').Groups[1].Value
    if (-not $invite) { return $failures + "no invite line in the server's authorized_keys" }
    $blob = [Convert]::FromBase64String($invite)
    $key = Join-Path $Shell.Dir "invite-key"
    New-InviteKey ([Convert]::FromBase64String($code.k)) ([byte[]]$blob[($blob.Length - 32)..($blob.Length - 1)]) $key
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    $scan | % { $_ -replace '^127\.0\.0\.1 ', "[127.0.0.1]:$($dockerSsh.Port) " } | Set-Content $known

    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-T -i `"$key`" -p $($dockerSsh.Port) -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$known`" agterm@127.0.0.1"
    $failures += Complete-PhonePairing $Shell $id $open.Window $info
    # the results upload stops on a file it cannot read, and a private key has no place in it
    Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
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


# --- server-phone-pair: a real Win32-OpenSSH sshd on a GitHub-hosted runner ---

# Enable-RunnerSshd installs and starts the runner's sshd for server-phone-pair, with DefaultShell agterm-sh.exe and
# without the stock `Match Group administrators` block, since the runner's account is an admin and `phone redeem` writes
# only the user's own file (#508). It changes machine state, so it runs only on an ephemeral GitHub-hosted runner.
$runnerSshd = @{ Config = (Join-Path $env:ProgramData "ssh\sshd_config"); Failure = $null }
function Enable-RunnerSshd {
    $runnerSshd.Failure = $null
    if ($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        $runnerSshd.Failure = "the case changes the machine's sshd, so it runs only on a GitHub-hosted runner"
        return
    }
    try {
        if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
            Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 -ErrorAction Stop | Out-Null
        }
        # the first start writes the host keys and the stock config
        Start-Service sshd -ErrorAction Stop
        Stop-Service sshd -ErrorAction Stop
        $lines = Get-Content -LiteralPath $runnerSshd.Config
        $kept = @(); $inAdmins = $false
        foreach ($line in $lines) {
            if ($line -match '^\s*Match\s+Group\s+administrators') { $inAdmins = $true; continue }
            if ($inAdmins -and $line -match '^\s*(Match\s|$)') { $inAdmins = $false }
            if ($inAdmins -and $line -match '^\s*AuthorizedKeysFile\b') { continue }
            $kept += $line
        }
        Set-Content -LiteralPath $runnerSshd.Config $kept -Encoding ascii
        New-Item -Path HKLM:\SOFTWARE\OpenSSH -Force | Out-Null
        New-ItemProperty -Path HKLM:\SOFTWARE\OpenSSH -Name DefaultShell -PropertyType String -Force `
            -Value (Join-Path (Split-Path $ctl) "agterm-sh.exe") | Out-Null
        New-ItemProperty -Path HKLM:\SOFTWARE\OpenSSH -Name DefaultShellCommandOption -PropertyType String -Force -Value "-c" | Out-Null
        Start-Service sshd -ErrorAction Stop
    } catch { $runnerSshd.Failure = "could not start the runner's sshd: $_" }
}

# server-phone-pair: the docker twin's pairing against agterm-server on this runner, the phone logging in to the
# runner's own sshd as the runner's user, whose key's forced command reaches the server's agtermctl through agterm-sh
# and cmd.
$shellPreparations["server-phone-pair"] = { param($state) Save-PhoneKeys; Enable-RunnerSshd; Start-LocalServer $state }
$shellLaunches["server-phone-pair"] = $localServerLaunch
$shellCaseLimits["server-phone-pair"] = 600
$shellTeardowns["server-phone-pair"] = { param($Shell) Stop-LocalServer $Shell; Restore-PhoneKeys }
$shellCases["server-phone-pair"] = {
    param($Shell)
    if ($runnerSshd.Failure) { return @($runnerSshd.Failure) }
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $failures = @()
    Remove-Item -LiteralPath $phoneKeys.File -Force -ErrorAction SilentlyContinue
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $localServerBackend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id

    Note "pair"
    # run straight in the cmd pane: through a PowerShell pipeline its stdin is no console, and pair refuses
    Invoke-Ctl $state @("session", "type", "--target", $id, "`"$($localServer.Ctl)`" phone pair --address 127.0.0.1 --show-code`r") | Out-Null
    if (-not (Wait-SessionText $state $id "Scan this with the agterm app" 30)) {
        return @("phone pair showed no code: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)")
    }
    Save-Snapshot $Shell "server-phone-pair-qr" $open.Window

    Note "phone scans"
    # the code's line wraps at the pane's width and holds no space, so its rows are joined back
    $text = (Invoke-Ctl $state @("session", "text", "--target", $id, "--all")).result.text
    $url = [regex]::Match($text, 'agterm://host\?[\s\S]*?(?=\s*Scan this)').Value -replace '\s', ''
    if (-not $url) { return @("no pairing code in the pane: $text") }
    $code = Read-PairingCode $url
    if ($code.u -ne $runnerUser -or $code.c -ne "1" -or -not $code.k) { $failures += "the code is not a confirm invite for $runnerUser`: $url" }
    $offered = Get-HostFingerprints 22
    if (-not ($offered | ? { ($code.fp -split ',') -contains $_ })) {
        return $failures + "sshd presents none of the code's fingerprints ($($code.fp)): $($offered -join ' ')"
    }
    $line = Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' } | Select-Object -First 1
    if ($line -notlike "restrict,command=`"\`"$($localServer.Ctl)\`" phone redeem *") { $failures += "the invite does not run the server's agtermctl: $line" }
    $invite = [regex]::Match("$line", 'ssh-ed25519 ([A-Za-z0-9+/=]+)').Groups[1].Value
    if (-not $invite) { return $failures + "no invite line in authorized_keys" }
    $blob = [Convert]::FromBase64String($invite)
    $key = Join-Path $Shell.Dir "invite-key"
    New-InviteKey ([Convert]::FromBase64String($code.k)) ([byte[]]$blob[($blob.Length - 32)..($blob.Length - 1)]) $key
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    & ssh-keyscan.exe 127.0.0.1 2>$null | Set-Content $known

    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-T -i `"$key`" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$known`" $runnerUser@127.0.0.1"
    $failures += Complete-PhonePairing $Shell $id $open.Window $info
    # the results upload stops on a file it cannot read, and a private key has no place in it
    Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
    $listed = Invoke-LocalServerCtl @("phone", "list", "--json")
    if ($listed.Code -ne 0 -or -not ((ConvertFrom-PhoneList $listed.Out) | ? { $_.name -eq $phoneName })) {
        $failures += "phone list does not read the paired phone: $($listed.Out)"
    }
    if (Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' }) { $failures += "the invite line outlived the pairing" }
    Save-Snapshot $Shell "server-phone-pair-added" $open.Window
    $failures
}

# --- settings-phone-pair: Settings ▸ Phones on a GitHub-hosted runner's own sshd ---

$addPhoneIds = @{ address = 602; status = 604; caution = 605; renew = 606; copy = 607; done = 608; added = 609; update = 614; stale = 615 }

function Get-AddPhoneControl([IntPtr]$Dialog, [string]$Name) { [AgtermSettings]::GetDlgItem($Dialog, $addPhoneIds[$Name]) }
function Get-AddPhoneText([IntPtr]$Dialog, [string]$Name) { [AgtermSettings]::Text((Get-AddPhoneControl $Dialog $Name)) }

function Push-AddPhoneButton([IntPtr]$Dialog, [string]$Name) {
    [AgtermSettings]::SendMessageW($Dialog, 0x0111, [IntPtr]$addPhoneIds[$Name], [AgtermSettings]::GetDlgItem($Dialog, $addPhoneIds[$Name])) | Out-Null
}

# Copy-AddPhoneCode presses Copy Code until it copies a code other than `$Old`, the one a new code replaces
function Copy-AddPhoneCode([IntPtr]$Dialog, [string]$Old) {
    Wait-Until {
        Push-AddPhoneButton $Dialog "copy"
        $text = "$(Get-Clipboard -Raw)".Trim()
        if ($text -like "agterm://host?*" -and $text -ne $Old) { $text }
    } 30
}

# Invoke-DirectLogin logs a phone in with the direct (unconfirmed) code `$Url` and returns what its login printed
function Invoke-DirectLogin($Shell, [string]$Url) {
    $code = Read-PairingCode $Url
    $line = Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' } | Select-Object -Last 1
    $invite = [regex]::Match("$line", 'ssh-ed25519 ([A-Za-z0-9+/=]+)').Groups[1].Value
    if (-not $invite) { return "no invite line in authorized_keys" }
    $blob = [Convert]::FromBase64String($invite)
    $key = Join-Path $Shell.Dir "invite-key"
    New-InviteKey ([Convert]::FromBase64String($code.k)) ([byte[]]$blob[($blob.Length - 32)..($blob.Length - 1)]) $key
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    & ssh-keyscan.exe 127.0.0.1 2>$null | Set-Content $known
    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-T -i `"$key`" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$known`" $runnerUser@127.0.0.1"
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $redeem = [Diagnostics.Process]::Start($info)
    $redeem.StandardInput.Write("{`"key`": `"$phoneKey`", `"name`": `"$phoneName`"}")
    $redeem.StandardInput.Close()
    $out = $redeem.StandardOutput.ReadToEndAsync()
    $ended = $out.Wait(30000)
    if (-not $ended) { $redeem.Kill() }
    # the results upload stops on a file it cannot read, and a private key has no place in it
    Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
    if (-not $ended) { return "the phone's login did not end" }
    "$($out.Result) $($redeem.StandardError.ReadToEnd())"
}

# settings-phone-pair: Add Phone… in Settings ▸ Phones shows a code without a confirmation step, as on macOS. Its address
# box takes a typed host:port (#752) and Enter makes a code for it; a phone whose key is already on a line agterm did not
# write is refused, and the dialog shows the redeem's reason, read from the refusal row it wrote beside the invite. Show New Code then gives a code
# the phone takes through Copy Code (where a camera would read the QR), logs in to the runner's sshd and is added at once,
# the dialog says so, and Remove takes the phone off the list again.
$shellPreparations["settings-phone-pair"] = { param($state) Save-PhoneKeys; Enable-RunnerSshd }
$shellCaseLimits["settings-phone-pair"] = 300
$shellTeardowns["settings-phone-pair"] = { param($Shell) Restore-PhoneKeys }
$shellCases["settings-phone-pair"] = {
    param($Shell)
    if ($runnerSshd.Failure) {
        Note "skipped: $($runnerSshd.Failure)"
        return @()
    }
    $failures = @()
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $settings = Open-Settings $Shell $window "phones"
    if (-not $settings) { return @("Settings did not open") }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "addPhone"))) { return @("the Phones tab is not shown") }

    Note "add phone: what the phone is paired with comes first (#848)"
    # posted: the explanation is a modal card, so a sent click would wait for it to close
    [AgtermSettings]::PostMessageW($settings, 0x0111, [IntPtr]$settingsIds["addPhone"], (Get-Control $settings "addPhone")) | Out-Null
    $intro = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $intro) { return @("Add Phone showed no explanation first") }
    if ([AgtermWin32]::Visible($Shell.Process.Id, "agterm-add-phone")) { $failures += "Add Phone made a code before Continue" }
    Save-Snapshot $Shell "settings-phone-intro" $intro
    [AgtermSettings]::PostMessageW($intro, 0x0111, [IntPtr]100, [IntPtr]::Zero) | Out-Null  # Continue
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "agterm-add-phone") | Select-Object -First 1 } 10
    if (-not $dialog) { return @("Add Phone did not open") }
    if (-not (Wait-Until { [AgtermSettings]::IsWindowEnabled([AgtermSettings]::GetDlgItem($dialog, $addPhoneIds.copy)) } 30)) {
        return @("Add Phone showed no code: $(Get-AddPhoneText $dialog 'added')")
    }
    Save-Snapshot $Shell "settings-phone-qr" $dialog

    Note "typing an address hides the code until Update QR, which Enter is"
    Set-Clipboard -Value ""
    $first = Copy-AddPhoneCode $dialog ""
    $box = Get-AddPhoneControl $dialog "address"
    [AgtermInput]::SetText($box, "127.0.0.1:22")
    # CBN_EDITCHANGE, which typing sends and WM_SETTEXT does not
    [AgtermSettings]::SendMessageW($dialog, 0x0111, [IntPtr]((5 -shl 16) -bor $addPhoneIds.address), $box) | Out-Null
    if ([AgtermSettings]::IsWindowEnabled((Get-AddPhoneControl $dialog "copy"))) { $failures += "Copy Code stayed enabled for a typed address" }
    if (-not [AgtermWin32]::IsWindowVisible((Get-AddPhoneControl $dialog "stale"))) { $failures += "the typed address left the code up" }
    Save-Snapshot $Shell "settings-phone-typed" $dialog
    [AgtermSettings]::PostMessageW($dialog, 0x0111, [IntPtr]1, [IntPtr]::Zero) | Out-Null  # IDOK, as Enter in the box
    $typed = Wait-Until { $url = Copy-AddPhoneCode $dialog $first; if ($url -and (Read-PairingCode $url).h -eq "127.0.0.1") { $url } } 60
    if (-not $typed) { return $failures + "Update QR made no code for the typed address" }
    if ([AgtermWin32]::IsWindowVisible((Get-AddPhoneControl $dialog "stale"))) { $failures += "the new code is still hidden" }
    Save-Snapshot $Shell "settings-phone-address" $dialog

    Note "a refused phone: the dialog says why"
    [IO.File]::AppendAllText($phoneKeys.File, "$phoneKey foreign-phone`n")
    $refusedLogin = Invoke-DirectLogin $Shell $typed
    if ($refusedLogin -notmatch "already in authorized_keys") { $failures += "the phone's login was not refused for its foreign line: $refusedLogin" }
    if (-not (Wait-Until { (Get-AddPhoneText $dialog "caution") -match "already in authorized_keys" } 15)) {
        $failures += "Add Phone does not show the refusal: $(Get-AddPhoneText $dialog 'status') $(Get-AddPhoneText $dialog 'caution')"
    }
    Save-Snapshot $Shell "settings-phone-refused" $dialog
    # sshd runs the redeem without AGTERM_STATE_DIR, so its line is in the default state directory's log
    $hostLog = Join-Path $env:USERPROFILE ".local\state\agterm-win\agterm-win.log"
    $logged = if (Test-Path -LiteralPath $hostLog) { Get-Content -LiteralPath $hostLog | Select-String "phone redeem: .*outcome=refused" } else { $null }
    if (-not $logged) { $failures += "agterm-win.log has no refused redeem line" }
    $kept = @(Get-Content -LiteralPath $phoneKeys.File | ? { $_ -notmatch 'foreign-phone' })
    [IO.File]::WriteAllText($phoneKeys.File, (($kept + "") -join "`n"))
    Push-AddPhoneButton $dialog "renew"
    if (-not (Copy-AddPhoneCode $dialog $typed)) { return $failures + "Show New Code after the refusal made no code" }

    Note "phone scans"
    Set-Clipboard -Value ""
    Push-AddPhoneButton $dialog "copy"
    $url = Wait-Until { $text = "$(Get-Clipboard -Raw)".Trim(); if ($text -like "agterm://host?*") { $text } } 10
    if (-not $url) { return @("Copy Code put no code on the clipboard") }
    $code = Read-PairingCode $url
    if ($code.u -ne $runnerUser -or $code.c -eq "1" -or -not $code.k) { $failures += "the code is not a direct invite for $runnerUser`: $url" }
    $offered = Get-HostFingerprints 22
    if (-not ($offered | ? { ($code.fp -split ',') -contains $_ })) {
        return $failures + "sshd presents none of the code's fingerprints ($($code.fp)): $($offered -join ' ')"
    }
    $line = Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' } | Select-Object -First 1
    if ($line -notlike "restrict,command=`"\`"$ctl\`" phone redeem *") { $failures += "the invite does not run agterm-win's agtermctl: $line" }
    $invite = [regex]::Match("$line", 'ssh-ed25519 ([A-Za-z0-9+/=]+)').Groups[1].Value
    if (-not $invite) { return $failures + "no invite line in authorized_keys" }
    $blob = [Convert]::FromBase64String($invite)
    $key = Join-Path $Shell.Dir "invite-key"
    New-InviteKey ([Convert]::FromBase64String($code.k)) ([byte[]]$blob[($blob.Length - 32)..($blob.Length - 1)]) $key
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    & ssh-keyscan.exe 127.0.0.1 2>$null | Set-Content $known

    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-T -i `"$key`" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$known`" $runnerUser@127.0.0.1"
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $redeem = [Diagnostics.Process]::Start($info)
    $redeem.StandardInput.Write("{`"key`": `"$phoneKey`", `"name`": `"$phoneName`"}")
    $redeem.StandardInput.Close()
    $out = $redeem.StandardOutput.ReadToEndAsync()
    if (-not $out.Wait(30000)) { $redeem.Kill(); $failures += "the phone's login did not end" }
    elseif ($out.Result -notmatch '"added"\s*:\s*true') { $failures += "the redeem did not report the phone added: $($out.Result) $($redeem.StandardError.ReadToEnd())" }
    Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
    if (-not (Wait-Until { (Get-AddPhoneText $dialog "added") -match "$phoneName was added" } 15)) {
        $failures += "Add Phone does not say the phone was added: $(Get-AddPhoneText $dialog 'added')"
    }
    Save-Snapshot $Shell "settings-phone-added" $dialog
    Push-AddPhoneButton $dialog "done"
    if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($dialog) } 5)) { $failures += "Done did not close Add Phone" }
    if (Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' }) { $failures += "the invite line outlived the pairing" }
    $listed = & $ctl phone list --json 2>&1 | Out-String
    if (-not ((ConvertFrom-PhoneList $listed) | ? { $_.name -eq $phoneName })) { $failures += "phone list does not read the paired phone: $listed" }

    Note "remove"
    $list = Get-Control $settings "phonesList"
    if (-not (Wait-Until { [AgtermSettings]::IsWindowEnabled($list) } 10)) { return $failures + "the Phones list did not show the phone" }
    Save-Snapshot $Shell "settings-phone-listed" $settings
    [AgtermSettings]::SendMessageW($list, 0x0186, [IntPtr]0, [IntPtr]::Zero) | Out-Null  # LB_SETCURSEL
    Send-Notification $settings "phonesList" 1  # LBN_SELCHANGE
    if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "removePhone"))) { $failures += "a picked phone left Remove disabled" }
    Send-Notification $settings "removePhone" 0
    if (-not (Wait-Until { -not [AgtermSettings]::IsWindowEnabled($list) } 10)) { $failures += "the Phones list still lists a phone after Remove" }
    $listed = & $ctl phone list --json 2>&1 | Out-String
    if ((ConvertFrom-PhoneList $listed) | ? { $_.name -eq $phoneName }) { $failures += "Remove left the phone paired: $listed" }
    [AgtermSettings]::PostMessageW($settings, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE
    $failures
}

# --- pair-phone-window: Pair Phone with <server>… in a server window, in both dialog styles ---

$pairPhoneCommand = 98

# Get-PairCard is the open card that has a second button, which the preparing card lacks
function Get-PairCard($Shell, [IntPtr]$Not = [IntPtr]::Zero) {
    [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | ? { $_ -ne $Not -and [AgtermSettings]::GetDlgItem($_, 101) -ne [IntPtr]::Zero } |
        Select-Object -First 1
}

# Start-PhoneLogin logs the phone in with the code on the clipboard; it returns the redeem and the digits it got back
function Start-PhoneLogin($Shell, [string]$Url) {
    $code = Read-PairingCode $Url
    if ($code.u -ne $runnerUser -or $code.c -ne "1" -or -not $code.k) { return @{ Failure = "the code is not a confirm invite for $runnerUser`: $Url" } }
    $offered = Get-HostFingerprints 22
    if (-not ($offered | ? { ($code.fp -split ',') -contains $_ })) { return @{ Failure = "sshd presents none of the code's fingerprints ($($code.fp))" } }
    $line = Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' } | Select-Object -Last 1
    $invite = [regex]::Match("$line", 'ssh-ed25519 ([A-Za-z0-9+/=]+)').Groups[1].Value
    if (-not $invite) { return @{ Failure = "no invite line in authorized_keys" } }
    $blob = [Convert]::FromBase64String($invite)
    $key = Join-Path $Shell.Dir "invite-key"
    New-InviteKey ([Convert]::FromBase64String($code.k)) ([byte[]]$blob[($blob.Length - 32)..($blob.Length - 1)]) $key
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    & ssh-keyscan.exe 127.0.0.1 2>$null | Set-Content $known
    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-T -i `"$key`" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$known`" $runnerUser@127.0.0.1"
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $redeem = [Diagnostics.Process]::Start($info)
    $redeem.StandardInput.Write("{`"key`": `"$phoneKey`", `"name`": `"$phoneName`"}")
    $redeem.StandardInput.Close()
    $first = $redeem.StandardOutput.ReadLineAsync()
    $got = $first.Wait(30000)
    # the results upload stops on a file it cannot read, and a private key has no place in it
    Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
    if (-not $got -or $first.Result -notmatch '"confirm"\s*:\s*"(\d{6})"') {
        if (-not $redeem.HasExited) { $redeem.Kill() }
        return @{ Failure = "the phone's login got no digits: $($first.Result) $($redeem.StandardError.ReadToEnd())" }
    }
    @{ Redeem = $redeem; Digits = $Matches[1] }
}

# Read-PhoneLoginEnd is the rest of the phone's login once the pairing is answered
function Read-PhoneLoginEnd($Login) {
    $rest = $Login.Redeem.StandardOutput.ReadToEndAsync()
    if ($rest.Wait(30000)) { return $rest.Result }
    $Login.Redeem.Kill()
    $null
}

# pair-phone-window: the palette's Pair Phone with <server>… in a window on agterm-server, with the phone logging in to
# the runner's sshd as in server-phone-pair. Each style first says the phone is paired with the server, not the window
# (#848), and Continue goes on (c in the panel). Classic shows the code, the phone's digits and the decline as cards, Terminal
# as ask panels over the window, Add Phone adding the phone; an address typed under the code makes a new code, and
# Copy Code is where a camera would read the QR. The snapshots are the feature's showcase.
$shellPreparations["pair-phone-window"] = { param($state) Save-PhoneKeys; Enable-RunnerSshd; Start-LocalServer $state }
$shellLaunches["pair-phone-window"] = $localServerLaunch
$shellCaseLimits["pair-phone-window"] = 600
$shellTeardowns["pair-phone-window"] = { param($Shell) Stop-LocalServer $Shell; Restore-PhoneKeys }
$shellCases["pair-phone-window"] = {
    param($Shell)
    if ($runnerSshd.Failure) { return @($runnerSshd.Failure) }
    if ($localServer.Failure) { return @($localServer.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $failures = @()
    Remove-Item -LiteralPath $phoneKeys.File -Force -ErrorAction SilentlyContinue
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window

    Note "classic: what is paired, then the code card"
    Invoke-Ctl $state @("dialog", "style", "classic") | Out-Null
    Set-Clipboard -Value ""
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$pairPhoneCommand, [IntPtr]::Zero) | Out-Null
    $intro = Wait-Until { Get-PairCard $Shell } 30
    if (-not $intro) { return @("Pair Phone showed no explanation card") }
    if ([AgtermSettings]::GetDlgItem($intro, 0xFFFC) -ne [IntPtr]::Zero) { return @("Pair Phone made a code before Continue") }
    Save-Snapshot $Shell "pair-phone-classic-intro" $intro
    [AgtermSettings]::PostMessageW($intro, 0x0111, [IntPtr]100, [IntPtr]::Zero) | Out-Null  # Continue
    $card = Wait-Until { Get-PairCard $Shell $intro } 60
    if (-not $card) { return @("Pair Phone showed no code card") }
    if (Get-AskPanel $window) { $failures += "the classic style also drew an ask panel" }
    Save-Snapshot $Shell "pair-phone-classic-code" $card

    Note "classic: an address typed under the code hides it until Update QR"
    $field = [AgtermSettings]::GetDlgItem($card, 0xFFFC)
    if ($field -eq [IntPtr]::Zero) { return $failures + "the code card has no address field" }
    # host:port reaches the server's phone pair as --address and --port (#752)
    [AgtermInput]::SetText($field, "127.0.0.1:22")
    if ([AgtermSettings]::IsWindowEnabled([AgtermSettings]::GetDlgItem($card, 100))) { $failures += "Copy Code stayed enabled for a typed address" }
    Save-Snapshot $Shell "pair-phone-classic-address" $card
    [AgtermSettings]::PostMessageW($card, 0x0111, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # Update QR
    $card = Wait-Until { Get-PairCard $Shell $card } 60
    if (-not $card) { return $failures + "the typed address brought no new code card" }
    Save-Snapshot $Shell "pair-phone-classic-new-code" $card
    [AgtermSettings]::PostMessageW($card, 0x0111, [IntPtr]100, [IntPtr]::Zero) | Out-Null  # Copy Code
    $url = Wait-Until { $text = "$(Get-Clipboard -Raw)".Trim(); if ($text -like "agterm://host?*") { $text } } 10
    if (-not $url) { return $failures + "Copy Code put no code on the clipboard" }
    if ((Read-PairingCode $url).h -ne "127.0.0.1") { $failures += "the new code does not name the address typed: $url" }
    $card = Wait-Until { Get-PairCard $Shell } 10
    if (-not $card) { return $failures + "Copy Code did not bring the code card back" }

    Note "classic: the phone logs in, Decline"
    $login = Start-PhoneLogin $Shell $url
    if ($login.Failure) { return $failures + $login.Failure }
    $confirm = Wait-Until { Get-PairCard $Shell $card } 30
    if (-not $confirm) { return $failures + "the phone's login brought no confirmation card" }
    Save-Snapshot $Shell "pair-phone-classic-confirm" $confirm
    [AgtermSettings]::PostMessageW($confirm, 0x0111, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # Decline
    $end = Read-PhoneLoginEnd $login
    if ($end -match '"added"\s*:\s*true') { $failures += "Decline added the phone: $end" }
    $declined = Wait-Until { Get-PairCard $Shell $confirm } 15
    if (-not $declined) { return $failures + "Decline showed no declined card" }
    Save-Snapshot $Shell "pair-phone-classic-declined" $declined
    [AgtermSettings]::PostMessageW($declined, 0x0111, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # Close
    if (-not (Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 } 10)) { $failures += "Close left a card open" }
    if (Get-Content -LiteralPath $phoneKeys.File -ErrorAction SilentlyContinue | ? { $_ -match 'phone redeem' }) { $failures += "the invite line outlived Close" }

    Note "terminal: the code panel"
    Invoke-Ctl $state @("dialog", "style", "terminal") | Out-Null
    Set-Clipboard -Value ""
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$pairPhoneCommand, [IntPtr]::Zero) | Out-Null
    # c goes once to each panel, the preparing one ignoring it; Copy Code fills the clipboard before it shows the code
    # again, so a code there means no further c, which would show yet another panel
    $pressed = New-Object Collections.Generic.List[IntPtr]
    $url = Wait-Until {
        $text = "$(Get-Clipboard -Raw)".Trim()
        if ($text -like "agterm://host?*") { return $text }
        $next = Get-AskPanel $window
        if ($next -and -not $pressed.Contains($next)) { $pressed.Add($next); Send-Key $next 0x43 }
    } 60
    if (-not $url) { return $failures + "the terminal style's code panel copied no code" }
    if ([AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -ne 0) { $failures += "the terminal style still opened a card" }
    $panel = Wait-Until { $next = Get-AskPanel $window; if ($next -and -not $pressed.Contains($next)) { $next } } 10
    if (-not $panel) { return $failures + "Copy Code did not bring the code panel back" }
    Save-Snapshot $Shell "pair-phone-terminal-code" $window

    Note "terminal: an address typed under the code hides it until Update QR, which Enter is"
    $edit = [AgtermInput]::Child($panel, "Edit")
    if ($edit -eq [IntPtr]::Zero) { return $failures + "the code panel has no address field" }
    [AgtermInput]::SetText($edit, "127.0.0.1:22")
    Send-Key $panel 0x43
    Start-Sleep -Milliseconds 500
    if ((Get-AskPanel $window) -ne $panel) { $failures += "c copied a code hidden by the typed address" }
    Save-Snapshot $Shell "pair-phone-terminal-address" $window
    Set-Clipboard -Value ""
    Send-Key $edit 0x0D
    $pressed = New-Object Collections.Generic.List[IntPtr]
    $pressed.Add($panel)
    $url = Wait-Until {
        $text = "$(Get-Clipboard -Raw)".Trim()
        if ($text -like "agterm://host?*") { return $text }
        $next = Get-AskPanel $window
        if ($next -and -not $pressed.Contains($next)) { $pressed.Add($next); Send-Key $next 0x43 }
    } 60
    if (-not $url) { return $failures + "Update QR in the panel made no code" }
    if ((Read-PairingCode $url).h -ne "127.0.0.1") { $failures += "the panel's new code does not name the address typed: $url" }
    $panel = Wait-Until { $next = Get-AskPanel $window; if ($next -and -not $pressed.Contains($next)) { $next } } 10
    if (-not $panel) { return $failures + "Copy Code did not bring the new code panel back" }
    Save-Snapshot $Shell "pair-phone-terminal-new-code" $window

    Note "terminal: the phone logs in, Add Phone"
    $login = Start-PhoneLogin $Shell $url
    if ($login.Failure) { return $failures + $login.Failure }
    $confirm = Wait-Until { $next = Get-AskPanel $window; if ($next -and $next -ne $panel) { $next } } 30
    if (-not $confirm) { return $failures + "the phone's login brought no confirmation panel" }
    Save-Snapshot $Shell "pair-phone-terminal-confirm" $window
    Send-Key $confirm 0x41
    $end = Read-PhoneLoginEnd $login
    if ($end -notmatch '"added"\s*:\s*true') { $failures += "Add Phone did not add the phone: $end" }
    $added = Wait-Until { $next = Get-AskPanel $window; if ($next -and $next -ne $confirm) { $next } } 15
    if (-not $added) { return $failures + "Add Phone showed no added panel" }
    Save-Snapshot $Shell "pair-phone-terminal-added" $window
    Send-Key $added 0x0D
    if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { $failures += "Enter left the added panel up" }
    $listed = Invoke-LocalServerCtl @("phone", "list", "--json")
    if ($listed.Code -ne 0 -or -not ((ConvertFrom-PhoneList $listed.Out) | ? { $_.name -eq $phoneName })) {
        $failures += "the server's phone list does not read the paired phone: $($listed.Out)"
    }
    $failures
}

# pair-phone-local: Pair Phone with This PC… in the main window pairs with this PC through the runner's sshd, with
# no confirmation step, as Settings ▸ Phones ▸ Add Phone… does; the snapshots are the feature page's local half.
$shellPreparations["pair-phone-local"] = { param($state) Save-PhoneKeys; Enable-RunnerSshd }
$shellCaseLimits["pair-phone-local"] = 300
$shellTeardowns["pair-phone-local"] = { param($Shell) Restore-PhoneKeys }
$shellCases["pair-phone-local"] = {
    param($Shell)
    if ($runnerSshd.Failure) { return @($runnerSshd.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $failures = @()
    Remove-Item -LiteralPath $phoneKeys.File -Force -ErrorAction SilentlyContinue
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    Invoke-Ctl $state @("dialog", "style", "terminal") | Out-Null
    Set-Clipboard -Value ""

    Note "what is paired, then the code panel"
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$pairPhoneCommand, [IntPtr]::Zero) | Out-Null
    $intro = Wait-Until { Get-AskPanel $window } 30
    if (-not $intro) { return @("Pair Phone showed no explanation panel") }
    Save-Snapshot $Shell "pair-phone-local-intro" $window
    # c is Continue here and Copy Code on the code panel, so the loop below goes through both
    $pressed = New-Object Collections.Generic.List[IntPtr]
    $url = Wait-Until {
        $text = "$(Get-Clipboard -Raw)".Trim()
        if ($text -like "agterm://host?*") { return $text }
        $next = Get-AskPanel $window
        if ($next -and -not $pressed.Contains($next)) { $pressed.Add($next); Send-Key $next 0x43 }
    } 60
    if (-not $url) { return @("the code panel copied no code") }
    $panel = Wait-Until { $next = Get-AskPanel $window; if ($next -and -not $pressed.Contains($next)) { $next } } 10
    if (-not $panel) { return @("Copy Code did not bring the code panel back") }
    Save-Snapshot $Shell "pair-phone-local-code" $window

    Note "the phone logs in and is added at once"
    $code = Read-PairingCode $url
    if ($code.u -ne $runnerUser -or $code.c -eq "1" -or -not $code.k) { return @("the code is not a direct invite for $runnerUser`: $url") }
    $line = Get-Content -LiteralPath $phoneKeys.File | ? { $_ -match 'phone redeem' } | Select-Object -First 1
    $invite = [regex]::Match("$line", 'ssh-ed25519 ([A-Za-z0-9+/=]+)').Groups[1].Value
    if (-not $invite) { return @("no invite line in authorized_keys") }
    $blob = [Convert]::FromBase64String($invite)
    $key = Join-Path $Shell.Dir "invite-key"
    New-InviteKey ([Convert]::FromBase64String($code.k)) ([byte[]]$blob[($blob.Length - 32)..($blob.Length - 1)]) $key
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    & ssh-keyscan.exe 127.0.0.1 2>$null | Set-Content $known
    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-T -i `"$key`" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$known`" $runnerUser@127.0.0.1"
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $redeem = [Diagnostics.Process]::Start($info)
    $redeem.StandardInput.Write("{`"key`": `"$phoneKey`", `"name`": `"$phoneName`"}")
    $redeem.StandardInput.Close()
    $out = $redeem.StandardOutput.ReadToEndAsync()
    if (-not $out.Wait(30000)) { $redeem.Kill(); $failures += "the phone's login did not end" }
    elseif ($out.Result -notmatch '"added"\s*:\s*true') { $failures += "the redeem did not report the phone added: $($out.Result)" }
    # the results upload stops on a file it cannot read, and a private key has no place in it
    Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
    $added = Wait-Until { $next = Get-AskPanel $window; if ($next -and $next -ne $panel) { $next } } 15
    if (-not $added) { return $failures + "the added phone showed no panel" }
    Save-Snapshot $Shell "pair-phone-local-added" $window
    Send-Key $added 0x0D
    if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { $failures += "Enter left the added panel up" }
    $failures
}

# --- pair-phone-intro: what Pair Phone pairs with, before any code (#848) ---

# pair-phone-intro: Pair Phone first says what the phone is paired with, the host and not the window, in each place it
# starts: the main window's Pair Phone with This PC… as a card (Classic) and an ask panel (Terminal), a server window's
# Pair Phone with <server>…, which also says the server's pairing is not this PC's, and Settings ▸ Phones ▸ Add Phone.
# Cancel ends each with no code made. It changes no sshd, so it runs on any desktop; the snapshots are #848's.
$shellPreparations["pair-phone-intro"] = { param($state) Start-LocalServer $state }
$shellLaunches["pair-phone-intro"] = $localServerLaunch
$shellCaseLimits["pair-phone-intro"] = 300
$shellTeardowns["pair-phone-intro"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["pair-phone-intro"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $failures = @()
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $noCards = { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 }

    Note "this PC, classic: a card with Continue and Cancel, then Cancel"
    Invoke-Ctl $state @("dialog", "style", "classic") | Out-Null
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$pairPhoneCommand, [IntPtr]::Zero) | Out-Null
    $card = Wait-Until { Get-PairCard $Shell } 15
    if (-not $card) { return @("Pair Phone showed no explanation card") }
    if ([AgtermSettings]::GetDlgItem($card, 0xFFFC) -ne [IntPtr]::Zero) { $failures += "the first card already holds a code's address field" }
    Save-Snapshot $Shell "pair-phone-intro-this-pc" $card
    [AgtermSettings]::PostMessageW($card, 0x0111, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # Cancel
    if (-not (Wait-Until $noCards 10)) { $failures += "Cancel left a card open" }
    Start-Sleep -Milliseconds 500
    if (-not (& $noCards)) { $failures += "Cancel went on to a code" }

    Note "this PC, terminal: an ask panel, Esc cancels"
    Invoke-Ctl $state @("dialog", "style", "terminal") | Out-Null
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$pairPhoneCommand, [IntPtr]::Zero) | Out-Null
    $panel = Wait-Until { Get-AskPanel $window } 15
    if (-not $panel) { return $failures + "Pair Phone showed no explanation panel" }
    Save-Snapshot $Shell "pair-phone-intro-terminal" $window
    Send-Key $panel 0x1B
    if (-not (Wait-Until { -not (Get-AskPanel $window) } 10)) { $failures += "Esc left the explanation panel up" }
    Start-Sleep -Milliseconds 500
    if (Get-AskPanel $window) { $failures += "Esc went on to a code" }

    Note "a server window: the server, not this PC"
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return $failures + $open.Failure }
    $server = $open.Window
    Invoke-Ctl $state @("dialog", "style", "classic") | Out-Null
    [AgtermSettings]::PostMessageW($server, $commandMessage, [IntPtr]$pairPhoneCommand, [IntPtr]::Zero) | Out-Null
    $card = Wait-Until { Get-PairCard $Shell } 15
    if (-not $card) { return $failures + "Pair Phone in the server window showed no explanation card" }
    Save-Snapshot $Shell "pair-phone-intro-server" $card
    [AgtermSettings]::PostMessageW($card, 0x0111, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # Cancel
    if (-not (Wait-Until $noCards 10)) { $failures += "Cancel left the server's card open" }

    Note "Settings ▸ Phones ▸ Add Phone: the same explanation, Cancel opens no Add Phone"
    $settings = Open-Settings $Shell $window "phones"
    if (-not $settings) { return $failures + "Settings did not open" }
    # posted: the explanation is a modal card, so a sent click would wait for it to close
    [AgtermSettings]::PostMessageW($settings, 0x0111, [IntPtr]$settingsIds["addPhone"], (Get-Control $settings "addPhone")) | Out-Null
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if ($card) {
        Save-Snapshot $Shell "pair-phone-intro-settings" $card
        [AgtermSettings]::PostMessageW($card, 0x0111, [IntPtr]101, [IntPtr]::Zero) | Out-Null  # Cancel
        if (-not (Wait-Until $noCards 10)) { $failures += "Cancel left Add Phone's card open" }
        Start-Sleep -Milliseconds 500
        if ([AgtermWin32]::Visible($Shell.Process.Id, "agterm-add-phone")) { $failures += "Cancel still opened Add Phone" }
    } elseif ([AgtermWin32]::Visible($Shell.Process.Id, "agterm-add-phone")) {
        $failures += "Add Phone opened without the explanation"
    } else {
        Note "Add Phone did not open here: $([AgtermSettings]::Text((Get-Control $settings 'phonesNote')))"
    }
    $failures
}

# --- phone-forward: a phone key's localhost forward through Win32-OpenSSH (#626, umputun/agterm#1215) ---
# A phone shows a page on the host's loopback through a direct-tcpip forward on its own ssh login, which the key line's
# options allow. The case plays the phone with a fresh ecdsa key on the runner's sshd: a legacy `restrict,pty` line
# refuses the forward, `phone upgrade --key` rewrites it to the current options and says changed, then current, and the
# forward then reaches a listener on 127.0.0.1 while one to another address is still refused.
$shellPreparations["phone-forward"] = { param($state) Save-PhoneKeys; Enable-RunnerSshd }
$shellCaseLimits["phone-forward"] = 240
$shellTeardowns["phone-forward"] = { param($Shell) Restore-PhoneKeys }

# Test-PhoneForward forwards a free local port through the phone's login to `$Target`:`$Port` and answers what came
# back through it, "" when nothing did.
function Test-PhoneForward([string]$Key, [string]$Known, [string]$Target, [int]$Port, [System.Net.Sockets.TcpListener]$Listener) {
    $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $probe.Start(); $local = $probe.LocalEndpoint.Port; $probe.Stop()
    $info = New-Object Diagnostics.ProcessStartInfo "ssh.exe"
    $info.Arguments = "-N -T -i `"$Key`" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes " +
        "-o `"UserKnownHostsFile=$Known`" -L 127.0.0.1:${local}:${Target}:$Port $runnerUser@127.0.0.1"
    $info.UseShellExecute = $false
    $info.RedirectStandardError = $true
    $ssh = [Diagnostics.Process]::Start($info)
    $errors = $ssh.StandardError.ReadToEndAsync()
    try {
        $client = $null
        Wait-Until { try { $script:forwardClient = [System.Net.Sockets.TcpClient]::new("127.0.0.1", $local); $true } catch { $false } } 20 | Out-Null
        $client = $script:forwardClient; $script:forwardClient = $null
        if (-not $client) { return "" }
        $accepted = if ($Listener) { $Listener.AcceptTcpClientAsync() }
        if ($accepted -and $accepted.Wait(10000)) {
            $served = $accepted.Result.GetStream()
            $bytes = [Text.Encoding]::ASCII.GetBytes("agterm-page-ok")
            $served.Write($bytes, 0, $bytes.Length); $served.Flush(); $accepted.Result.Close()
        }
        $stream = $client.GetStream(); $stream.ReadTimeout = 5000
        $buffer = New-Object byte[] 64
        $read = try { $stream.Read($buffer, 0, $buffer.Length) } catch { 0 }
        $client.Close()
        [Text.Encoding]::ASCII.GetString($buffer, 0, [Math]::Max($read, 0))
    } finally {
        if (-not $ssh.HasExited) { $ssh.Kill() }
        $ssh.WaitForExit(5000) | Out-Null
        if ($errors.Wait(2000) -and $errors.Result) { Note "ssh: $($errors.Result.Trim())" }
    }
}

$shellCases["phone-forward"] = {
    param($Shell)
    if ($runnerSshd.Failure) { return @($runnerSshd.Failure) }
    $failures = @()
    $key = Join-Path $Shell.Dir "phone-key"
    Remove-Item -LiteralPath $key, "$key.pub" -Force -ErrorAction SilentlyContinue
    # a raw command line, so the empty passphrase reaches ssh-keygen whichever way PowerShell passes "" to a native program
    $keygen = New-Object Diagnostics.ProcessStartInfo "ssh-keygen.exe"
    $keygen.Arguments = "-q -t ecdsa -b 256 -N `"`" -f `"$key`""
    $keygen.UseShellExecute = $false
    $made = [Diagnostics.Process]::Start($keygen); $made.WaitForExit(30000) | Out-Null
    & icacls.exe $key /inheritance:r /grant:r "$($runnerUser):F" | Out-Null
    if (-not (Test-Path "$key.pub")) { return @("ssh-keygen wrote no phone key") }
    $public = ((Get-Content -LiteralPath "$key.pub" -Raw).Trim() -split '\s+')[0..1] -join ' '
    $known = Join-Path $Shell.Dir "phone-known-hosts"
    & ssh-keyscan.exe 127.0.0.1 2>$null | Set-Content $known
    $legacy = "restrict,pty $public agterm-phone:6f0c1d2e-3a4b-4c5d-8e9f-0a1b2c3d4e5f:2026-12-15:forward-phone"
    New-Item -ItemType Directory -Force (Split-Path $phoneKeys.File) | Out-Null
    [IO.File]::WriteAllText($phoneKeys.File, "$foreignLine`n$legacy`n")
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    try {
        Note "a legacy line refuses the forward"
        if ((Test-PhoneForward $key $known "127.0.0.1" $port $null) -match "agterm-page-ok") { $failures += "a restrict,pty line forwarded to the loopback" }

        Note "phone upgrade"
        $env:AGTERM_STATE_DIR = $Shell.State
        try {
            $first = (& $ctl phone upgrade --key $public 2>&1 | Out-String).Trim()
            $second = (& $ctl phone upgrade --key $public 2>&1 | Out-String).Trim()
            $stranger = (& $ctl phone upgrade --key "ecdsa-sha2-nistp256 $phoneKeyBlob" 2>&1 | Out-String).Trim()
        } finally { Remove-Item Env:AGTERM_STATE_DIR }
        if ($first -ne "changed") { $failures += "the first phone upgrade answered '$first'" }
        if ($second -ne "current") { $failures += "a second phone upgrade answered '$second'" }
        if ($stranger -notmatch "not a paired phone") { $failures += "phone upgrade of an unpaired key answered '$stranger'" }
        $lines = Get-Content -LiteralPath $phoneKeys.File
        if ($lines -notcontains $foreignLine) { $failures += "phone upgrade lost the line agterm did not write" }
        $upgraded = $lines | ? { $_ -match 'forward-phone' } | Select-Object -First 1
        if ($upgraded -notlike "restrict,pty,port-forwarding,permitopen=*$public agterm-phone:*") { $failures += "the upgraded line reads: $upgraded" }

        Note "the upgraded line forwards to the loopback only"
        $through = Test-PhoneForward $key $known "127.0.0.1" $port $listener
        if ($through -notmatch "agterm-page-ok") { $failures += "the upgraded phone line did not forward to 127.0.0.1:$port (got '$through')" }
        if ((Test-PhoneForward $key $known "192.0.2.10" 80 $null) -match "agterm-page-ok") { $failures += "the phone line forwarded beyond the loopback" }
    } finally {
        $listener.Stop()
        Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
    }
    $failures
}

# phone-theme (#756, upstream umputun/agterm#1251): a phone's presentation snapshot carries no look while Settings ▸ Phones ▸
# Use this terminal's theme on phones is off, the theme the terminal draws once Save turns it on, a theme change after,
# and none again once it is off. Settings is the one window Dialog style leaves alone, so one style's snapshots cover it.
$shellPreparations["phone-theme"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}, "appearance": {"theme": "Atom One Light"}}'
}
$shellTeardowns["phone-theme"] = { param($Shell) Stop-LiveDaemons $Shell }
$shellCases["phone-theme"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint
    $hello = @{ version = 1; kinds = @("status", "appearance"); mode = "mirror" }
    $look = { (Get-StreamSnapshot $state "agtermctl zmx present $id" $hello).appearance }
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()

    Note "off: the phone keeps its own look"
    $off = & $look
    if ($off.background -or $off.foreground -or @($off.palette).Count) { $failures += "the switch is off but a phone gets a look: $($off | ConvertTo-Json -Compress)" }

    Note "on"
    $settings = Open-Settings $Shell $window "phones"
    if (-not $settings) { return $failures + "Settings did not open" }
    if (-not [AgtermWin32]::IsWindowVisible((Get-Control $settings "phonesTheme"))) { return $failures + "the Phones tab shows no theme switch" }
    if ([AgtermSettings]::SendMessageW((Get-Control $settings "phonesTheme"), 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero) -ne [IntPtr]::Zero) {  # BM_GETCHECK
        $failures += "the theme switch is on by default"
    }
    Save-Snapshot $Shell "phone-theme-off" $settings
    Set-Check $settings "phonesTheme" $true
    Save-Snapshot $Shell "phone-theme-on" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + "Save did not close Settings" }
    if ((Get-Saved $state).phonesUseTheme -ne $true) { $failures += "native.json does not keep phonesUseTheme" }
    $on = & $look
    $palette = @($on.palette)
    if ($on.background -ne "#f9f9f9" -or $on.foreground -ne "#2a2c33" -or $on.cursor -ne "#bbbbbb" -or $palette.Count -ne 16 -or
        $palette[4] -ne "#2f5af3" -or $on.cursorStyle -ne "block" -or $null -ne $on.cursorBlink) {
        $failures += "a phone does not get Atom One Light: $($on | ConvertTo-Json -Compress)"
    }

    Note "a theme change reaches the phone"
    Invoke-Ctl $state @("theme", "set", "Atom One Dark", "--always-dark", "off") | Out-Null
    $dark = & $look
    if ($dark.background -ne "#21252b") { $failures += "a phone does not get Atom One Dark after theme set: $($dark | ConvertTo-Json -Compress)" }

    Note "off again withdraws the look"
    $settings = Open-Settings $Shell $window "phones"
    if (-not $settings) { return $failures + "Settings did not open again" }
    Set-Check $settings "phonesTheme" $false
    if (-not (Close-Settings $settings $true)) { return $failures + "Save did not close Settings" }
    $withdrawn = & $look
    if ($withdrawn.background -or @($withdrawn.palette).Count) { $failures += "turning the switch off left a phone the look: $($withdrawn | ConvertTo-Json -Compress)" }
    $failures
}
