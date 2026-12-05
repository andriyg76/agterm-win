# The control socket answers while a modal dialog waits (#354): the automatic-checks question, opened from main-actor
# work on the second launch, and About, opened from a menu command.
# Dot-sourced by shell-cases.ps1; it reuses updates-cases.ps1's $aboutCommand and Close-UpdateDialog.

$shellPreparations["modal-control"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"updates": {"launchedBefore": true}}'
}
$shellLaunches["modal-control"] = @{
    Environment = { param($state) @{ AGTERM_WIN_UPDATE_CHANNEL = "zip"; AGTERM_WIN_UPDATE_FEED = "file:///C:/agterm-no-feed.json" } }
}

# Invoke-CtlWithin is Invoke-Ctl with a deadline: a reply, or $null when agtermctl has not answered in time
function Invoke-CtlWithin([string]$State, [string[]]$Arguments, [int]$Seconds = 10) {
    $info = New-Object Diagnostics.ProcessStartInfo $ctl
    $info.Arguments = (@($Arguments) + "--json" | ForEach-Object { '"' + $_ + '"' }) -join " "
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.CreateNoWindow = $true
    $info.EnvironmentVariables["AGTERM_STATE_DIR"] = $State
    $process = [Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    if (-not $process.WaitForExit($Seconds * 1000)) { $process.Kill(); return $null }
    try { $output.Result | ConvertFrom-Json } catch { $null }
}

$shellCases["modal-control"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()

    Note "the second launch asks about automatic checks; the socket answers under the question"
    $ask = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 15
    if (-not $ask) { return @("the second launch asked nothing about automatic checks") }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "modal-ask" $ask
    foreach ($command in @(@("version"), @("window", "list"), @("tree"))) {
        $reply = Invoke-CtlWithin $state $command
        if (-not $reply.ok) { $failures += "$($command -join ' ') under the question replied $(if ($reply) { $reply | ConvertTo-Json -Compress } else { 'nothing in 10 s' })" }
    }
    if (-not (Close-UpdateDialog $Shell $ask 101)) { return $failures + @("the question stayed open after Don't Check") }
    $saved = Wait-Until { (Get-Content (Join-Path $state "native.json") -Raw | ConvertFrom-Json).updates.automaticChecks -eq $false } 5
    if (-not $saved) { $failures += "Don't Check left native.json updates $((Get-Content (Join-Path $state "native.json") -Raw | ConvertFrom-Json).updates | ConvertTo-Json -Compress)" }

    Note "About, opened from the menu, leaves the socket answering"
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$aboutCommand, [IntPtr]::Zero) | Out-Null
    $about = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Where-Object { [AgtermWin32]::TextOf($_) -eq "About agterm" } | Select-Object -First 1 } 10
    if (-not $about) { return $failures + @("Help > About opened no About dialog") }
    $reply = Invoke-CtlWithin $state @("version")
    if (-not $reply.ok) { $failures += "version under About replied $(if ($reply) { $reply | ConvertTo-Json -Compress } else { 'nothing in 10 s' })" }
    [AgtermWin32]::PostMessageW($about, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE
    if (-not (Wait-Until { -not ([AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Where-Object { $_ -eq $about }) } 5)) { $failures += "About stayed open after WM_CLOSE" }
    $failures
}
