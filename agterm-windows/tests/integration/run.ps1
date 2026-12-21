# Integration cases against a staged agterm-win folder (scripts/stage.ps1). Each case launches the real window with
# its own state directory: a command window's case reads the terminal's text back through AGTERM_WIN_TEST_SCREEN, a
# full window's case (shell-cases.ps1) drives it with agtermctl. It must run on an interactive desktop: the user's, or
# Windows Sandbox's through sandbox.ps1. Exit 0 when all pass, 1 otherwise.
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Results,
    [ValidateRange(5, 600)][int]$CaseTimeoutSeconds = 60,
    # wildcard names of the cases to run, all when omitted
    [string[]]$Case = @("*"),
    # a pause after every step that changes the window, to watch a case run
    [ValidateRange(0, 30)][double]$StepSeconds = 0
)
$ErrorActionPreference = "Stop"
# `-Case` and loop locals must not share a name: PowerShell treats `$Case` and `$case` as one variable.
$casePatterns = @($Case)
if (-not $casePatterns.Count) { $casePatterns = @("*") }
$exe = Join-Path (Resolve-Path $App) "agterm.exe"
if (-not (Test-Path $exe)) { throw "no agterm.exe in $App" }
New-Item -ItemType Directory -Force $Results | Out-Null
$Results = (Resolve-Path $Results).Path
$fixtures = Join-Path $PSScriptRoot "fixtures"
. (Join-Path $PSScriptRoot "shell-cases.ps1")

function Write-Verdict([string]$Name, [string[]]$Failures, [int]$Seconds) {
    $verdict = if ($Failures) { "FAIL" } else { "PASS" }
    Write-Host ("{0} {1} ({2} s){3}" -f $verdict, $Name, $Seconds, $(if ($Failures) { ": " + ($Failures -join "; ") } else { "" }))
    [pscustomobject]@{ name = $Name; passed = -not $Failures; failures = $Failures; seconds = $Seconds }
}

# ShellCaseSkipReason skips a case on runners where it is known to fail for environmental reasons; see README.md.
function ShellCaseSkipReason([string]$Name) {
    $native = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -ErrorAction SilentlyContinue).PROCESSOR_ARCHITECTURE
    if ($Name -eq "overlay-keys" -and $native -eq "ARM64") {
        return "arm64: Ctrl+W closes the session under a program overlay instead of dismissing the overlay (x64 passes; SendChord/GetFocus on windows-11-arm). Re-enable when fixed."
    }
    if ($Name -in @("docker-remote", "docker-remote-tint-ui", "docker-server-panes", "docker-install-fails", "docker-server-older-asks", "docker-server-suffix-asks", "docker-server-detach", "docker-server-pickers", "docker-server-presentation", "docker-server-click-file", "docker-server-default-folder", "docker-attach-remote", "docker-ssh-remote", "docker-restart-lead", "docker-ssh-logins", "docker-open-timing", "docker-linux-terminal", "docker-linux-probe", "docker-linux-server-start", "docker-linux-server-other", "docker-linux-server-plain", "docker-remote-setup", "docker-remotes-forward", "docker-remotes-create", "docker-server-phone-held", "docker-server-phone-pair")) { return DockerRemoteSkipReason }
    if ($Name -in @("server-panes", "server-detach", "server-pickers", "server-default-folder", "server-phone-held", "server-phone-pair", "pair-phone-window", "pair-phone-intro", "local-server-overlay-program", "local-server-overlay-html", "local-server-status", "attach-remote", "attach-gone", "server-older-asks", "server-suffix-asks", "server-presentation", "server-holds-state", "server-dashboard", "server-snooze", "server-new-session", "server-agent-pause", "server-perf-counters", "server-workspace-filter")) { return LocalServerSkipReason }
    if ($Name -eq "wsl-sim-heal") { return WslSimSkipReason }
    if ($Name -in @("overlay-server-program", "overlay-server-html", "server-status") -and -not $env:AGTERM_WIN_GATE_WSL) {
        return "CI runs overlay-server-disconnected; set AGTERM_WIN_GATE_WSL for full WSL catalog overlay/presentation gates"
    }
    return $null
}

