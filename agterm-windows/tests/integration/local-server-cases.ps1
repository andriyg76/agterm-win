# local-server (#428): agterm-server from the zip windows.yml packs from the same commit, installed into a home the
# case owns (AGTERM_SERVER_HOME) and reached through the server's own agterm-sh.exe as the remotes.conf record
# `[remote.local-server] cmd = '"…\agterm-sh.exe" --state-dir "…" -c {cmd}'`, as sshd runs its DefaultShell (#608, #637), so a server window's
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
        $localServer.State = Join-Path $serverHome ".local\state\agterm-win"
        $localServer.Ctl = Join-Path $serverHome ".local\bin\agtermctl.exe"
        $new = Join-Path $serverHome ".local\lib\agterm-server.new"
        New-Item -ItemType Directory -Force $new | Out-Null
        Expand-Archive -LiteralPath (LocalServerZip) -DestinationPath $new -Force

        $ErrorActionPreference = "Continue"
        $variables = @{ AGTERM_SERVER_HOME = $serverHome } + $Environment
        $saved = @{}
        foreach ($key in $variables.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $variables[$key]) }
        try { $install = (& (Join-Path $new "agterm-server.exe") install 2>&1 | Out-String).Trim(); $code = $LASTEXITCODE }
        finally { foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) } }
        Set-Content (Join-Path (Split-Path $state) "server-install.txt") $install
        Note "local server install exited $code"
        if ($code -ne 0) { throw "agterm-server install exited $code`: $install" }

        $config = Join-Path $state "config"
        New-Item -ItemType Directory -Force $config | Out-Null
        $shim = Join-Path $serverHome ".local\lib\agterm-server\agterm-sh.exe"
        $command = '"' + $shim + '" --state-dir "' + $localServer.State + '" -c {cmd}'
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

