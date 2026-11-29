# Attention navigation steps only through blocked and completed sessions, from Navigate and agtermctl, and Mark for
# Attention on an idle row gives it a completed status. Dot-sourced by shell-cases.ps1 after palette-cases.ps1 and
# sidebar-menu-cases.ps1, whose Run-Command, Open-RowMenu and Choose-MenuItem it uses.

$shellCases["attention-navigation"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $a = New-PowerShellSession $state @("--name", "a")
    $b = New-PowerShellSession $state @("--name", "b")
    $c = New-PowerShellSession $state @("--name", "c")
    if (-not ($a -and $b -and $c)) { return @("session new failed") }
    Get-SessionNodes $state | ? { @($a, $b, $c) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 3 } 10)) { return @("the window did not settle on three sessions") }
    Invoke-Ctl $state @("session", "status", "active", "--target", $b) | Out-Null
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $c) | Out-Null
    Invoke-Ctl $state @("session", "select", "--target", $a) | Out-Null
    $failures = @()

    Note "Navigate > Next Attention Session"
    if (-not (Run-Command $window "next attention" "Next Attention Session")) { return @("the command palette has no Next Attention Session") }
    if (-not (Wait-Until { (Get-Active $state).id -eq $c } 5)) { $failures += "Next Attention Session selected '$((Get-Active $state).name)', not the blocked c" }

    Note "row menu > Mark for Attention"
    $menu = Open-RowMenu $Shell $window 0
    if (-not $menu) { return $failures + "a right click on the session row opened no menu" }
    if (-not (Choose-MenuItem $Shell $menu "Mark for Attention")) { return $failures + "the idle row's menu has no Mark for Attention" }
    if (-not (Wait-Until { (Get-Node $state $a).status -eq "completed" } 5)) { $failures += "Mark for Attention left a '$((Get-Node $state $a).status)'" }
    $menu = Open-RowMenu $Shell $window 2
    if ($menu) {
        if ([AgtermWin32]::MenuTitles($menu) -contains "Mark for Attention") { $failures += "the blocked row's menu offers Mark for Attention" }
        Send-Escape $menu
    }

    Note "agtermctl session go"
    Invoke-Ctl $state @("session", "select", "--target", $c) | Out-Null
    $next = Invoke-Ctl $state @("session", "go", "--to", "next-attention")
    if ($next.result.id -ne $a) { $failures += "session go next-attention from c went to '$($next.result.id)', not the marked a" }
    $previous = Invoke-Ctl $state @("session", "go", "--to", "prev-attention")
    if ($previous.result.id -ne $c) { $failures += "session go prev-attention from a went to '$($previous.result.id)', not the blocked c" }
    $failures
}
