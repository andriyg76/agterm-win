# server-agent-pause (#769): after the SSH agent refuses a login, a server window starts no new login until
# `window remote reconnect` or its notice's Retry. The local agterm-server is reached through a gate in front of its
# agterm-sh.exe: while a marker file exists the gate answers as ssh does when the agent refuses to sign (exit 255, the
# agent's line and the denial), and otherwise runs agterm-sh.exe on the same console and pipes. Dropping the catalog stream
# makes the window log in again, into the gate. Dot-sourced by shell-cases.ps1 after local-server-cases.ps1 and wsl-cases.ps1.

$agentPause = [pscustomobject]@{ Marker = $null; Refusals = $null }

# Set-AgentGate builds the gate into the server's home, where Stop-LocalServer stops it, and routes the remote through it.
function Set-AgentGate([string]$state) {
    $gateDir = Join-Path $localServer.Home "agent-gate"
    New-Item -ItemType Directory -Force $gateDir | Out-Null
    $agentPause.Marker = Join-Path $gateDir "agent-refuses"
    $agentPause.Refusals = Join-Path $gateDir "refusals.txt"
    $csc = @("Framework64", "Framework") | % { Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe" } | ? { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { return "no csc.exe in the .NET Framework folders" }
    $source = @'
using System; using System.Diagnostics; using System.IO;
static class AgentGate {
    // the gate's own path, then the program it fronts, as one Windows command line each
    static string Rest(string line, out string first) {
        line = line.TrimStart();
        int end = line.StartsWith("\"") ? line.IndexOf('"', 1) + 1 : line.IndexOf(' ');
        if (end <= 0 || end >= line.Length) { first = line.Trim('"'); return ""; }
        first = line.Substring(0, end).Trim('"');
        return line.Substring(end);
    }
    static int Main() {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        if (File.Exists(Path.Combine(dir, "agent-refuses"))) {
            try { File.AppendAllText(Path.Combine(dir, "refusals.txt"), DateTime.Now.ToString("HH:mm:ss.fff") + " " + Environment.CommandLine + Environment.NewLine); } catch { }
            Console.Error.WriteLine("sign_and_send_pubkey: signing failed for ED25519 \"agterm-test\" from agent: agent refused operation");
            Console.Error.WriteLine("agterm@localhost: Permission denied (publickey).");
            return 255;
        }
        string gate, program;
        string rest = Rest(Environment.CommandLine, out gate);
        string arguments = Rest(rest, out program);
        var start = new ProcessStartInfo(program, arguments) { UseShellExecute = false };
        using (var process = Process.Start(start)) { process.WaitForExit(); return process.ExitCode; }
    }
}
'@
    $file = Join-Path $gateDir "agent-gate.cs"
    $gate = Join-Path $gateDir "agent-gate.exe"
    [IO.File]::WriteAllText($file, $source)
    $built = (& $csc /nologo /target:exe "/out:$gate" $file 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return "csc exited $LASTEXITCODE`: $built" }
    $shim = Join-Path $localServer.Home ".local\lib\agterm-server\agterm-sh.exe"
    $command = '"' + $gate + '" "' + $shim + '" --state-dir "' + $localServer.State + '" -c {cmd}'
    [IO.File]::WriteAllText((Join-Path $state "config\remotes.conf"), "# seeded by server-agent-pause`n$(Format-Remote -Name $localServerName -Value $command)`n")
}

function Get-AgentRefusals { if (Test-Path $agentPause.Refusals) { @(Get-Content $agentPause.Refusals | ? { $_ }).Count } else { 0 } }

# Stop-CatalogStream ends the window's catalog stream as a dropped connection does: the gate, the agterm-sh.exe it runs and
# the server's agtermctl serving it, which all carry `catalog subscribe` and run from the server's home.
function Stop-CatalogStream {
    $root = $localServer.Home.TrimEnd('\') + '\'
    $stream = @(Get-CimInstance Win32_Process | ? { $_.CommandLine -match 'catalog subscribe' -and $_.ExecutablePath -and
        $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) })
    $stream | % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $stream.Count
}

# Wait-AgentPause drops the stream with the marker present and waits for the window to read paused with its notice up,
# returning the notice bar or a failure.
function Wait-AgentPause($Shell, [IntPtr]$Window, [string]$Label) {
    $state = $Shell.State
    $before = Get-AgentRefusals
    New-Item -ItemType File -Force $agentPause.Marker | Out-Null
    if ((Stop-CatalogStream) -eq 0) { return [pscustomobject]@{ Failure = "no catalog stream ran through the gate to drop" } }
    $paused = Wait-Until { $r = (Get-RemoteWindow $state $localServerName).remote; if ($r.paused -eq $true) { $r } } 30
    if (-not $paused) {
        return [pscustomobject]@{ Failure = "the window never read paused after the agent refused: $((Get-RemoteWindow $state $localServerName).remote | ConvertTo-Json -Compress)" }
    }
    $failures = @()
    if ((Get-AgentRefusals) -le $before) { $failures += "window list reads paused but the gate refused no login" }
    if ($paused.state -ne "disconnected") { $failures += "the paused window reads state '$($paused.state)', not disconnected" }
    $bar = Wait-Until { $b = Get-NoticeBar $Window; if ($b -and [AgtermWin32]::TextOf($b) -match "SSH agent refused to sign a login") { $b } } 10
    if (-not $bar) { return [pscustomobject]@{ Failure = (@($failures) + "no 'SSH agent refused' notice in the server window: '$(Get-NoticeBar $Window | % { [AgtermWin32]::TextOf($_) })'") -join "; " } }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell $Label $Window

    # the point of the hold: the catalog's backoff (1, 2, 5 s) passes without another login reaching the agent
    $refused = Get-AgentRefusals
    Start-Sleep -Seconds 9
    if ((Get-AgentRefusals) -ne $refused) { $failures += "the paused window logged in $((Get-AgentRefusals) - $refused) more time(s) while held" }
    if ((Get-RemoteWindow $state $localServerName).remote.paused -ne $true) { $failures += "the window stopped reading paused on its own" }
    [pscustomobject]@{ Bar = $bar; Failure = $(if ($failures) { $failures -join "; " }) }
}

# Stop-PaneAttaches ends the shell's server pane attaches as a dropped connection does (exit -1), returning how many ran.
function Stop-PaneAttaches($Shell) {
    $all = @(Get-CimInstance Win32_Process)
    $tree = @(); $parents = @($Shell.Process.Id)
    while ($parents.Count) {
        $children = @($all | ? { $_.ParentProcessId -in $parents -and $_.ProcessId -notin $tree.ProcessId })
        $tree += $children; $parents = @($children | % ProcessId)
    }
    $attaches = @($tree | ? { $_.CommandLine -match "'?\battach'? '?agterm-[0-9a-f]{32}\b" })
    $attaches | % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    $attaches.Count
}

# Find-RetryItem opens the row menus of the server window's sidebar from the top until one offers Retry Connection,
# returning that menu still open, or null.
function Find-RetryItem($Shell, [IntPtr]$Window) {
    foreach ($row in 0..4) {
        $menu = Open-RowMenu $Shell $Window $row
        if (-not $menu) { continue }
        if ([AgtermWin32]::MenuTitles($menu) -contains "Retry Connection") { return $menu }
        Send-Escape $menu
        Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768").Count -eq 0 } 5 | Out-Null
    }
    $null
}

function Close-Menu($Shell, [IntPtr]$Menu) {
    Send-Escape $Menu
    Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768").Count -eq 0 } 5 | Out-Null
}

# Wait-AgentResumed waits for the window to log in again, clear paused and connect, after the marker went.
function Wait-AgentResumed($Shell, [IntPtr]$Window, [string]$How, [string]$Label) {
    $state = $Shell.State
    $resumed = Wait-Until { $r = (Get-RemoteWindow $state $localServerName).remote; if ($r.state -eq "connected" -and -not $r.paused) { $r } } 30
    if (-not $resumed) { return @("after $How the window did not connect: $((Get-RemoteWindow $state $localServerName).remote | ConvertTo-Json -Compress)") }
    $failures = @()
    if (-not (Wait-Until { -not ((Get-NoticeBar $Window) | ? { [AgtermWin32]::TextOf($_) -match "SSH agent refused" }) } 10)) {
        $failures += "the 'SSH agent refused' notice stayed after $How"
    }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell $Label $Window
    $failures
}

$shellPreparations["server-agent-pause"] = {
    param($state)
    Start-LocalServer $state
    if (-not $localServer.Failure) {
        $gate = Set-AgentGate $state
        if ($gate) { $localServer.Failure = "could not build the agent gate: $gate" }
    }
}
$shellLaunches["server-agent-pause"] = $localServerLaunch
$shellCaseLimits["server-agent-pause"] = 480
$shellTeardowns["server-agent-pause"] = {
    param($Shell)
    if ($agentPause.Refusals -and (Test-Path $agentPause.Refusals)) { Copy-Item $agentPause.Refusals (Join-Path $Shell.Dir "agent-refusals.txt") }
    Stop-LocalServer $Shell
}
$shellCases["server-agent-pause"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $localServerName
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $remote = (Get-RemoteWindow $state $localServerName).id
    if ((Get-AgentRefusals) -ne 0) { return @("the gate refused a login before the marker was set") }
    Save-Snapshot $Shell "agent-pause-connected" $window
    $failures = @()

    Note "the agent refuses the login after the stream drops: the window pauses"
    $pause = Wait-AgentPause $Shell $window "agent-pause-paused"
    if (-not $pause.Bar) { return @($pause.Failure) }
    if ($pause.Failure) { $failures += $pause.Failure }
    if (@(Get-BarButtons $window $pause.Bar).Count -ne 2) { $failures += "the paused notice does not offer Retry and Open Log" }

    Note "window remote reconnect with the agent signing again"
    Remove-Item -Force $agentPause.Marker
    $reply = Invoke-Ctl $state @("window", "remote", "reconnect", $remote)
    if (-not $reply.ok) { return $failures + "window remote reconnect replied $($reply | ConvertTo-Json -Compress)" }
    $failures += Wait-AgentResumed $Shell $window "window remote reconnect" "agent-pause-reconnected"
    if (-not ((Get-AgtermWinLog $state) -match "logins resumed")) { $failures += "agterm-win.log does not say the logins resumed" }

    Note "the agent refuses again: the notice's Retry resumes"
    $pause = Wait-AgentPause $Shell $window "agent-pause-paused-again"
    if (-not $pause.Bar) { return $failures + $pause.Failure }
    if ($pause.Failure) { $failures += $pause.Failure }
    $buttons = @(Get-BarButtons $window $pause.Bar)
    if ($buttons.Count -ne 2) { return $failures + "the paused notice shows $($buttons.Count) button(s), not Retry and Open Log" }
    Remove-Item -Force $agentPause.Marker
    $height = (Get-ScreenRect $pause.Bar).Bottom - (Get-ScreenRect $pause.Bar).Top
    Click-Bar $pause.Bar ([int](($buttons[0].Left + $buttons[0].Right) / 2)) ([int]($height / 2))
    $failures += Wait-AgentResumed $Shell $window "Retry" "agent-pause-retried"

    Note "Retry Connection, and a server pane that loses its link while the logins are paused (#794)"
    $session = New-ServerSession $state $localServerBackend
    if ($session.Failure) { return $failures + $session.Failure }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).presentation.state -eq "connected" } 30)) {
        return $failures + "the server session's stream never connected: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)"
    }
    $menu = Find-RetryItem $Shell $window
    if (-not $menu) { return $failures + "no row menu of the server window offers Retry Connection" }
    $titles = @([AgtermWin32]::MenuTitles($menu))
    if ($titles.IndexOf("Retry Connection") + 1 -ne $titles.IndexOf("Close Session")) { $failures += "Retry Connection does not sit just before Close Session: $($titles -join ',')" }
    if ([AgtermWin32]::MenuEnabled($menu, "Retry Connection")) { $failures += "Retry Connection is enabled while the stream is connected" }
    Save-ScreenSnapshot $Shell "agent-pause-retry-connection-menu"
    Close-Menu $Shell $menu

    $pause = Wait-AgentPause $Shell $window "agent-pause-paused-with-session"
    if (-not $pause.Bar) { return $failures + $pause.Failure }
    if ($pause.Failure) { $failures += $pause.Failure }
    $refused = Get-AgentRefusals
    if ((Stop-PaneAttaches $Shell) -eq 0) { return $failures + "the server session ran no pane attach to drop" }
    $held = Wait-Until { $s = (Get-Node $state $id).surfaces | ? { $_.kind -eq "left" }; if ($s.reconnect) { $s } } 15
    if (-not $held) { $failures += "the dropped pane never reads waiting to reconnect: $((Get-Node $state $id).surfaces | ConvertTo-Json -Compress)" }
    Start-Sleep -Seconds 9
    if ((Get-AgentRefusals) -ne $refused) { $failures += "the held pane logged in $((Get-AgentRefusals) - $refused) time(s) while the logins were paused" }
    Save-Snapshot $Shell "agent-pause-pane-held" $window
    $menu = Find-RetryItem $Shell $window
    if (-not $menu) { $failures += "the paused window's row menu lost Retry Connection" }
    else {
        if ([AgtermWin32]::MenuEnabled($menu, "Retry Connection")) { $failures += "Retry Connection is enabled while the window's logins are paused" }
        Close-Menu $Shell $menu
    }

    Remove-Item -Force $agentPause.Marker
    $reply = Invoke-Ctl $state @("window", "remote", "reconnect", $remote)
    if (-not $reply.ok) { return $failures + "window remote reconnect replied $($reply | ConvertTo-Json -Compress)" }
    $failures += Wait-AgentResumed $Shell $window "window remote reconnect with a held pane" "agent-pause-pane-resumed"
    $probe = & $localServerBackend.Probe "back-held"
    if (-not (Wait-Until {
        if ((Get-PaneText $state $id "left") -match [regex]::Escape($probe.Expect)) { return $true }
        Invoke-Ctl $state @("session", "type", "--target", $id, "$($probe.Line)`r") | Out-Null
        $false
    } 60)) { $failures += "the held pane did not attach again after the Retry: $(Get-PaneText $state $id "left")" }
    Save-Snapshot $Shell "agent-pause-pane-reattached" $window
    @($failures | ? { $_ })
}