# server-holds-state (#637): agterm-win started on the state a running agterm-server serves says so and exits, and the
# server keeps answering on that state's socket.
$shellPreparations["server-holds-state"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-holds-state"] = $localServerLaunch
$shellCaseLimits["server-holds-state"] = 240
$shellTeardowns["server-holds-state"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-holds-state"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $failures = @()
    $version = Invoke-LocalServerCtl @("version")
    if ($version.Code -ne 0 -or $version.Out -notmatch "server: ") { return @("the server does not answer on $($localServer.State): $($version.Out)") }

    Note "agterm-win on the server's state says it is served and exits"
    $saved = [Environment]::GetEnvironmentVariable("AGTERM_STATE_DIR")
    [Environment]::SetEnvironmentVariable("AGTERM_STATE_DIR", $localServer.State)
    try { $second = Start-Process -FilePath $exe -PassThru } finally { [Environment]::SetEnvironmentVariable("AGTERM_STATE_DIR", $saved) }
    $card = Wait-Until { [AgtermWin32]::Visible($second.Id, "#32770") | Select-Object -First 1 } 30
    if (-not $card) {
        $failures += "agterm-win on the server's state showed no card"
    } else {
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "server-holds-state-card" $card
        [AgtermWin32]::PostMessageW($card, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE
    }
    if (-not $second.WaitForExit(15000)) {
        $failures += "agterm-win kept running on the server's state"
        Stop-Process -Id $second.Id -Force -ErrorAction SilentlyContinue
    } elseif ($second.ExitCode -ne 1) { $failures += "agterm-win on the server's state exited $($second.ExitCode)" }
    $log = Join-Path $localServer.State "agterm-win.log"
    if (-not ((Test-Path $log) -and (Select-String -LiteralPath $log -SimpleMatch "agterm-win not starting: agterm-server or another agterm-win already serves" -Quiet))) {
        $failures += "agterm-win.log does not say why it did not start"
    }
    $version = Invoke-LocalServerCtl @("version")
    if ($version.Code -ne 0) { $failures += "the server stopped answering after the refused launch: $($version.Out)" }
    $failures
}

# server-dashboard (#722): a server window's sessions are dashboard cells, each its own terminal, a split's two panes
# included; a click on a card enters that server session
$shellPreparations["server-dashboard"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-dashboard"] = $localServerLaunch
$shellCaseLimits["server-dashboard"] = 300
$shellTeardowns["server-dashboard"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-dashboard"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    if ([AgtermWin32]::IsZoomed($window)) { [AgtermWin32]::ShowWindow($window, 9) | Out-Null }
    $remote = (Get-RemoteWindow $state $localServerName).id
    $ids = @()
    foreach ($name in @("agent-working", "agent-waiting-on-you")) {
        $created = Invoke-Ctl $state @("session", "new", "--window", $remote)
        if (-not $created.ok) { return @("session new on the server window replied $($created | ConvertTo-Json -Compress)") }
        $id = $created.result.id
        if (-not (Wait-SessionText $state $id $localServerPrompt)) { return @("server session $id never reached its prompt") }
        Invoke-Ctl $state @("session", "rename", "--target", $id, $name) | Out-Null
        $ids += $id
    }
    $a, $b = $ids
    $failures = @()
    Invoke-Ctl $state @("session", "split", "--target", $a) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $a).split } 30)) { return @("the server session did not split") }
    Invoke-Ctl $state @("session", "status", "blocked", "--target", $b) | Out-Null

    Note "open"
    $reply = Invoke-Ctl $state @("dashboard", $a, $b, "--window", $remote)
    if (-not $reply.ok -or $reply.result.text) { return @("dashboard on server sessions replied $($reply | ConvertTo-Json -Compress)") }
    $members = @((Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.dashboardMembers) -join ","
    if ($members -ne "$($a):left,$($a):right,$($b):left") { $failures += "dashboardMembers are '$members'" }
    if (-not (Wait-Until { @(Get-Panes $window).Count -eq 3 } 10)) { $failures += "the grid shows $(@(Get-Panes $window).Count) terminals, not 3" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "server-dashboard" $window
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($window, [ref]$client) | Out-Null
    $bar = Get-Bar $window
    $middleY = [int](($bar.Height + $client.Bottom) / 2)
    # three cards lay out 2x2: the blocked session's is the bottom left, its chip in the Blocked color
    if ((Get-OrangeCount $window 0 $middleY ([int]($client.Right / 2)) $client.Bottom) -lt 10) { $failures += "the blocked server session's chip is not in the Blocked color" }

    Note "click"
    Send-Click $window ([int]($client.Right / 4)) ([int](($middleY + $client.Bottom) / 2))
    if (-not (Wait-Until { -not (Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.dashboardMembers } 5)) { $failures += "a click on a server session's card did not enter it" }
    elseif (-not (Wait-Until { (Get-Node $state $b).active } 5)) { $failures += "a click on the blocked server session's card did not select it" }
    Save-Snapshot $Shell "server-dashboard-entered" $window
    Invoke-Ctl $state @("session", "status", "idle", "--target", $b) | Out-Null
    $failures
}

# server-snooze (#796): a server session snoozes in its server window as a local one does: the window hides it, keeps the
# snooze in its view state for the next start, and an unsnooze brings it back; with every one snoozed none stays selected.
# The server itself never hears of it.
$shellPreparations["server-snooze"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-snooze"] = $localServerLaunch
$shellCaseLimits["server-snooze"] = 240
$shellTeardowns["server-snooze"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-snooze"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $remote = (Get-RemoteWindow $state $localServerName).id
    $ids = @()
    foreach ($name in @("server-snooze-kept", "server-snooze-hidden")) {
        $created = Invoke-Ctl $state @("session", "new", "--window", $remote)
        if (-not $created.ok) { return @("session new on the server window replied $($created | ConvertTo-Json -Compress)") }
        $id = $created.result.id
        if (-not (Wait-SessionText $state $id $localServerPrompt)) { return @("server session $id never reached its prompt") }
        Invoke-Ctl $state @("session", "rename", "--target", $id, $name) | Out-Null
        $ids += $id
    }
    $kept, $hidden = $ids
    $view = Wait-Until { Get-SidebarView $window } 10
    if (-not $view) { return @("the server window has no drawn sidebar") }
    $shows = { param([string]$Name) [bool]@(Get-SidebarEntries $view | ? { $_.Name -like "*$Name*" }).Count }
    if (-not (Wait-Until { & $shows "server-snooze-hidden" } 10)) { return @("the server window never showed server-snooze-hidden") }
    $failures = @()

    Note "session snooze on a server session"
    $reply = Invoke-Ctl $state @("session", "snooze", "--for", "1h", "--target", $hidden)
    if (-not $reply.ok) { return @("session snooze on a server session replied $($reply | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { (Get-Node $state $hidden).snoozeEffectiveUntil } 5)) { $failures += "the tree does not read the server session as snoozed" }
    if (-not (Wait-Until { -not (& $shows "server-snooze-hidden") } 5)) { $failures += "the server window still shows the snoozed session" }
    if (-not (& $shows "server-snooze-kept")) { $failures += "the snooze hid the other server session too" }
    $saved = Join-Path $state "windows\remote-$remote-view.json"
    if (-not (Wait-Until { (Test-Path -LiteralPath $saved) -and (Select-String -LiteralPath $saved -SimpleMatch $hidden -Quiet) } 5)) {
        $failures += "the server window's view state does not keep the snooze: $(if (Test-Path -LiteralPath $saved) { Get-Content -Raw -LiteralPath $saved })"
    }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "server-snooze-hidden" $window

    Note "session unsnooze brings it back"
    $reply = Invoke-Ctl $state @("session", "unsnooze", "--target", $hidden)
    if (-not $reply.ok) { $failures += "session unsnooze on a server session replied $($reply | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $hidden).snoozeEffectiveUntil } 5)) { $failures += "the server session still reads as snoozed" }
    if (-not (Wait-Until { & $shows "server-snooze-hidden" } 5)) { $failures += "unsnooze did not bring the server session back" }
    Save-Snapshot $Shell "server-snooze-back" $window

    Note "every server session snoozed: the window shows none of them"
    foreach ($id in $ids) { Invoke-Ctl $state @("session", "snooze", "--for", "1h", "--target", $id) | Out-Null }
    if (-not (Wait-Until { -not (& $shows "server-snooze-kept") -and -not (& $shows "server-snooze-hidden") } 5)) {
        $failures += "snoozing every server session left one in the drawn sidebar"
    }
    if (-not (Wait-Until { -not @($ids | ? { (Get-Node $state $_).active }).Count } 5)) { $failures += "a snoozed server session stayed selected" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "server-snooze-all" $window
    foreach ($id in $ids) { Invoke-Ctl $state @("session", "unsnooze", "--target", $id) | Out-Null }
    if (-not (Wait-Until { & $shows "server-snooze-kept" } 5)) { $failures += "unsnoozing every server session did not bring them back" }
    $failures
}

# server-new-session: a server window's Session ▸ New Session lists the server's own launch profiles, starts one there,
# and its Edit Profiles… opens the server's profiles.properties in a new session there, through the server's %EDITOR%
$shellPreparations["server-new-session"] = { param($state) Start-LocalServer $state -Environment @{ EDITOR = "cmd /k type" } }
$shellLaunches["server-new-session"] = $localServerLaunch
$shellCaseLimits["server-new-session"] = 300
$shellTeardowns["server-new-session"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-new-session"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $remote = (Get-RemoteWindow $state $localServerName).id
    $sessions = { @((Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.workspaces | % { $_.sessions } | ? { $_ }) }
    $failures = @()
    Invoke-Ctl $state @("window", "resize", $remote, "--width", "1000", "--height", "560") | Out-Null

    # Open-NewSession opens Session ▸ New Session in the server window and returns its submenu
    function Open-NewSession {
        $sidebarPts = (Invoke-Ctl $state @("tree", "--window", $remote)).result.tree.sidebarWidth
        $bar = Get-Bar $window $(if ($sidebarPts) { $sidebarPts } else { 220 })
        Send-Click $window (Get-Centre $bar "session") $bar.MenuMiddle
        $file = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
        if (-not $file) { return $null }
        Open-Submenu $Shell $file "New Session"
    }

    Note "Session > New Session lists the server's profiles"
    $menu = Wait-Until { $m = Open-NewSession; if ($m -and ([AgtermWin32]::MenuTitles($m) -contains "Default Profile")) { $m } elseif ($m) { Send-Escape $m; Send-Escape $m; $null } } 30
    if (-not $menu) { return @("the server window's Session > New Session never listed the server's profiles") }
    $titles = @([AgtermWin32]::MenuTitles($menu) | ? { $_ })
    Save-ScreenSnapshot $Shell "server-new-session-menu"
    if ($titles[-1] -ne "Edit Profiles…") { $failures += "New Session ends with '$($titles[-1])', not Edit Profiles…" }
    $before = (& $sessions).Count
    if (-not (Choose-MenuItem $Shell $menu $titles[0])) { return $failures + "New Session has no $($titles[0])" }
    # the catalog this window mirrors carries no profile, so the server's own tree answers which one started
    $serverProfiles = { @(((Invoke-LocalServerCtl @("tree", "--json")).Out | ConvertFrom-Json).result.tree.workspaces | % { $_.sessions } | ? { $_ } | % { $_.profile }) }
    $started = Wait-Until { if ((& $sessions).Count -gt $before -and ((& $serverProfiles) -contains $titles[0])) { $true } } 30
    if (-not $started) { $failures += "picking $($titles[0]) started no session of that profile on the server" }

    Note "Edit Profiles… edits the server's profiles.properties there"
    $menu = Open-NewSession
    if (-not $menu) { return $failures + "Session > New Session did not open again" }
    if (-not (Choose-MenuItem $Shell $menu "Edit Profiles…")) { return $failures + "New Session has no Edit Profiles…" }
    $editor = Wait-Until { & $sessions | ? { $_.name -eq "profiles.properties" } | Select-Object -First 1 } 30
    if (-not $editor) { return $failures + "Edit Profiles… started no profiles.properties session on the server" }
    if (-not (Wait-SessionText $state $editor.id "profiles.properties: agterm-win's launch profiles")) {
        $failures += "the editor session shows: $((Invoke-Ctl $state @("session", "text", "--target", $editor.id)).result.text)"
    }
    Save-Snapshot $Shell "server-edit-profiles" $window
    $failures
}
