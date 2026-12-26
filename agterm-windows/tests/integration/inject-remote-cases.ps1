# inject-wsl and inject-ssh (#871, prototype, stage 2): this agterm-win pushes its window to a Linux agterm-server of the
# same build over a transport it opens, and a client on the server's host lists, attaches and types into the pushed
# session. Both run only by hand: they need H2G871_LINUX (a folder with agterm-server, agtermctl, zmx and check.py for
# Linux); inject-ssh also needs H2G871_SSH_KEY and a server reached at 127.0.0.1:2271, whose client check runs there and
# answers through H2G871_SSH_DONE.

function Start-InjectPush($Shell, [string]$Id, [string[]]$Transport) {
    $pushLog = Join-Path $Shell.Dir "inject-push.txt"
    # agtermctl derives the app's socket from AGTERM_STATE_DIR, as Invoke-Ctl does: on Windows it is not <state>\agterm.sock
    $env:AGTERM_STATE_DIR = $Shell.State
    $pushArgs = @("inject", "push", "--id", $Id, "--host", "AZPC", "--interval", "1", "--") + $Transport
    $script:injectPush = Start-Process -FilePath $ctl -ArgumentList ($pushArgs | % { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) `
        -RedirectStandardError $pushLog -RedirectStandardOutput (Join-Path $Shell.Dir "inject-push-out.txt") -PassThru -WindowStyle Hidden
    $started = Wait-Until { (Test-Path $pushLog) -and ((Get-Content $pushLog -Raw) -match "pushing to the server") } 40
    @{ Started = [bool]$started; Log = $pushLog }
}

function Read-InjectChecks([string[]]$Lines) {
    $failures = @()
    foreach ($line in $Lines) {
        try { $check = $line | ConvertFrom-Json } catch { Note "check: $line"; continue }
        Note "check $($check.check): $($check.ok) $(($check.detail | ConvertTo-Json -Compress -Depth 4))"
        if (-not $check.ok) { $failures += "client check $($check.check) failed: $(($check.detail | ConvertTo-Json -Compress -Depth 4))" }
    }
    if (-not $Lines) { $failures += "the client check printed nothing" }
    $failures
}

# New-InjectSession is the PC's own session to push: Live sessions, as every window shown to other hosts needs.
function New-InjectSession($Shell) {
    if ((Invoke-Ctl $Shell.State @("restore", "mode")).result.restore.active -ne "live") { return "this launch is not Live" }
    $id = New-PowerShellSession $Shell.State
    if (-not $id -or -not (Wait-Prompt $Shell.State $id)) { return "the PC's session never reached its prompt" }
    Note "the PC's session: $id"
    Note "windows: $((Invoke-Ctl $Shell.State @("window", "list")).result.windows | ConvertTo-Json -Compress -Depth 4)"
    $null
}

$injectStopPush = { if ($script:injectPush -and -not $script:injectPush.HasExited) { Stop-Process -Id $script:injectPush.Id -Force -ErrorAction SilentlyContinue } }

$shellPreparations["inject-wsl"] = $shellPreparations["restore-live"]
$shellPreparations["inject-ssh"] = $shellPreparations["restore-live"]
$shellCaseLimits["inject-wsl"] = 360
$shellTeardowns["inject-wsl"] = {
    param($Shell)
    & $injectStopPush
    Stop-LiveDaemons $Shell
    if ($script:injectWslServer -and -not $script:injectWslServer.HasExited) { Stop-Process -Id $script:injectWslServer.Id -Force -ErrorAction SilentlyContinue }
    & wsl.exe -d Ubuntu -e sh -c "pkill -f /tmp/h2g-871/agterm-server; sleep 1; rm -rf /tmp/h2g-871" 2>&1 | Out-Null
}
$shellCases["inject-wsl"] = {
    param($Shell)
    if (-not $env:H2G871_LINUX) { Skip-Step "H2G871_LINUX is not set"; return @() }
    if ($why = New-InjectSession $Shell) { return @($why) }
    $linux = (& wsl.exe -d Ubuntu -e wslpath -a $env:H2G871_LINUX | Out-String).Trim()
    Note "a Linux agterm-server of this build in WSL, its own state under /tmp/h2g-871 ($linux)"
    $script = "rm -rf /tmp/h2g-871 && mkdir -p /tmp/h2g-871/xdg /tmp/h2g-871/state && chmod 700 /tmp/h2g-871/xdg && cp $linux/* /tmp/h2g-871/ && " +
        "chmod +x /tmp/h2g-871/agterm-server /tmp/h2g-871/agtermctl /tmp/h2g-871/zmx && XDG_RUNTIME_DIR=/tmp/h2g-871/xdg exec /tmp/h2g-871/agterm-server " +
        "--state-dir /tmp/h2g-871/state --zmx /tmp/h2g-871/zmx --name wsl-871 > /tmp/h2g-871/server.log 2>&1"
    $script:injectWslServer = Start-Process -FilePath "wsl.exe" -ArgumentList @("-d", "Ubuntu", "-e", "sh", "-c", ('"' + $script + '"')) -PassThru -WindowStyle Hidden
    $up = Wait-Until { & wsl.exe -d Ubuntu -e test -S /tmp/h2g-871/state/agterm.sock; $LASTEXITCODE -eq 0 } 40
    if (-not $up) { return @("the WSL agterm-server never served: $((& wsl.exe -d Ubuntu -e cat /tmp/h2g-871/server.log | Out-String).Trim())") }

    Note "agtermctl inject push over wsl.exe"
    $push = Start-InjectPush $Shell "azpc-wsl" @("wsl.exe", "-d", "Ubuntu", "-e", "/tmp/h2g-871/agtermctl", "inject", "accept", "--socket", "/tmp/h2g-871/state/agterm.sock")
    if (-not $push.Started) { return @("inject push did not start: $(Get-Content $push.Log -Raw -ErrorAction SilentlyContinue)") }

    Note "a client in WSL lists the pushed session, attaches its pane through the server and types into it"
    $lines = @(& wsl.exe -d Ubuntu -e python3 -I /tmp/h2g-871/check.py /tmp/h2g-871/state/agterm.sock AZPC 60 2>&1 | % { "$_" })
    $failures = @(Read-InjectChecks $lines)
    Save-Snapshot $Shell "inject-wsl-typed-from-linux"
    $failures += @(Read-InjectServerSide $Shell "wsl")
    $failures
}

# Read-InjectServerSide stops the push and reports what the push and the server logged.
function Read-InjectServerSide($Shell, [string]$Label) {
    & $injectStopPush
    Start-Sleep 2
    Get-Content (Join-Path $Shell.Dir "inject-push.txt") -ErrorAction SilentlyContinue | % { Note "push: $_" }
    if ($Label -eq "wsl") { (& wsl.exe -d Ubuntu -e cat /tmp/h2g-871/server.log | Out-String).Trim() -split "`n" | % { Note "server: $_" } }
    @()
}

$shellCaseLimits["inject-ssh"] = 600
$shellTeardowns["inject-ssh"] = { param($Shell) & $injectStopPush; Stop-LiveDaemons $Shell }
$shellCases["inject-ssh"] = {
    param($Shell)
    if (-not $env:H2G871_SSH_KEY -or -not $env:H2G871_SSH_DONE) { Skip-Step "H2G871_SSH_KEY or H2G871_SSH_DONE is not set"; return @() }
    if ($why = New-InjectSession $Shell) { return @($why) }
    Note "agtermctl inject push over ssh to 127.0.0.1:2271 (the test key's forced command is agtermctl inject accept)"
    $sshArgs = @("ssh.exe", "-T", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL",
        "-o", "ServerAliveInterval=10", "-i", $env:H2G871_SSH_KEY, "-p", "2271", "agt@127.0.0.1")
    $push = Start-InjectPush $Shell "azpc-ssh" $sshArgs
    if (-not $push.Started) { return @("inject push did not start: $(Get-Content $push.Log -Raw -ErrorAction SilentlyContinue)") }
    Set-Content "$env:H2G871_SSH_DONE.ready" "pushing"
    Note "waiting for the client check on the server's host"
    if (-not (Wait-Until { Test-Path $env:H2G871_SSH_DONE } 480)) { return @("the server-side client check never answered") }
    # the server's host may still be writing the file when it appears
    $lines = $null
    Wait-Until { try { $script:lines = @(Get-Content $env:H2G871_SSH_DONE -ErrorAction Stop); $true } catch { $false } } 30 | Out-Null
    $failures = @(Read-InjectChecks $script:lines)
    Save-Snapshot $Shell "inject-ssh-typed-from-linux"
    $failures += @(Read-InjectServerSide $Shell "ssh")
    $failures
}