function Write-Skip([string]$Name, [string]$Reason) {
    Write-Host "SKIP $Name`: $Reason"
    [pscustomobject]@{ name = $Name; passed = $true; skipped = $Reason; failures = @() }
}

function Invoke-Case([string]$Name, [string]$Arguments) {
    $dir = Join-Path $Results $Name
    New-Item -ItemType Directory -Force $dir | Out-Null
    $screen = Join-Path $dir "screen.txt"
    $env:AGTERM_STATE_DIR = Join-Path $dir "state"
    $env:AGTERM_WIN_TEST_SCREEN = $screen
    $process = Start-Process -FilePath $exe -ArgumentList $Arguments -PassThru
    $timedOut = -not $process.WaitForExit($CaseTimeoutSeconds * 1000)
    Remove-Item Env:AGTERM_STATE_DIR, Env:AGTERM_WIN_TEST_SCREEN -ErrorAction SilentlyContinue
    if ($timedOut) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    [pscustomobject]@{
        Dir = $dir
        TimedOut = $timedOut
        Screen = if (Test-Path $screen) { Get-Content $screen -Raw -Encoding UTF8 } else { $null }
        Log = $(try { Get-Content (Join-Path $dir "state\agterm-win.log") -Raw -Encoding UTF8 } catch { "" })
    }
}

$cases = @(
    @{ Name = "exit-code"
       Arguments = "-- cmd.exe /d /c echo agterm-native-ok& exit /b 3"
       Ready = "native: started"
       Expect = @("agterm-native-ok", "[process exited with code 3]") },
    @{ Name = "unicode"
       Arguments = "-- powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fixtures\unicode.ps1"
       Ready = "native: started"
       Expect = @(("smoke-" + (-join [char[]](0x043F, 0x0440, 0x0438, 0x0432, 0x0456, 0x0442)) + " " + [char]0x2713),
                  "[process exited with code 0]") }
)

function Test-Selected([string]$Name) { [bool]($casePatterns | ? { $Name -like $_ }) }

$outcomes = foreach ($item in $cases | ? { Test-Selected $_.Name }) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $run = Invoke-Case $item.Name $item.Arguments
    $failures = @()
    if ($run.TimedOut) { $failures += "window did not close within $CaseTimeoutSeconds s" }
    if (-not $run.Log.Contains($item.Ready)) { $failures += "log lacks '$($item.Ready)'" }
    if ($null -eq $run.Screen) { $failures += "no screen.txt" }
    else { foreach ($text in $item.Expect) { if (-not $run.Screen.Contains($text)) { $failures += "screen lacks '$text'" } } }
    $crash = Join-Path $run.Dir "state\crash.log"
    if (Test-Path $crash) { $failures += "crash: " + (Get-Content $crash -Raw).Trim() }
    Write-Verdict $item.Name $failures $clock.Elapsed.TotalSeconds
}
$outcomes = @($outcomes) + @(foreach ($name in @($shellCases.Keys) | ? { Test-Selected $_ }) {
    if ($skip = ShellCaseSkipReason $name) { Write-Skip $name $skip }
    else {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $script:stepSkips = @()
        $failures = @(Invoke-ShellCase $name)
        $outcome = Write-Verdict $name $failures $clock.Elapsed.TotalSeconds
        foreach ($reason in $script:stepSkips) { Write-Host "SKIP $name step: $reason" }
        if ($script:stepSkips) { $outcome | Add-Member skipped ($script:stepSkips -join "; ") }
        $outcome
    }
})
$failed = @($outcomes | ? { -not $_.passed }).Count
Write-Host "$($outcomes.Count - $failed) passed, $failed failed"
$outcomes | ConvertTo-Json -Depth 3 | Set-Content (Join-Path $Results "cases.json") -Encoding UTF8
exit [int]($failed -gt 0)
