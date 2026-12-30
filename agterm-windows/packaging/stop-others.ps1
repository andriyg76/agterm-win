# agterm-server-win (#610), All users removal: ends the servers and icons other users run from this copy, which removing
# its files would not stop. Each server is first asked through its own control socket (server.stop, which saves first);
# only what is still running after a short wait is ended. Their sessions' zmx programs keep running.
# usage (elevated, by the uninstaller): powershell -File stop-others.ps1 -App "C:\Program Files\agterm-server-win"
param([Parameter(Mandatory)][string]$App)
$ErrorActionPreference = "Continue"
$ctl = Join-Path $App "agtermctl.exe"
# a server or icon an All users update set aside while it ran (name.exe.old-STAMP) is still this copy's
function Ours([string]$name) {
    $path = Join-Path $App $name
    @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and ($_.ExecutablePath -ieq $path -or $_.ExecutablePath -imatch ('^' + [regex]::Escape($path) + '\.old-\d+$')) })
}
$servers = Ours "agterm-server.exe"
foreach ($p in $servers) {
    # the server runs `serve --state-dir DIR`, and its socket follows from that directory as agtermctl derives it
    if ($p.CommandLine -match '--state-dir\s+(?:"([^"]+)"|(\S+))') {
        $env:AGTERM_STATE_DIR = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
        # a server that accepts and never answers must not hold up the removal: 5 s, then it is ended below
        $ask = Start-Process -FilePath $ctl -ArgumentList "server", "stop" -WindowStyle Hidden -PassThru
        if (-not $ask.WaitForExit(5000)) { Stop-Process -Id $ask.Id -Force -ErrorAction SilentlyContinue; "server $($p.ProcessId): no answer in 5 s" }
        else { "server $($p.ProcessId): asked to stop, exit $($ask.ExitCode)" }
        Remove-Item Env:AGTERM_STATE_DIR -ErrorAction SilentlyContinue
    }
}
$until = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $until -and (Ours "agterm-server.exe").Count) { Start-Sleep -Milliseconds 300 }
foreach ($p in (Ours "agterm-server.exe") + (Ours "agterm-server-tray.exe")) {
    "ending $($p.Name) $($p.ProcessId)"
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
