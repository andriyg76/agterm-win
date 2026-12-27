# The harness seeds native.json, so opt an isolated instance into first launch.
$shellPreparations["welcome-terminal"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"interface":{"dialogStyle":"terminal"}}'
}
# A profile from before 0.49.2 that skipped the hooks: the agents step done under its first ID.
$shellPreparations["welcome-update"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"lastOnboardingStep":1,"installAgentHooks":false}'
}

# Test-Settled is whether native.json records onboarding step `$Step` settled: at or under lastOnboardingStep, or in
# onboardingDone, where a step settled out of ID order waits.
function Test-Settled($Shell, [int]$Step) {
    $saved = Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json
    $saved.lastOnboardingStep -ge $Step -or @($saved.onboardingDone) -contains $Step
}

# Save-RegionSnapshot takes the screen under `$Windows` together, as the user sees them.
function Save-RegionSnapshot($Shell, [string]$Label, [IntPtr[]]$Windows) {
    try {
        $left = $top = [int]::MaxValue; $right = $bottom = [int]::MinValue
        foreach ($window in $Windows) {
            $rect = New-Object AgtermWin32+Rect
            [AgtermWin32]::GetWindowRect($window, [ref]$rect) | Out-Null
            $left = [Math]::Min($left, $rect.Left); $top = [Math]::Min($top, $rect.Top)
            $right = [Math]::Max($right, $rect.Right); $bottom = [Math]::Max($bottom, $rect.Bottom)
        }
        $bitmap = New-Object System.Drawing.Bitmap ([Math]::Max(1, $right - $left)), ([Math]::Max(1, $bottom - $top))
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($left, $top, 0, 0, $bitmap.Size)
        $graphics.Dispose()
        Save-Bitmap $bitmap (Join-Path $Shell.Dir "$Label.png")
    } catch { Write-Host "region snapshot $Label failed: $_" }
}

# Dismiss-WelcomeScreen waits for the next onboarding screen in either dialog style, snapshots it as `$Name`, answers
# its cancel button (Skip or Not now) and waits for native.json to record `$Step` settled (a step with nothing to offer
# passes on at once).
function Dismiss-WelcomeScreen($Shell, [string]$Name, [int]$Step) {
    $window = Get-ShellWindow $Shell
    if ($Shell.TerminalStyle) {
        $panel = Wait-Until { Get-AskPanel $window } 30
        if (-not $panel) { return "no $Name panel" }
        Save-Snapshot $Shell $Name $window
        # the next screen takes the same panel at once, so the saved step, not the panel, says the answer landed
        Send-Key $panel 0x1B
    } else {
        $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 30
        if (-not $card) { return "no $Name card" }
        Save-Snapshot $Shell $Name $card
        # the look card stands beside the window it previews, so its shot shows the two together
        if ($Name -like "*-look") { Save-RegionSnapshot $Shell "$Name-window" @($window, $card) }
        [AgtermWin32]::PostMessageW($card, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($card) } 5)) { return "$Name card stayed open" }
    }
    if (-not (Wait-Until { Test-Settled $Shell $Step } 5)) { return "$Name did not save step $Step" }
}

# Every welcome case reads a made-up ssh profile, so the places step and its snapshots never list the VM's own hosts.
function New-WelcomeSshHome([string]$State) {
    $ssh = Join-Path $State "ssh-home\.ssh"
    New-Item -ItemType Directory -Force $ssh | Out-Null
    Set-Content (Join-Path $ssh "config") "Host build-box`n  HostName 192.0.2.10`nHost staging`n  HostName 192.0.2.20`n"
    Join-Path $State "ssh-home"
}
$welcomeEnvironment = { param($state) @{ AGTERM_TEST_HOOKS = "welcome"; AGTERM_WIN_TEST_SSH_HOME = (New-WelcomeSshHome $state) } }

