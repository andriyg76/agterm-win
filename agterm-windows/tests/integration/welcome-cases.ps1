# The harness seeds native.json, so opt an isolated instance into first launch.
$shellPreparations["welcome-terminal"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"interface":{"dialogStyle":"terminal"}}'
}
foreach ($welcomeCase in "welcome-classic", "welcome-terminal") {
    $shellLaunches[$welcomeCase] = @{ CaseWaits = $true; Environment = { @{ AGTERM_TEST_HOOKS = "welcome" } } }
    $shellCases[$welcomeCase] = {
        param($Shell)
        $env:AGTERM_TEST_HOOKS = "welcome"
        try {
            if ((& $ctl test-hooks | ConvertFrom-Json).enabled -notcontains "welcome") { return @("missing welcome hook") }
        } finally { Remove-Item Env:AGTERM_TEST_HOOKS }
        $window = Get-ShellWindow $Shell
        if ((Split-Path $Shell.Dir -Leaf) -eq "welcome-terminal") {
            $panel = Wait-Until { Get-AskPanel $window } 30
            if (-not $panel) { return @("no welcome panel") }
            Save-Snapshot $Shell "welcome-terminal" $window
            Send-Key $panel 0x1B
            if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { return @("welcome panel stayed open") }
        } else {
            $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 30
            if (-not $card) { return @("no welcome card") }
            Save-Snapshot $Shell "welcome-classic" $card
            [AgtermWin32]::PostMessageW($card, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
            if (-not (Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 } 5)) { return @("welcome card stayed open") }
        }
        if (-not (Wait-Until {
            (Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json).lastOnboardingStep -eq 1
        } 5)) { return @("welcome did not save step 1") }
        $saved = Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json
        if ($saved.installAgentHooks -ne $false) { return @("skip did not persist") }
    }
}
