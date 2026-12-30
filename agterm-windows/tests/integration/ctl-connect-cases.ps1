# ctl-access-denied: an agtermctl that may not open the socket names the refusal. A copy of agtermctl labelled low
# integrity runs at low integrity, whose token may not write up to the socket file, as a sandbox's restricted token may
# not; the message must say access denied, not that agterm is stopped.
$shellCases["ctl-access-denied"] = {
    param($Shell)
    $state = $Shell.State
    $dir = Join-Path ([IO.Path]::GetTempPath()) "agterm-ctl-low-$PID"
    New-Item -ItemType Directory -Force $dir | Out-Null
    try {
        $low = Join-Path $dir "agtermctl.exe"
        Copy-Item $ctl $low
        icacls $low /setintegritylevel Low | Out-Null
        $info = New-Object Diagnostics.ProcessStartInfo $low
        $info.Arguments = "tree"
        $info.UseShellExecute = $false
        $info.RedirectStandardError = $true
        $info.RedirectStandardOutput = $true
        $info.CreateNoWindow = $true
        $info.EnvironmentVariables["AGTERM_STATE_DIR"] = $state
        $process = [Diagnostics.Process]::Start($info)
        $err = $process.StandardError.ReadToEndAsync()
        $null = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) { $process.Kill(); return @("the low-integrity agtermctl did not exit in 15 s") }
        $text = $err.Result.Trim()
        Note "low integrity: exit $($process.ExitCode), '$text'"
        if ($process.ExitCode -eq 0) { return @("the low-integrity agtermctl connected; nothing was refused") }
        if ($text -notmatch "WSAEACCES 10013") { return @("the refusal does not name access denied: '$text'") }
        @()
    } finally {
        Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    }
}