# A profile whose hooks agterm keeps up to date is not asked about them, only about the system step.
$shellPreparations["welcome-hooks-on"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"lastOnboardingStep":1,"installAgentHooks":true}'
}
foreach ($welcomeCase in "welcome-classic", "welcome-terminal", "welcome-update", "welcome-hooks-on") {
    $shellLaunches[$welcomeCase] = @{ CaseWaits = $true; Environment = $welcomeEnvironment }
    $shellCases[$welcomeCase] = {
        param($Shell)
        $env:AGTERM_TEST_HOOKS = "welcome"
        try {
            if ((& $ctl test-hooks | ConvertFrom-Json).enabled -notcontains "welcome") { return @("missing welcome hook") }
        } finally { Remove-Item Env:AGTERM_TEST_HOOKS }
        $case = Split-Path $Shell.Dir -Leaf
        $Shell | Add-Member -Force TerminalStyle ($case -eq "welcome-terminal")
        # the system screen offers only what is not on yet, so a machine with both on already gets no screen
        $agtermClsid = "{5C270304-1889-451F-BBC7-67FB692348ED}"
        $terminalBefore = (Get-ItemProperty 'HKCU:\Console\%%Startup' -EA 0).DelegationTerminal
        $linksCommand = (Get-ItemProperty 'HKCU:\Software\Classes\agterm.ssh\shell\open\command' -EA 0).'(default)'
        $bothOn = $terminalBefore -eq $agtermClsid -and $linksCommand -eq "`"$exe`" --url `"%1`""
        $new = $case -in "welcome-classic", "welcome-terminal"
        if ($new) {
            Note "a new profile starts with its look"
            $failure = Dismiss-WelcomeScreen $Shell "$case-look" 4
            if ($failure) { return @($failure) }
        }
        Note "then where it works: a new profile, or one with no server yet"
        $failure = Dismiss-WelcomeScreen $Shell "$case-places" 5
        if ($failure) { return @($failure) }
        if ($case -ne "welcome-hooks-on") {
            Note "then the agent hooks and skill (a new profile, or one that skipped them before 0.49.2)"
            $failure = Dismiss-WelcomeScreen $Shell "$case-agents" 2
            if ($failure) { return @($failure) }
        }
        if ($bothOn) {
            Note "agterm is already the default terminal and opens ssh:// links: the system step passes without a screen"
            if (-not (Wait-Until { Test-Settled $Shell 3 } 10)) { return @("the system step did not pass by itself") }
        } else {
            Note "then the default terminal and ssh:// links, once"
            $failure = Dismiss-WelcomeScreen $Shell "$case-system" 3
            if ($failure) { return @($failure) }
        }
        $saved = Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json
        # every step settled, so a 0.49 build reading the number has nothing left to show either
        if ($saved.lastOnboardingStep -ne 5 -or $saved.onboardingDone) { return @("the onboarding ended at $($saved.lastOnboardingStep) with $($saved.onboardingDone)") }
        if ($case -eq "welcome-hooks-on") {
            # the system step leaves the hooks a profile has
            if ($saved.installAgentHooks -ne $true) { return @("the system step turned hooks off") }
        } elseif ($saved.installAgentHooks -ne $false) { return @("skip did not persist") }
        $terminalAfter = (Get-ItemProperty 'HKCU:\Console\%%Startup' -EA 0).DelegationTerminal
        if ($terminalBefore -ne $agtermClsid -and $terminalAfter -eq $agtermClsid) { return @("an isolated instance registered the default terminal") }
    }
}

