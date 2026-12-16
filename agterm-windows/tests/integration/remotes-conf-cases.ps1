# remotes.conf typed records (#570) on the docker-remote image: an ssh record's forward tunnel, a docker record's
# container made from its create table, and launch profiles naming a record. Dot-sourced by shell-cases.ps1 after
# docker-remote-cases.ps1, whose helpers they use; they need Docker with Linux containers and ssh.exe.

$typedSshName = "agterm-typed-ssh"
$typedDockerName = "agterm-typed-docker"
$createName = "agterm-create"

# Set-ServerChoices answers the first-start and version questions for `$Names` ahead, so no dialog holds the window.
function Set-ServerChoices([string]$State, [string[]]$Names) {
    $launch = ($Names | % { "`"$_`": `"manual`"" }) -join ", "
    Set-Content (Join-Path $State "native.json") "{`"serverLaunch`": {$launch}, `"general`": {`"serverUpdates`": `"replace`"}}"
}

# Get-FreePort is a loopback port nothing listens on now.
function Get-FreePort {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try { $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}

function Get-Url([string]$Url) {
    try { (Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 $Url).Content.Trim() } catch { $null }
}

function Get-RemoteWindow([string]$State, [string]$Name) {
    (Invoke-Ctl $State @("window", "list")).result.windows | ? { $_.remote.host -eq $Name } | Select-Object -First 1
}

# Get-LocalWindowId is the local window: a remote:NAME profile opens there, and an open server window, the active one,
# has no launch profiles.
function Get-LocalWindowId([string]$State) {
    ((Invoke-Ctl $State @("window", "list")).result.windows | ? { -not $_.remote } | Select-Object -First 1).id
}

function Get-ContainerId([string]$Name) {
    $inspect = Invoke-Docker @("inspect", "-f", "{{.Id}} {{.State.Running}}", $Name)
    if ($inspect.Code -eq 0) { $inspect.Out }
}

# docker-remotes-forward: an ssh record's forward holds one tunnel while its window is open: window list reports it running,
# this PC's port reaches the host's loopback service, and closing the window stops it. A remote:NAME launch profile
# opens a plain login shell on the same record.
$shellPreparations["docker-remotes-forward"] = {
    param($state)
    Start-DockerRemote $state -Ssh
    if ($dockerRemote.Failure) { return }
    try {
        $dir = Split-Path $state
        $key = Join-Path $dir "ssh-key"
        $made = (& cmd.exe /d /c "ssh-keygen -q -t ed25519 -C agterm-test -N `"`" -f `"$key`"" 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE) { throw "ssh-keygen exited ${LASTEXITCODE}: $made" }
        $public = (Get-Content "$key.pub" -Raw).Trim()
        $authorized = Invoke-InContainer "mkdir -p .ssh && chmod 700 .ssh && echo '$public' > .ssh/authorized_keys && chmod 600 .ssh/authorized_keys"
        if ($authorized.Code -ne 0) { throw "authorizing the key failed: $($authorized.Out)" }
        $port = ((Invoke-Docker @("port", $dockerRemote.Container, "22/tcp")).Out -split "`n")[0] -replace '^.*:', ''
        if ($port -notmatch '^\d+$') { throw "docker port names no ssh port: $port" }
        $known = Join-Path $dir "ssh-known-hosts"
        $local = Get-FreePort
        $dockerRemote | Add-Member -Force ForwardPort $local
        $record = @"

[remote.$typedSshName]
ssh = 'agterm@127.0.0.1'
args = ['-p', '$port', '-i', '$key', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'UserKnownHostsFile=$known']
forward = ['${local}:8765']
"@
        Add-Content (Join-Path $state "config\remotes.conf") $record
        Set-Content (Join-Path $state "config\profiles.properties") "Typed ssh = remote:$typedSshName`nMissing = remote:no-such-remote`n"
        Set-ServerChoices $state @($typedSshName)
        $served = Invoke-InContainer 'echo forward-570 > $HOME/marker.txt'
        if ($served.Code -ne 0) { throw "writing the marker failed: $($served.Out)" }
        $http = Invoke-Docker @("exec", "-d", "-u", "agterm", "-w", "/home/agterm", $dockerRemote.Container, "python3", "-m", "http.server", "8765", "--bind", "127.0.0.1")
        if ($http.Code -ne 0) { throw "starting the http server failed: $($http.Out)" }
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}
$shellLaunches["docker-remotes-forward"] = @{ Minimized = $true }
$shellCaseLimits["docker-remotes-forward"] = 420
$shellTeardowns["docker-remotes-forward"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-remotes-forward"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $failures = @()
    $url = "http://127.0.0.1:$($dockerRemote.ForwardPort)/marker.txt"
    if (Get-Url $url) { return @("$url answered before any window was open") }

    Note "the record's window starts the tunnel"
    $opened = Invoke-Ctl $state @("window", "remote", "open", $typedSshName)
    if (-not $opened.ok) { return @("window remote open $typedSshName replied $($opened | ConvertTo-Json -Compress)") }
    $forward = Wait-Until { $w = Get-RemoteWindow $state $typedSshName; if ($w.remote.forward.state -eq "running") { $w.remote.forward } } 30
    if (-not $forward) {
        $failures += "window list never read the tunnel running: $((Get-RemoteWindow $state $typedSshName) | ConvertTo-Json -Compress -Depth 5)"
    }
    elseif ("$($forward.pairs)" -ne "$($dockerRemote.ForwardPort):8765") { $failures += "remote.forward.pairs reads $($forward.pairs)" }
    $body = Wait-Until { Get-Url $url } 30
    if ($body -ne "forward-570") { $failures += "$url answered '$body' through the tunnel" }

    Note "a remote:NAME profile opens a login shell on the record"
    $made = Invoke-Ctl $state @("session", "new", "--window", (Get-LocalWindowId $state), "--profile", "Typed ssh")
    if (-not $made.ok) { $failures += "session new --profile 'Typed ssh' replied $($made | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-SessionText $state $made.result.id $dockerPrompt)) {
        $failures += "the profile's session shows no remote prompt: $((Invoke-Ctl $state @("session", "text", "--target", $made.result.id)).result.text)"
    }
    else { Invoke-Ctl $state @("session", "close", "--target", $made.result.id) | Out-Null }
    $missing = Invoke-Ctl $state @("session", "new", "--window", (Get-LocalWindowId $state), "--profile", "Missing")
    if ($missing.ok) { $failures += "a profile naming no record started a session" }
    Save-Snapshot $Shell "docker-remotes-forward"

    Note "closing the window stops the tunnel"
    Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null
    if (-not (Wait-Until { -not (Get-Url $url) } 20)) { $failures += "$url still answers after the window closed" }
    $left = Get-RemoteWindow $state $typedSshName
    if ($left.remote.forward) { $failures += "a closed window still reports a tunnel: $($left.remote.forward | ConvertTo-Json -Compress)" }
    $failures
}

# docker-remotes-create: a docker record with create.image has its container made when the window opens, started again when
# stopped, and replaced by server recreate; a remote:NAME profile on a docker record opens a login shell there.
$shellPreparations["docker-remotes-create"] = {
    param($state)
    Start-DockerRemote $state -NoInstall
    if ($dockerRemote.Failure) { return }
    $tty = Join-Path (Split-Path $state) "docker-tty.exe"
    $dockerRemote | Add-Member -Force Created ("agterm-create-test-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    $records = @"

[defaults.docker]
program = '$tty'
base = 'exec -i'

[remote.$typedDockerName]
docker = '$($dockerRemote.Container)'
args = '-u agterm -w /home/agterm -e XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid'

[remote.$createName]
docker = '$($dockerRemote.Created)'
create.image = '$dockerRemoteImage'
create.user = 'agterm'
create.workdir = '/home/agterm'
create.env = ['XDG_RUNTIME_DIR=/run/user/$dockerRemoteUid']
create.args = ['--hostname', 'agterm-remote', '--privileged', '--cgroupns=private', '--tmpfs', '/run', '--tmpfs', '/run/lock', '--label', 'agterm-remote-test']
"@
    Add-Content (Join-Path $state "config\remotes.conf") $records
    Set-Content (Join-Path $state "config\profiles.properties") "Typed box = remote:$typedDockerName`n"
    Set-ServerChoices $state @($createName)
}
$shellLaunches["docker-remotes-create"] = @{ Minimized = $true }
$shellCaseLimits["docker-remotes-create"] = 600
$shellTeardowns["docker-remotes-create"] = {
    param($Shell)
    if ($dockerRemote.Created) { Invoke-Docker @("rm", "-f", $dockerRemote.Created) | Out-Null }
    Stop-DockerRemote $Shell
}
$shellCases["docker-remotes-create"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $failures = @()
    $name = $dockerRemote.Created

    Note "a remote:NAME profile on a docker record"
    $made = Invoke-Ctl $state @("session", "new", "--window", (Get-LocalWindowId $state), "--profile", "Typed box")
    if (-not $made.ok) { $failures += "session new --profile 'Typed box' replied $($made | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-SessionText $state $made.result.id $dockerPrompt)) {
        $failures += "the profile's session shows no remote prompt: $((Invoke-Ctl $state @("session", "text", "--target", $made.result.id)).result.text)"
    }

    Note "the window creates the missing container"
    if (Get-ContainerId $name) { return @("$name exists before the case") }
    $opened = Invoke-Ctl $state @("window", "remote", "open", $createName)
    if (-not $opened.ok) { return $failures + "window remote open $createName replied $($opened | ConvertTo-Json -Compress)" }
    $first = Wait-Until { $id = Get-ContainerId $name; if ($id -match ' true$') { $id } } 120
    if (-not $first) { return $failures + "the window did not create $name`: $(Invoke-Docker @("ps", "-a", "--filter", "name=$name") | % Out)" }
    $user = Invoke-Docker @("exec", "-u", "agterm", $name, "id", "-un")
    if ($user.Out -ne "agterm") { $failures += "the created container has no agterm user: $($user.Out)" }

    Note "the window asks before installing agterm-server: Cancel installs nothing, Install after a reopen does (#622)"
    $installed = { (Invoke-Docker @("exec", "-u", "agterm", $name, "test", "-e", "/home/agterm/.local/bin/agterm-server")).Code -eq 0 }
    foreach ($answer in @(101, 100)) {  # the card's Cancel, then Install
        $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 120
        if (-not $card) { return $failures + "no install question after $(if ($answer -eq 101) { 'the open' } else { 'Cancel and a reopen' })" }
        if ($answer -eq 101) { Save-Snapshot $Shell "install-question" $card }
        [AgtermWin32]::SendMessageW($card, 0x0466, [IntPtr]$answer, [IntPtr]::Zero) | Out-Null  # the card's click message
        if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($card) } 10)) { return $failures + "the install question stayed up after button $answer" }
        if ($answer -eq 101) {
            if (-not (Wait-Until { (Get-AgtermWinLog $state).Contains("agterm-server is not installed on $createName`: cancel") } 10)) {
                $failures += "the log does not record Cancel"
            }
            if (& $installed) { $failures += "Cancel still installed agterm-server" }
            Invoke-Ctl $state @("window", "remote", "open", $createName) | Out-Null
        }
    }
    $connected = Wait-Until { (Get-RemoteWindow $state $createName).remote.state -eq "connected" } 240
    if (-not $connected) { $failures += "the window over the created container never connected: $((Get-RemoteWindow $state $createName) | ConvertTo-Json -Compress -Depth 5)" }
    Save-Snapshot $Shell "docker-remotes-create"

    Note "a stopped container is started again"
    Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null
    Invoke-Docker @("stop", "-t", "5", $name) | Out-Null
    Invoke-Ctl $state @("window", "remote", "open", $createName) | Out-Null
    $again = Wait-Until { $id = Get-ContainerId $name; if ($id -match ' true$') { $id } } 60
    if (-not $again) { $failures += "the window did not start the stopped $name" }
    elseif ($again -ne $first) { $failures += "starting a stopped container replaced it: $first -> $again" }

    Note "server recreate replaces it"
    $env:AGTERM_STATE_DIR = $state
    try { $recreated = (& $ctl server recreate $createName 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE } finally { Remove-Item Env:AGTERM_STATE_DIR }
    $after = Get-ContainerId $name
    if ($code -ne 0) { $failures += "server recreate exited $code`: $recreated" }
    elseif ($after -notmatch ' true$' -or $after -eq $again) { $failures += "server recreate left $name as '$after' (was '$again')" }
    $env:AGTERM_STATE_DIR = $state
    try { $refused = (& $ctl server recreate $typedDockerName 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE } finally { Remove-Item Env:AGTERM_STATE_DIR }
    if ($code -eq 0 -or $refused -notmatch "create table") { $failures += "server recreate on a record without create exited $code`: $refused" }
    $failures
}
