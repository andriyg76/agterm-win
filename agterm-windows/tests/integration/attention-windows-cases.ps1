# attention-across-windows (#810): with Attention navigation crosses windows on, Next Attention Session from a window with
# nothing waiting lands on the blocked session of the other window and brings that window forward. Dot-sourced by
# shell-cases.ps1 after $shellPreparations exists and after window-cases.ps1, whose Get-Windows it uses.
$shellPreparations["attention-across-windows"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"agentStatus": {"attentionNavigationAcrossWindows": true}}'
}
$shellCases["attention-across-windows"] = {
    param($Shell)
    $state = $Shell.State
    $first = Get-ShellWindow $Shell
    if (-not $first) { return @("no shell window") }
    $kept = New-PowerShellSession $state
    if (-not $kept) { return @("no session in the first window") }
    $made = Invoke-Ctl $state @("window", "new", "agents")
    if (-not $made.ok) { return @("window new replied $($made | ConvertTo-Json -Compress)") }
    $agents = $made.result.id
    $blocked = New-PowerShellSession $state @("--window", "agents")
    if (-not $blocked) { return @("session new --window agents made nothing") }
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $blocked) | Out-Null
    Invoke-Ctl $state @("window", "select", (Get-Windows $state | ? { $_.id -ne $agents } | Select-Object -First 1).id) | Out-Null
    Invoke-Ctl $state @("session", "select", "--target", $kept) | Out-Null
    $failures = @()
    # NativeMenu.Command.nextAttention, as the Navigate menu sends it
    [AgtermWin32]::PostMessageW($first, 0x8015, [IntPtr]69, [IntPtr]::Zero) | Out-Null
    $active = { (Get-Windows $state | ? { $_.active }).id }
    if (-not (Wait-Until { (& $active) -eq $agents } 10)) { $failures += "Next Attention Session left window '$(& $active)' in front, not the agents window" }
    $selected = @((Invoke-Ctl $state @("tree", "--window", $agents)).result.tree.workspaces | % { $_.sessions } | ? { $_.active }).id
    if ($selected -ne $blocked) { $failures += "the agents window selects '$selected', not its blocked session" }
    Start-Sleep -Milliseconds 300
    $window = @(Get-LocalShellWindows $Shell) | ? { $_ -ne $first } | Select-Object -First 1
    Save-Snapshot $Shell "attention-across-windows" $window
    $failures
}