# The look step on trial: a change shows at once and is not saved, even when something else saves settings meanwhile;
# another dialog style draws the step again in it, the trial and the keyboard's row kept; Skip puts the kept look back.
$shellLaunches["welcome-look"] = @{ CaseWaits = $true; Environment = $welcomeEnvironment }
$shellCases["welcome-look"] = {
    param($Shell)
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 30
    if (-not $card) { return @("no look card") }
    $buttons = [AgtermWin32]::VisibleChildren($card, "Button")
    $larger = $buttons | ? { [AgtermWin32]::TextOf($_) -eq "Larger" } | Select-Object -First 1
    $compact = $buttons | ? { [AgtermWin32]::TextOf($_) -eq "Compact" } | Select-Object -First 1
    if (-not $larger -or -not $compact) { return @("the look card has no Larger or Compact choice") }
    $before = Get-Content (Join-Path $Shell.State "native.json") -Raw | ConvertFrom-Json
    Note "Larger and Compact on trial, then another setting saved while the step is up"
    [AgtermWin32]::SendMessageW($larger, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # BM_CLICK
    [AgtermWin32]::SendMessageW($compact, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    Save-Snapshot $Shell "welcome-look-trial" $card
    $set = Invoke-Ctl $Shell.State @("browser", "links", "overlay75")
    if (-not $set.ok) { return @("browser links did not save: $($set | ConvertTo-Json -Compress)") }
    $failures = @()
    $during = Get-Saved $Shell.State
    if ($during.general.linkOpenMode -ne "overlay75") { $failures += "the other setting was not saved" }
    if ($during.fontPoints -ne $before.fontPoints) { $failures += "a save during the trial wrote its text size $($during.fontPoints)" }
    if ($during.interface.sidebarDensity) { $failures += "a save during the trial wrote its sidebar density" }
    Note "Terminal draws the step again as a panel, with the trial and the keyboard on Dialogs"
    $terminal = $buttons | ? { [AgtermWin32]::TextOf($_) -eq "Terminal" } | Select-Object -First 1
    if (-not $terminal) { return $failures + "the look card has no Terminal choice" }
    [AgtermWin32]::SendMessageW($terminal, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($card) } 5)) { return $failures + "the classic card stayed up after Terminal" }
    $window = Get-ShellWindow $Shell
    $panel = Wait-Until { Get-AskPanel $window } 10
    if (-not $panel) { return $failures + "no look panel after Terminal" }
    Save-Snapshot $Shell "welcome-look-terminal" $window
    try { Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes } catch { return $failures + "no UI Automation client: $_" }
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($panel)
    $all = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition))
    $radio = { param($name) $all | ? { $_.Current.ControlType.ProgrammaticName -eq "ControlType.RadioButton" -and $_.Current.Name -eq $name } | Select-Object -First 1 }
    foreach ($kept in "Larger", "Compact", "Terminal") {
        $item = & $radio $kept
        if (-not $item -or -not $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected) {
            $failures += "the panel lost the trial's $kept"
        }
    }
    [AgtermPanelFocus]::Give($panel)
    $focus = ($all | ? { $_.Current.HasKeyboardFocus } | Select-Object -First 1).Current.Name
    if ($focus -notin "Dialogs", "Terminal") { $failures += "the panel's keyboard is on '$focus', not Dialogs" }
    if ((Get-Saved $Shell.State).interface.dialogStyle) { $failures += "the trial style was saved" }
    Note "Left goes back to Classic: the card again, the keyboard on Classic"
    [AgtermWin32]::PostMessageW($panel, 0x0100, [IntPtr]0x25, [IntPtr]::Zero) | Out-Null  # VK_LEFT
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $card) { return $failures + "no look card after Classic" }
    Save-Snapshot $Shell "welcome-look-classic-again" $card
    $focused = Wait-Until { $f = [AgtermPanelFocus]::Focused($card); if ($f -ne [IntPtr]::Zero) { $f } } 5
    if (-not $focused -or [AgtermWin32]::TextOf($focused) -ne "Classic") { $failures += "the card's keyboard is on '$(if ($focused) { [AgtermWin32]::TextOf($focused) })', not Classic" }
    $larger = [AgtermWin32]::VisibleChildren($card, "Button") | ? { [AgtermWin32]::TextOf($_) -eq "Larger" } | Select-Object -First 1
    if (-not $larger -or [AgtermWin32]::SendMessageW($larger, 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero) -ne 1) { $failures += "the card lost the trial's Larger" }
    Note "Skip keeps nothing of the trial"
    [AgtermWin32]::PostMessageW($card, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Settled $Shell 4 } 5)) { return $failures + "Skip did not settle the look step" }
    $after = Get-Saved $Shell.State
    if ($after.fontPoints -ne $before.fontPoints -or $after.interface.sidebarDensity) { $failures += "Skip kept the trial" }
    if ($after.interface.dialogStyle) { $failures += "Skip kept the trial style $($after.interface.dialogStyle)" }
    $failures
}

