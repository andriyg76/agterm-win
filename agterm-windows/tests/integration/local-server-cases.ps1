# local-server (#428): agterm-server-win from the zip windows.yml packs from the same commit, installed into a home the
# case owns (AGTERM_SERVER_HOME) and reached through the server's own agterm-ssh.exe as the remotes.conf record
# `[remote.local-server] cmd = '"…\agterm-ssh.exe" -c {cmd}'`, as sshd runs its DefaultShell (#608), so a server window's
# path runs on any Windows runner, arm64 included, without WSL, Docker or sshd. Dot-sourced by shell-cases.ps1.
# AGTERM_WIN_SERVER_ZIP names the zip, or the folder package-server.ps1 wrote it to; the cases skip without it.

$localServerName = "local-server"
$localServerPrompt = '[A-Za-z]:\\[^\r\n>]*>'
$localServer = [pscustomobject]@{ Home = $null; State = $null; Ctl = $null; Failure = $null }

function LocalServerZip {
    $source = $env:AGTERM_WIN_SERVER_ZIP
    if (-not $source -or -not (Test-Path $source)) { return $null }
    if (Test-Path $source -PathType Leaf) { return (Resolve-Path $source).Path }
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "aarch64" } else { "x86_64" }
    Get-ChildItem $source -Filter "agterm-server-*-windows-$arch.zip" | Select-Object -First 1 -ExpandProperty FullName
}

function LocalServerSkipReason {
    if (-not (LocalServerZip)) { "no agterm-server zip: set AGTERM_WIN_SERVER_ZIP to it or to the folder package-server.ps1 wrote" }
}

function LocalServerHome([string]$state) { Join-Path (Split-Path $state) "server-home" }

# Start-LocalServer unpacks the zip where `agtermctl server install` would and runs its `install`, which starts the
# server detached; the test home keeps it off the user's logon task, Run value and agent hooks. The remote and the
# version policy are seeded so the window connects to this server instead of replacing it with SERVER_RELEASE's.
# `$Environment` is set for the install too, so the server it starts inherits it.
function Start-LocalServer([string]$state, [hashtable]$Settings = @{}, [hashtable]$Environment = @{}) {
    try {
        $serverHome = LocalServerHome $state
        $localServer.Home = $serverHome
        $localServer.State = Join-Path $serverHome ".local\state\agterm-server"
        $localServer.Ctl = Join-Path $serverHome ".local\bin\agtermctl.exe"
        $new = Join-Path $serverHome ".local\lib\agterm-server.new"
        New-Item -ItemType Directory -Force $new | Out-Null
        Expand-Archive -LiteralPath (LocalServerZip) -DestinationPath $new -Force

        $ErrorActionPreference = "Continue"
        $variables = @{ AGTERM_SERVER_HOME = $serverHome } + $Environment
        $saved = @{}
        foreach ($key in $variables.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $variables[$key]) }
        try { $install = (& (Join-Path $new "agterm-server-win.exe") install 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE }
        finally { foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) } }
        Set-Content (Join-Path (Split-Path $state) "server-install.txt") $install
        Note "local server install exited $code"
        if ($code -ne 0) { throw "agterm-server-win install exited $code`: $install" }

        $config = Join-Path $state "config"
        New-Item -ItemType Directory -Force $config | Out-Null
        $shim = Join-Path $serverHome ".local\lib\agterm-server\agterm-ssh.exe"
        $command = '"' + $shim + '" -c {cmd}'
        [IO.File]::WriteAllText((Join-Path $config "remotes.conf"), "# seeded by the local-server cases`n$(Format-Remote -Name $localServerName -Value $command)`n")
        $native = @{ general = @{ serverUpdates = "older" } } + $Settings
        [IO.File]::WriteAllText((Join-Path $state "native.json"), ($native | ConvertTo-Json -Depth 8))
    } catch {
        $localServer.Failure = "preparation: $($_.Exception.Message)"
    }
}

# Stop-LocalServer ends every process running from the home, the server and its zmx daemons, keeps its log and removes it.
function Stop-LocalServer($Shell) {
    if (-not $localServer.Home) { return }
    $root = $localServer.Home.TrimEnd('\') + '\'
    Get-CimInstance Win32_Process | ? { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) } |
        % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $log = Join-Path $localServer.State "agterm-server.log"
    if (Test-Path $log) { Copy-Item $log (Join-Path $Shell.Dir "agterm-server.log") }
    Start-Sleep -Milliseconds 500
    Remove-Item -Recurse -Force $localServer.Home -ErrorAction SilentlyContinue
    $localServer.Home = $localServer.Failure = $null
}

