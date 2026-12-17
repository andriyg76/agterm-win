# Clear Status (#76): the command palette's Clear Status (Session > Clear Status) clears the selected session's status, and a
# row with a status offers Clear Status in its menu while an idle one does not. Dot-sourced by shell-cases.ps1 after
# attention-cases.ps1, whose Run-Command, Open-RowMenu and Choose-MenuItem it uses.

$shellCases["clear-status"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $a = New-PowerShellSession $state @("--name", "a")
    $b = New-PowerShellSession $state @("--name", "b")
    if (-not ($a -and $b)) { return @("session new failed") }
    Get-SessionNodes $state | ? { @($a, $b) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 2 } 10)) { return @("the window did not settle on two sessions") }
    Invoke-Ctl $state @("session", "select", "--target", $a) | Out-Null
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $a) | Out-Null
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $b) | Out-Null
    $failures = @()

    Note "Session > Clear Status from the command palette"
    if (-not (Run-Command $window "clear status" "Clear Status")) { return @("the command palette has no Clear Status") }
    if (-not (Wait-Until { @("idle", "", $null) -contains (Get-Node $state $a).status } 5)) { $failures += "Clear Status left the selected a '$((Get-Node $state $a).status)'" }
    if ((Get-Node $state $b).status -ne "blocked") { $failures += "Clear Status reached b too: '$((Get-Node $state $b).status)'" }

    Note "row menu > Clear Status"
    $menu = Open-RowMenu $Shell $window 1
    if (-not $menu) { return $failures + "a right click on b's row opened no menu" }
    Save-Snapshot $Shell "clear-status-row-menu"
    if (-not (Choose-MenuItem $Shell $menu "Clear Status")) { return $failures + "the blocked row's menu has no Clear Status" }
    if (-not (Wait-Until { @("idle", "", $null) -contains (Get-Node $state $b).status } 5)) { $failures += "the row's Clear Status left b '$((Get-Node $state $b).status)'" }
    $menu = Open-RowMenu $Shell $window 0
    if ($menu) {
        if ([AgtermWin32]::MenuTitles($menu) -contains "Clear Status") { $failures += "the idle row's menu offers Clear Status" }
        Send-Escape $menu
    }
    $failures
}