# The places step lists the hosts of the user's ssh config, following Include and leaving out patterns, and ticks none. A
# long list scrolls inside a card that stays on the screen.
$shellPreparations["welcome-places"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"lastOnboardingStep":3}'
    $ssh = Join-Path $state "ssh-home\.ssh"
    New-Item -ItemType Directory -Force (Join-Path $ssh "conf.d") | Out-Null
    Set-Content (Join-Path $ssh "config") "Host build-box *.corp`n  HostName 10.0.0.1`nInclude conf.d/*`nMatch host other`n"
    Set-Content (Join-Path $ssh "conf.d\a") ("Host alpha ?eta`n" + ((1..20 | % { "Host many-$_`n" }) -join ""))
}
$shellLaunches["welcome-places"] = @{ CaseWaits = $true; Environment = {
    param($state)
    @{ AGTERM_TEST_HOOKS = "welcome"; AGTERM_WIN_TEST_SSH_HOME = (Join-Path $state "ssh-home") }
} }
$shellCases["welcome-places"] = {
    param($Shell)
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 30
    if (-not $card) { return @("no places card") }
    Save-Snapshot $Shell "welcome-places" $card
    $boxes = @{}
    foreach ($button in [AgtermWin32]::VisibleChildren($card, "Button")) { $boxes[[AgtermWin32]::TextOf($button)] = $button }
    $failures = @()
    foreach ($host_ in "Windows", "build-box", "alpha") { if (-not $boxes[$host_]) { $failures += "no $host_ row" } }
    foreach ($pattern in "*.corp", "?eta", "other") { if ($boxes[$pattern]) { $failures += "a $pattern row" } }
    $checked = { param($box) [AgtermWin32]::SendMessageW($box, 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero) -eq 1 }  # BM_GETCHECK
    if ($boxes["Windows"] -and (-not (& $checked $boxes["Windows"]) -or [AgtermSettings]::IsWindowEnabled($boxes["Windows"]))) {
        $failures += "Windows is not ticked and fixed"
    }
    foreach ($host_ in "build-box", "alpha") { if ($boxes[$host_] -and (& $checked $boxes[$host_])) { $failures += "$host_ is ticked in advance" } }
    if (-not $boxes["many-20"]) { $failures += "no many-20 row" }
    Add-Type -AssemblyName System.Windows.Forms
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($card, [ref]$rect) | Out-Null
    $work = [System.Windows.Forms.Screen]::FromHandle($card).WorkingArea
    if ($rect.Top -lt $work.Top -or $rect.Bottom -gt $work.Bottom) { $failures += "the card outgrew the screen: $($rect.Top)..$($rect.Bottom) in $($work.Top)..$($work.Bottom)" }
    [AgtermWin32]::PostMessageW($card, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Settled $Shell 5 } 5)) { $failures += "Skip did not settle the places step" }
    if (Test-Path (Join-Path $Shell.State "config\remotes.conf")) {
        if ((Get-Content (Join-Path $Shell.State "config\remotes.conf") -Raw) -match "build-box|alpha") { $failures += "Skip added a record" }
    }
    $failures
}

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AgtermPanelFocus {
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("user32.dll")] static extern IntPtr SetFocus(IntPtr window);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    public static void Give(IntPtr window) {
        uint mine = GetCurrentThreadId(), theirs = GetWindowThreadProcessId(window, IntPtr.Zero);
        bool attached = AttachThreadInput(mine, theirs, true);
        try { SetFocus(window); } finally { if (attached) AttachThreadInput(mine, theirs, false); }
    }
    [StructLayout(LayoutKind.Sequential)] struct GuiInfo {
        public int size, flags; public IntPtr active, focus, capture, menuOwner, moveSize, caret; public int left, top, right, bottom;
    }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
    // Focused is the control with the keyboard on the thread that owns `window`
    public static IntPtr Focused(IntPtr window) {
        var info = new GuiInfo { size = Marshal.SizeOf(typeof(GuiInfo)) };
        GetGUIThreadInfo(GetWindowThreadProcessId(window, IntPtr.Zero), ref info);
        return info.focus;
    }
}
"@