$localServerLaunch = @{ Environment = { param($state) @{ AGTERM_SERVER_HOME = (LocalServerHome $state) } } }

# Invoke-LocalServerCtl runs the server's own agtermctl on the server's socket, as a pane of it would; `$Stdin` is piped in.
function Invoke-LocalServerCtl([string[]]$Arguments, [hashtable]$Environment = @{}, [string]$Stdin) {
    $ErrorActionPreference = "Continue"
    $variables = @{ AGTERM_STATE_DIR = $localServer.State } + $Environment
    $saved = @{}
    foreach ($key in $variables.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $variables[$key]) }
    try {
        $out = if ($Stdin) { ($Stdin | & $localServer.Ctl @Arguments 2>&1 | Out-String).Trim() } else { (& $localServer.Ctl @Arguments 2>&1 | Out-String).Trim() }
    } finally {
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

$localServerBackend = [pscustomobject]@{
    Name = $localServerName
    Prompt = $localServerPrompt
    Ctl = { param([string[]]$Arguments, [hashtable]$Environment = @{}) Invoke-LocalServerCtl $Arguments $Environment }
    Write = {
        param([string]$Name, [byte[]]$Bytes)
        $pages = Join-Path $localServer.Home "pages"
        New-Item -ItemType Directory -Force $pages | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $pages $Name), $Bytes)
        Join-Path $pages $Name
    }
    PaneCtl = { $localServer.Ctl }
    # cmd cannot print an escape, so the pane's line hands the report to PowerShell
    Progress = { param([string]$Report) "powershell -NoProfile -Command `"[Console]::Write([char]27 + ']9;4;$Report' + [char]7)`"" }
    # no double quote, which the server's agtermctl argument would have to carry through PowerShell 5.1
    OverlayProgress = { param([string]$Report) "powershell -NoProfile -Command [Console]::Write([char]27+']9;4;$Report'+[char]7);Start-Sleep 60" }
    # CI builds this server from the branch, so it serves session.progress (#402)
    SessionProgress = $true
    Exists = { param([string]$Path) Test-Path -LiteralPath $Path -PathType Leaf }
    # a line typed into a pane, and what it prints only when the server's shell ran it
    Probe = { param([string]$Nonce) @{ Line = "echo attached-$Nonce on-%COMPUTERNAME%"; Expect = "attached-$Nonce on-$env:COMPUTERNAME" } }
}

function Get-RemoteWindow([string]$State, [string]$Name) {
    (Invoke-Ctl $State @("window", "list")).result.windows | ? { $_.remote.host -eq $Name } | Select-Object -First 1
}

# New-ServerSession makes a session on the remote and waits for its prompt, returning its id or a failure.
function New-ServerSession([string]$State, $Backend) {
    $created = Invoke-Ctl $State @("session", "new", "--remote", $Backend.Name)
    if (-not $created.ok) { return [pscustomobject]@{ Failure = "session new --remote replied $($created | ConvertTo-Json -Compress)" } }
    $id = $created.result.id
    $node = Wait-Until { Get-Node $State $id } 30
    if (-not $node) { return [pscustomobject]@{ Failure = "session $id never showed in the tree" } }
    if ($node.remoteHost -ne $Backend.Name) { return [pscustomobject]@{ Failure = "session $id reads remoteHost '$($node.remoteHost)'" } }
    if (-not (Wait-SessionText $State $id $Backend.Prompt)) {
        return [pscustomobject]@{ Failure = "no prompt in session $id`: $((Invoke-Ctl $State @("session", "text", "--target", $id)).result.text)" }
    }
    [pscustomobject]@{ Id = $id; Failure = $null }
}

# Open-ServerWindow opens the remote's server window and waits for it to connect, returning the window or a failure.
function Open-ServerWindow($Shell, [string]$Name) {
    $opened = Invoke-Ctl $Shell.State @("window", "remote", "open", $Name)
    if (-not $opened.ok) { return [pscustomobject]@{ Failure = "window remote open replied $($opened | ConvertTo-Json -Compress)" } }
    $window = Get-ServerShellWindow $Shell
    if (-not $window) { return [pscustomobject]@{ Failure = "window remote open opened no server window" } }
    if (-not (Wait-Until { (Get-RemoteWindow $Shell.State $Name).remote.state -eq "connected" } 60)) {
        return [pscustomobject]@{ Failure = "$Name did not connect: $((Get-RemoteWindow $Shell.State $Name).remote | ConvertTo-Json -Compress)" }
    }
    [pscustomobject]@{ Window = $window; Failure = $null }
}
