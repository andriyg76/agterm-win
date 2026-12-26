# ssh:// links (#909): `agterm.exe --url <link>` hands the link to the running agterm and ends, and the running one opens
# a session named after the link that runs ssh; a link carrying an option opens nothing; a Ctrl+click on a printed link
# does the same; Settings > SSH shows the section and keeps Run ssh in. The agent offers are turned off in the seeded
# settings, so no dialog stands in the way, and the host is a closed loopback port, so ssh fails at once and the session
# stays on its error. Dot-sourced by shell-cases.ps1 after link-open-cases.ps1, whose helpers it uses.

$shellPreparations["ssh-link"] = {
    param($state)
    [IO.File]::WriteAllText((Join-Path $state "native.json"), '{"general":{"sshAgentOffers":false}}')
}

# Invoke-SshLink starts `agterm.exe --url $Link` on `$State` and waits for it to end; its exit code, or -1 when it lingers.
function Invoke-SshLink([string]$State, [string]$Link) {
    $env:AGTERM_STATE_DIR = $State
    try { $process = Start-Process -FilePath $exe -ArgumentList "--url `"$Link`"" -PassThru }
    finally { Remove-Item Env:AGTERM_STATE_DIR }
    if (-not $process.WaitForExit(15000)) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        return -1
    }
    $process.ExitCode
}

# Find-SessionNamed is the session node named `$Name`, nil when there is none.
function Find-SessionNamed([string]$State, [string]$Name) {
    @(Get-SessionNodes $State | ? { $_.name -eq $Name }) | Select-Object -First 1
}

$shellCases["ssh-link"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    # a small window, so the snapshots show the session and Settings rather than an empty screen
    Invoke-Ctl $state @("window", "resize", "--width", "900", "--height", "560") | Out-Null
    $failures = @()
    $haveSsh = [bool](Get-Command ssh.exe -ErrorAction SilentlyContinue) -or (Test-Path "$env:SystemRoot\System32\OpenSSH\ssh.exe")
    if (-not $haveSsh) { Note "this runner has no OpenSSH Client: a link offers its install, which the case does not answer" }

    Note "a link handed over from Windows opens a session named after it"
    $code = Invoke-SshLink $state "ssh://nobody@127.0.0.1:1"
    if ($code -ne 0) { $failures += "the --url process ended with $code" }
    if ($haveSsh) {
        $session = Wait-Until { Find-SessionNamed $state "nobody@127.0.0.1:1" } 15
        if (-not $session) { $failures += "no session named nobody@127.0.0.1:1 opened" }
        else {
            # ssh to a closed port fails at once; the pane stays on its error
            $text = Wait-Until { $t = (Invoke-Ctl $state @("session", "text", "--target", $session.id)).result.text; if ($t -match "refused|Press any key") { $t } } 15
            if (-not $text) { $failures += "the session shows no ssh error and no pause" }
            Save-Snapshot $Shell "ssh-link-session"
        }
    }

    Note "a link that would pass ssh an option opens nothing"
    $before = @(Get-SessionNodes $state).Count
    $code = Invoke-SshLink $state "ssh://-oProxyCommand=calc@127.0.0.1"
    if ($code -ne 0) { $failures += "the refused link's process ended with $code" }
    Start-Sleep -Seconds 2
    if (@(Get-SessionNodes $state).Count -ne $before) { $failures += "a link carrying an option opened a session" }

    if ($haveSsh) {
        Note "a Ctrl+click on a printed link opens one too"
        $id = New-PowerShellSession $state
        if (-not $id -or -not (Wait-Prompt $state $id)) { return $failures + @("the session never reached its prompt") }
        $link = "ssh://clicker@127.0.0.1:2"
        Invoke-Ctl $state @("session", "type", "--target", $id, "Clear-Host; '$link'`r") | Out-Null
        $printed = Wait-Until { $t = (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text; $t -and $t.StartsWith($link) } 15
        if (-not $printed) { $failures += "the link never printed on the first row" }
        else {
            $terminal = Get-LargestTerminal $window
            [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
            if (-not (Wait-Until { Find-SessionNamed $state "clicker@127.0.0.1:2" } 15)) { $failures += "a Ctrl+click on $link opened no session" }
        }
    }

    Note "Settings > SSH shows the section and keeps Run ssh in"
    $settings = Open-Settings $Shell $window "ssh"
    if (-not $settings) { return $failures + @("Settings did not open") }
    if (-not (Wait-Until { [AgtermWin32]::IsWindowVisible((Get-Control $settings "sshRunIn")) } 5)) { $failures += "SSH's Run ssh in is not shown" }
    Start-Sleep -Milliseconds 1500
    Save-Snapshot $Shell "ssh-link-settings" $settings
    if ([AgtermWin32]::IsWindowVisible((Get-Control $settings "sshContainer"))) { $failures += "the container field shows for Windows (OpenSSH)" }
    $rows = [int][AgtermSettings]::SendMessageW((Get-Control $settings "sshRunIn"), 0x0146, [IntPtr]::Zero, [IntPtr]::Zero)  # CB_GETCOUNT
    [AgtermSettings]::SendMessageW((Get-Control $settings "sshRunIn"), 0x014E, [IntPtr]($rows - 1), [IntPtr]::Zero) | Out-Null  # CB_SETCURSEL: Docker
    Send-Notification $settings "sshRunIn" 1  # CBN_SELCHANGE
    $field = Get-Control $settings "sshContainer"
    if (-not [AgtermWin32]::IsWindowVisible($field)) { $failures += "picking Docker container left the name field hidden" }
    [AgtermSettings]::SendMessageW($field, 0x000C, [IntPtr]::Zero, "ssh-box") | Out-Null  # WM_SETTEXT
    [AgtermSettings]::PostMessageW($settings, 0x0111, [IntPtr]1, [IntPtr]::Zero) | Out-Null  # IDOK: Save
    if (-not (Wait-Until { (Get-Saved $state).general.sshRunIn -eq "docker:ssh-box" } 10)) {
        $failures += "Save kept sshRunIn $((Get-Saved $state).general.sshRunIn), not docker:ssh-box"
    }
    $failures
}

# ssh-link-agent: with the agent offers on (the default) and Windows' ssh-agent stopped, as on a fresh Windows, a link
# first offers to turn the agent on; Not Now opens the session all the same.
$shellCases["ssh-link-agent"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    Invoke-Ctl $state @("window", "resize", "--width", "900", "--height", "560") | Out-Null
    $agent = Get-Service ssh-agent -ErrorAction SilentlyContinue
    if (-not $agent -or $agent.Status -eq "Running") { Note "skipped: this runner's ssh-agent is $($agent.Status), so no offer comes"; return @() }
    $failures = @()
    Note "a link offers to turn the agent on"
    if ((Invoke-SshLink $state "ssh://agent@127.0.0.1:3") -ne 0) { $failures += "the --url process did not end cleanly" }
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 20
    if (-not $card) { return $failures + @("no agent offer appeared") }
    Start-Sleep -Milliseconds 700
    Save-Snapshot $Shell "ssh-link-agent-offer" $card
    # the card's buttons start at 100 in AppDialog order: Turn On, Not Now
    [AgtermSettings]::SendMessageW([AgtermSettings]::GetDlgItem($card, 101), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # BM_CLICK
    if (-not (Wait-Until { Find-SessionNamed $state "agent@127.0.0.1:3" } 15)) { $failures += "Not Now opened no session" }
    $failures
}

# ssh-agent-missing, -stopped and -running: Settings > SSH > Windows SSH agent as the ssh-agent test hook stands in for
# Windows' agent (#909): no agent on this PC disables the switch and Turn On Agent…, keeps the switch's saved value on
# Save and lets a link open without an offer; a stopped one offers Turn On Agent…; a running one (Windows' service or
# another program on its pipe) keeps the switch on and has nothing to turn on. The machine's ssh-agent service is not
# touched.
foreach ($stand in "missing", "stopped", "running") {
    $shellLaunches["ssh-agent-$stand"] = @{ Environment = [scriptblock]::Create("@{ AGTERM_TEST_HOOKS = 'ssh-agent'; AGTERM_WIN_TEST_SSH_AGENT = '$stand' }") }
}
$sshAgentExpected = @{
    missing = @{ Text = "not installed"; Offers = $false; TurnOn = $false }
    stopped = @{ Text = "turned off"; Offers = $true; TurnOn = $true }
    running = @{ Text = "An SSH agent is running"; Offers = $true; TurnOn = $false }
}

# Test-SshAgentSection opens Settings > SSH on `$Shell` and checks the Windows SSH agent section for `$Stand`; Save
# closes it after a disabled switch was ticked off behind the user's back, which must not reach native.json.
function Test-SshAgentSection($Shell, [string]$Stand) {
    $expected = $sshAgentExpected[$Stand]
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    Invoke-Ctl $state @("window", "resize", "--width", "900", "--height", "560") | Out-Null
    $failures = @()
    $settings = Open-Settings $Shell $window "ssh"
    if (-not $settings) { return @("Settings did not open") }
    $line = Wait-Until { $t = [AgtermSettings]::Text((Get-Control $settings "sshAgentState")); if ($t -match $expected.Text) { $t } } 10
    if (-not $line) { $failures += "the agent's line reads '$([AgtermSettings]::Text((Get-Control $settings 'sshAgentState')))', not '$($expected.Text)'" }
    Start-Sleep -Milliseconds 800
    Save-Snapshot $Shell "ssh-agent-$Stand-settings" $settings
    $offers = Get-Control $settings "sshAgentOffers"
    if ([bool][AgtermSettings]::IsWindowEnabled($offers) -ne $expected.Offers) { $failures += "the offers switch is $(if ($expected.Offers) { 'disabled' } else { 'enabled' })" }
    if ([bool][AgtermSettings]::IsWindowEnabled((Get-Control $settings "sshEnableAgent")) -ne $expected.TurnOn) {
        $failures += "Turn On Agent… is $(if ($expected.TurnOn) { 'disabled' } else { 'enabled' })"
    }
    if ([AgtermSettings]::Text((Get-Control $settings "sshAgentOffers")) -ne "Offer to turn it on and add my key when a link opens") { $failures += "the switch's caption is wrong" }
    if (-not $expected.Offers) {
        [AgtermSettings]::SendMessageW($offers, 0x00F1, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # BM_SETCHECK: off
    }
    [AgtermSettings]::PostMessageW($settings, 0x0111, [IntPtr]1, [IntPtr]::Zero) | Out-Null  # IDOK: Save
    Start-Sleep -Seconds 2
    if (-not $expected.Offers -and (Get-Saved $state).general.sshAgentOffers -eq $false) { $failures += "Save turned the disabled switch's offers off" }
    $failures
}

$shellCases["ssh-agent-missing"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $failures = @(Test-SshAgentSection $Shell "missing")
    $haveSsh = [bool](Get-Command ssh.exe -ErrorAction SilentlyContinue) -or (Test-Path "$env:SystemRoot\System32\OpenSSH\ssh.exe")
    if (-not $haveSsh) { Note "skipped the link: this runner has no ssh"; return $failures }
    Note "a link offers no agent that is not there and opens its session"
    if ((Invoke-SshLink $Shell.State "ssh://noagent@127.0.0.1:4") -ne 0) { $failures += "the --url process did not end cleanly" }
    if (-not (Wait-Until { Find-SessionNamed $Shell.State "noagent@127.0.0.1:4" } 15)) { $failures += "no session opened" }
    if ([AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1) { $failures += "a dialog came up for an agent that is not installed" }
    $failures
}

$shellCases["ssh-agent-stopped"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $failures = @(Test-SshAgentSection $Shell "stopped")
    $haveSsh = [bool](Get-Command ssh.exe -ErrorAction SilentlyContinue) -or (Test-Path "$env:SystemRoot\System32\OpenSSH\ssh.exe")
    if (-not $haveSsh) { Note "skipped the link: this runner has no ssh"; return $failures }
    Note "a link offers to turn the stopped agent on"
    if ((Invoke-SshLink $Shell.State "ssh://stopped@127.0.0.1:5") -ne 0) { $failures += "the --url process did not end cleanly" }
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 20
    if (-not $card) { return $failures + @("no agent offer appeared") }
    [AgtermSettings]::SendMessageW([AgtermSettings]::GetDlgItem($card, 101), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # BM_CLICK: Not Now
    if (-not (Wait-Until { Find-SessionNamed $Shell.State "stopped@127.0.0.1:5" } 15)) { $failures += "Not Now opened no session" }
    $failures
}

$shellCases["ssh-agent-running"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    @(Test-SshAgentSection $Shell "running")
}