# The terminal-style panel in UI Automation: the look step reads as a dialog of named groups, radios, a list and buttons
# with their state, the focus follows the keyboard, and a radio's Select chooses it as a click does.
$shellPreparations["welcome-access"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"interface":{"dialogStyle":"terminal"}}'
}
$shellLaunches["welcome-access"] = @{ CaseWaits = $true; Environment = $welcomeEnvironment }
$shellCases["welcome-access"] = {
    param($Shell)
    try { Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes } catch { return @("no UI Automation client: $_") }
    $window = Get-ShellWindow $Shell
    $panel = Wait-Until { [AgtermWin32]::VisibleChildren($window, "agterm-ask") | Select-Object -First 1 } 30
    if (-not $panel) { return @("no look panel") }
    $ui = [System.Windows.Automation.AutomationElement]
    $root = $ui::FromHandle($panel)
    $failures = @()
    if ($root.Current.Name -ne "Make it look right" -or $root.Current.ControlType.ProgrammaticName -ne "ControlType.Window") {
        $failures += "the panel reads as '$($root.Current.Name)', $($root.Current.ControlType.ProgrammaticName)"
    }
    $all = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition))
    $read = $all | % { "$($_.Current.ControlType.ProgrammaticName.Replace('ControlType.', '')):$($_.Current.Name)" }
    Note "UI Automation reads: $($read -join ', ')"
    foreach ($expected in "Group:Mode", "ComboBox:Theme", "Group:Text size", "RadioButton:Larger", "Group:Sidebar", "RadioButton:Compact",
                          "Button:Skip", "Button:Next") {
        if ($read -notcontains $expected) { $failures += "no $expected" }
    }
    $find = { param($type, $name) $all | ? { $_.Current.ControlType.ProgrammaticName -eq "ControlType.$type" -and $_.Current.Name -eq $name } | Select-Object -First 1 }
    $theme = & $find "ComboBox" "Theme"
    if ($theme -and -not $theme.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value) { $failures += "Theme has no value" }
    $normal = & $find "RadioButton" "Normal"
    if ($normal) {
        $selected = $normal.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected
        if (-not $selected) { $failures += "the profile's text size, Normal, is not selected" }
    }
    Note "Down moves the focus from row to row"
    # the panel takes its thread's keyboard focus only while the window is in front, which a case cannot count on
    [AgtermPanelFocus]::Give($panel)
    $focused = {
        $all = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition))
        ($all | ? { $_.Current.HasKeyboardFocus } | Select-Object -First 1).Current.Name
    }
    $before = & $focused
    if (-not $before) { $failures += "no element has the keyboard focus" }
    [AgtermWin32]::PostMessageW($panel, 0x0100, [IntPtr]0x28, [IntPtr]::Zero) | Out-Null  # VK_DOWN
    $moved = Wait-Until { $now = & $focused; if ($now -and $now -ne $before) { $now } } 5
    if (-not $moved) { $failures += "the focus stayed on '$before' after Down" } else { Note "focus: $before, then $moved" }
    Note "Select on Larger chooses it"
    $larger = & $find "RadioButton" "Larger"
    if ($larger) {
        $larger.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $chosen = Wait-Until { $larger.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected } 5
        if (-not $chosen) { $failures += "Select did not choose Larger" }
    }
    Save-Snapshot $Shell "welcome-access" $panel
    [AgtermWin32]::PostMessageW($panel, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Settled $Shell 4 } 5)) { $failures += "Escape did not settle the look step" }
    $failures
}
