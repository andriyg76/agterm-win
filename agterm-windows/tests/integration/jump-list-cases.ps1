# The taskbar Jump List (#833): each task starts `agterm.exe --task <name>` on the running instance's state directory;
# that process hands the task to the running agterm and ends, and the running one acts as the matching command does.
# The case runs each task's command line, reads the result back through agtermctl and the window, and checks that the
# list itself was written with every task. Dot-sourced by shell-cases.ps1.

# an isolated test instance writes the user's Jump List only under this hook
$shellLaunches["jump-list"] = @{ Environment = { param($state) @{ AGTERM_TEST_HOOKS = "jump-list" } } }

# Invoke-JumpTask starts a task's process on `$State` and waits for it to end; its exit code, or -1 when it lingers.
function Invoke-JumpTask([string]$State, [string]$Task) {
    $env:AGTERM_STATE_DIR = $State
    try { $process = Start-Process -FilePath $exe -ArgumentList "--task $Task" -PassThru }
    finally { Remove-Item Env:AGTERM_STATE_DIR }
    if (-not $process.WaitForExit(15000)) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        return -1
    }
    $process.ExitCode
}

# Find-JumpListFile is the Jump List file written since `$Since` that names every task, nil when there is none.
function Find-JumpListFile([datetime]$Since, [string[]]$Tasks) {
    $folder = Join-Path $env:APPDATA "Microsoft\Windows\Recent\CustomDestinations"
    foreach ($file in @(Get-ChildItem $folder -Filter "*.customDestinations-ms" -ErrorAction SilentlyContinue | ? { $_.LastWriteTime -ge $Since })) {
        # the file's UTF-16 strings sit at even or odd offsets, so both readings are searched
        $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
        $text = [System.Text.Encoding]::Unicode.GetString($bytes) + "`n" + [System.Text.Encoding]::Unicode.GetString($bytes, 1, $bytes.Length - 1)
        if (-not @($Tasks | ? { $text -notmatch [regex]::Escape("--task $_") }).Count) { return $file }
    }
    $null
}

# Open-TaskbarJumpList right-clicks agterm's taskbar button, found through UI Automation, so the list shows for a
# snapshot; false when the taskbar does not expose the button.
function Open-TaskbarJumpList {
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes -ErrorAction Stop
        $root = [System.Windows.Automation.AutomationElement]::RootElement
        $byClass = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ClassNameProperty, "Shell_TrayWnd")
        $tray = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $byClass)
        if (-not $tray) { return $false }
        # a ControlType passed through New-Object arrives wrapped, which PropertyCondition refuses
        $byType = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::Button)
        $buttons = $tray.FindAll([System.Windows.Automation.TreeScope]::Descendants, $byType)
        $button = @($buttons | ? { $_.Current.Name -match '^agterm' }) | Select-Object -First 1
        if (-not $button) { return $false }
        $rect = $button.Current.BoundingRectangle
        [AgtermInput]::RightClick([int]($rect.Left + $rect.Width / 2), [int]($rect.Top + $rect.Height / 2))
        $true
    } catch { Note "the taskbar button could not be reached: $_"; $false }
}

$shellCases["jump-list"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $started = $Shell.Process.StartTime.AddSeconds(-5)

    Note "the list names every task"
    $tasks = @("new-session", "new-window", "quick-terminal", "dashboard", "recent-sessions", "attention")
    $file = Wait-Until { Find-JumpListFile $started $tasks } 15
    if (-not $file) { $failures += "no Jump List file written since the launch names every task" }

    Note "New Session adds a session to the window in front"
    $before = @(Get-SessionNodes $state).Count
    $code = Invoke-JumpTask $state "new-session"
    if ($code -ne 0) { $failures += "the new-session process ended with $code" }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq $before + 1 } 10)) {
        $failures += "New Session left $(@(Get-SessionNodes $state).Count) session(s), not $($before + 1)"
    }

    Note "Recent Sessions opens the recent-sessions menu"
    Invoke-Ctl $state @("session", "new", "--name", "jl-other", "--command", "cmd.exe /d /k") | Out-Null
    $code = Invoke-JumpTask $state "recent-sessions"
    if ($code -ne 0) { $failures += "the recent-sessions process ended with $code" }
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if (-not $menu) { $failures += "Recent Sessions opened no menu" }
    else {
        Save-ScreenSnapshot $Shell "jump-list-recent"
        [AgtermWin32]::PostMessageW($menu, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null  # Esc
        Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768").Count -eq 0 } 5 | Out-Null
        if ([AgtermWin32]::Visible($Shell.Process.Id, "#32768").Count) { [AgtermSwitchKeys]::Tap(0x1B) }
    }

    Note "Sessions Needing Attention opens the attention picker"
    $code = Invoke-JumpTask $state "attention"
    if ($code -ne 0) { $failures += "the attention process ended with $code" }
    if (-not (Wait-Until { Get-Palette $window } 5)) { $failures += "Sessions Needing Attention opened no picker" }
    else {
        Save-Snapshot $Shell "jump-list-attention"
        $code = Invoke-JumpTask $state "attention"
        if (-not (Wait-Until { -not (Get-Palette $window) } 5)) { $failures += "a second Sessions Needing Attention left the picker open" }
    }

    Note "Quick Terminal toggles the quick terminal"
    $code = Invoke-JumpTask $state "quick-terminal"
    if ($code -ne 0) { $failures += "the quick-terminal process ended with $code" }
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.quickVisible -eq $true } 10)) { $failures += "Quick Terminal did not show the quick terminal" }
    Invoke-JumpTask $state "quick-terminal" | Out-Null
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.quickVisible -ne $true } 10)) { $failures += "a second Quick Terminal did not hide it" }

    Note "Dashboard opens the dashboard"
    $code = Invoke-JumpTask $state "dashboard"
    if ($code -ne 0) { $failures += "the dashboard process ended with $code" }
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers } 10)) { $failures += "Dashboard did not open the dashboard" }
    else {
        Save-Snapshot $Shell "jump-list-dashboard"
        Invoke-JumpTask $state "dashboard" | Out-Null
        Wait-Until { -not (Invoke-Ctl $state @("tree")).result.tree.dashboardMembers } 10 | Out-Null
    }

    Note "New Window opens a window"
    $windows = @((Invoke-Ctl $state @("window", "list")).result.windows).Count
    $code = Invoke-JumpTask $state "new-window"
    if ($code -ne 0) { $failures += "the new-window process ended with $code" }
    if (-not (Wait-Until { @((Invoke-Ctl $state @("window", "list")).result.windows).Count -eq $windows + 1 } 10)) {
        $failures += "New Window left $(@((Invoke-Ctl $state @("window", "list")).result.windows).Count) window(s), not $($windows + 1)"
    }

    Note "no task process stays behind, and the instance still serves alone"
    $strays = @(Get-Process -Name agterm -ErrorAction SilentlyContinue | ? { $_.Id -ne $Shell.Process.Id -and $_.StartTime -gt $started })
    if ($strays.Count) { $failures += "$($strays.Count) task process(es) still run" }

    Note "the taskbar's Jump List shows the tasks"
    if (Open-TaskbarJumpList) {
        Start-Sleep -Milliseconds 1500
        Save-ScreenSnapshot $Shell "jump-list-taskbar"
        [AgtermSwitchKeys]::Tap(0x1B)
    } else { Note "the taskbar button was not found; no snapshot of the list" }
    $failures
}
