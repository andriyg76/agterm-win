# The harness seeds native.json, so opt an isolated instance into first launch.
$shellPreparations["welcome-terminal"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"interface":{"dialogStyle":"terminal"}}'
}
# A profile from before 0.49.2 that skipped the hooks: the agents step done under its first ID.
$shellPreparations["welcome-update"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"lastOnboardingStep":1,"installAgentHooks":false}'
}

# Dismiss-WelcomeScreen waits for the next onboarding screen in either dialog style, snapshots it as `$Name`, answers
# its cancel button (Skip or Not now) and waits for native.json to save `$Step` or later (a step with nothing to offer
# passes on at once).
function Dismiss-WelcomeScreen($Shell, [string]$Name, [int]$Step) {
    $window = Get-ShellWindow $Shell
    if ($Shell.TerminalStyle) {
        $panel = Wait-Until { Get-AskPanel $window } 30
        if (-not $panel) { return "no $Name panel" }
        Save-Snapshot $Shell $Name $window
        # the next screen takes the same panel at once, so the saved step, not the panel, says the answer landed
        Send-Key $panel 0x1B
    } else {
        $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 30
        if (-not $card) { return "no $Name card" }
        Save-Snapshot $Shell $Name $card
        [AgtermWin32]::PostMessageW($card, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($card) } 5)) { return "$Name card stayed open" }
    }
    if (-not (Wait-Until {
        (Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json).lastOnboardingStep -ge $Step
    } 5)) { return "$Name did not save step $Step" }
}

# A profile whose hooks agterm keeps up to date is not asked about them, only about the system step.
$shellPreparations["welcome-hooks-on"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"lastOnboardingStep":1,"installAgentHooks":true}'
}
foreach ($welcomeCase in "welcome-classic", "welcome-terminal", "welcome-update", "welcome-hooks-on") {
    $shellLaunches[$welcomeCase] = @{ CaseWaits = $true; Environment = { @{ AGTERM_TEST_HOOKS = "welcome" } } }
    $shellCases[$welcomeCase] = {
        param($Shell)
        $env:AGTERM_TEST_HOOKS = "welcome"
        try {
            if ((& $ctl test-hooks | ConvertFrom-Json).enabled -notcontains "welcome") { return @("missing welcome hook") }
        } finally { Remove-Item Env:AGTERM_TEST_HOOKS }
        $case = Split-Path $Shell.Dir -Leaf
        $Shell | Add-Member -Force TerminalStyle ($case -eq "welcome-terminal")
        # the system screen offers only what is not on yet, so a machine with both on already gets no screen
        $agtermClsid = "{5C270304-1889-451F-BBC7-67FB692348ED}"
        $terminalBefore = (Get-ItemProperty 'HKCU:\Console\%%Startup' -EA 0).DelegationTerminal
        $linksCommand = (Get-ItemProperty 'HKCU:\Software\Classes\agterm.ssh\shell\open\command' -EA 0).'(default)'
        $bothOn = $terminalBefore -eq $agtermClsid -and $linksCommand -eq "`"$exe`" --url `"%1`""
        if ($case -ne "welcome-hooks-on") {
            Note "the agent hooks and skill first (a new profile, or one that skipped them before 0.49.2)"
            $failure = Dismiss-WelcomeScreen $Shell "$case-agents" 2
            if ($failure) { return @($failure) }
        }
        if ($bothOn) {
            Note "agterm is already the default terminal and opens ssh:// links: the system step passes without a screen"
            if (-not (Wait-Until {
                (Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json).lastOnboardingStep -eq 3
            } 10)) { return @("the system step did not pass by itself") }
        } else {
            Note "then the default terminal and ssh:// links, once"
            $failure = Dismiss-WelcomeScreen $Shell "$case-system" 3
            if ($failure) { return @($failure) }
        }
        $saved = Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json
        if ($case -eq "welcome-hooks-on") {
            # the system step leaves the hooks a profile has
            if ($saved.installAgentHooks -ne $true) { return @("the system step turned hooks off") }
        } elseif ($saved.installAgentHooks -ne $false) { return @("skip did not persist") }
        $terminalAfter = (Get-ItemProperty 'HKCU:\Console\%%Startup' -EA 0).DelegationTerminal
        if ($terminalBefore -ne $agtermClsid -and $terminalAfter -eq $agtermClsid) { return @("an isolated instance registered the default terminal") }
    }
}

