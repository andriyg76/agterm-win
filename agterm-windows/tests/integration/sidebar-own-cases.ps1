# The sidebar drawn from SidebarLayout (#720) on a scene of
# top-level sessions and a companion, a workspace, info lines, statuses, a progress bar and a name too long to fit.
# Dot-sourced by shell-cases.ps1.

function New-SidebarScene([string]$State) {
    $ids = @{}
    foreach ($name in @("scratch notes", "control api")) {
        $ids[$name] = (Invoke-Ctl $State @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")).result.id
    }
    $ids["core tests"] = (Invoke-Ctl $State @("session", "duplicate", "--companion", "--target", $ids["control api"])).result.id
    Invoke-Ctl $State @("session", "rename", "core tests", "--target", $ids["core tests"]) | Out-Null
    $site = (Invoke-Ctl $State @("workspace", "new", "site")).result.id
    foreach ($name in @("docs preview", "landing copy", "a session with a rather long name that does not fit")) {
        $ids[$name] = (Invoke-Ctl $State @("session", "new", "--name", $name, "--workspace", $site, "--command", "cmd.exe /d /k")).result.id
    }
    Invoke-Ctl $State @("workspace", "new", "ops") | Out-Null
    Get-SessionNodes $State | ? { $ids.Values -notcontains $_.id } | % { Invoke-Ctl $State @("session", "close", "--target", $_.id) | Out-Null }
    Invoke-Ctl $State @("session", "info", "ideas for 0.46", "--target", $ids["scratch notes"]) | Out-Null
    Invoke-Ctl $State @("session", "info", '✅ ^[7,376 tests passed](color: "green")', "--markdown", "--target", $ids["core tests"]) | Out-Null
    Invoke-Ctl $State @("session", "info", "serving on **:4000**", "--markdown", "--target", $ids["docs preview"]) | Out-Null
    Invoke-Ctl $State @("session", "info", "an info line long enough to be cut short at this sidebar width",
        "--target", $ids["a session with a rather long name that does not fit"]) | Out-Null
    Invoke-Ctl $State @("session", "status", "active", "--target", $ids["control api"]) | Out-Null
    Invoke-Ctl $State @("session", "status", "blocked", "--target", $ids["core tests"]) | Out-Null
    Invoke-Ctl $State @("session", "status", "completed", "--target", $ids["landing copy"]) | Out-Null
    Invoke-Ctl $State @("session", "progress", "set", "60", "--target", $ids["docs preview"]) | Out-Null
    Invoke-Ctl $State @("session", "select", "--target", $ids["control api"]) | Out-Null
    $ids
}

# testSidebarShowcase's scene from agtermUITests/ScreenshotUITests.swift, which site/assets/docs-status-rows.webp shows on a Mac
function New-ShowcaseScene([string]$State) {
    function Row([string]$Name, [string]$Workspace, [string]$Parent, [string]$Info) {
        $arguments = @("session", "new", "--name", $Name, "--command", "cmd.exe /d /k", "--no-select")
        if ($Parent) { $arguments += @("--parent", $Parent) }
        elseif ($Workspace -eq "root") { $arguments += @("--workspace", "root") }
        else { $arguments += @("--workspace-name", $Workspace, "--create-workspace") }
        $id = (Invoke-Ctl $State $arguments).result.id
        Invoke-Ctl $State @("session", "info", "--markdown", $Info, "--target", $id) | Out-Null
        $id
    }
    $seeded = @(Get-SessionNodes $State | % { $_.id })
    $polish = Row "sidebar polish" "agterm" "" '🌿 **sidebar-reflow** ^[● 3](color: "orange") ^[↑2](color: "blue")'
    Invoke-Ctl $State @("session", "select", "--target", $polish) | Out-Null
    $seeded | % { Invoke-Ctl $State @("session", "close", "--target", $_) | Out-Null }
    Invoke-Ctl $State @("session", "status", "active", "--shape", "bolt", "--target", $polish) | Out-Null
    $tests = Row "core tests" "" $polish '✅ **7,376** tests ^[passed](color: "green") ^[4 runners](dim: true)'
    Invoke-Ctl $State @("session", "status", "completed", "--shape", "star", "--target", $tests) | Out-Null
    Row "release notes" "agterm" "" '📦 **v0.44.1** ^[5 entries](color: "green") ^[drafted](dim: true)' | Out-Null
    $shots = Row "screenshots" "agterm" "" '📸 ^[9 staged](color: "teal") · ^[3 approved](color: "green")'
    Invoke-Ctl $State @("session", "tint", "teal", "--target", $shots) | Out-Null
    $flakes = Row "ci flakes" "agterm" "" '⚠ ^[2 flaky on CI](color: "yellow") ^[docs/ci-flakes.md](dim: true)'
    Invoke-Ctl $State @("session", "status", "blocked", "--shape", "diamond", "--color", "#e0a030", "--target", $flakes) | Out-Null
    Row "docs" "site" "" '🌱 **hud-spinner** ^[● 1](color: "orange") ^[local only](dim: true)' | Out-Null
    Row "docs preview" "site" "" '🌐 ^[localhost:8765](color: "blue")' | Out-Null
    $site = @((Invoke-Ctl $State @("tree")).result.tree.workspaces | ? { $_.name -eq "site" })[0].id
    Invoke-Ctl $State @("workspace", "tint", "purple", "--target", $site) | Out-Null
    Invoke-Ctl $State @("sidebar", "width", "340") | Out-Null
    Row "scratch notes" "root" "" '^[ideas for 0.46](dim: true)' | Out-Null
    Invoke-Ctl $State @("session", "select", "--target", $polish) | Out-Null
}

foreach ($variant in @("own")) {
    $name = "sidebar-$variant-scene"
    $shellCases[$name] = {
        param($Shell)
        $window = Get-ShellWindow $Shell
        if (-not $window) { return @("no visible agterm-shell window") }
        $ids = New-SidebarScene $Shell.State
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "scene"
        # a later info line must grow its entry and push the next one down at once (#717)
        Invoke-Ctl $Shell.State @("session", "info", "set later", "--target", $ids["landing copy"]) | Out-Null
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "info-later"
        @()
    }
    $name = "sidebar-$variant-showcase"
    $shellCases[$name] = {
        param($Shell)
        if (-not (Get-ShellWindow $Shell)) { return @("no visible agterm-shell window") }
        New-ShowcaseScene $Shell.State
        $failures = @()
        # agterm is the Mac's default theme and the one its screenshot shows; it has no light twin
        foreach ($theme in @(@{ Name = "agterm"; Label = "dark" }, @{ Name = "Atom One Light"; Label = "light" })) {
            $set = Invoke-Ctl $Shell.State @("theme", "set", $theme.Name, "--always-dark", "off")
            if (-not $set.ok) { $failures += "theme set $($theme.Name) replied $($set | ConvertTo-Json -Compress)"; continue }
            Start-Sleep -Milliseconds 800
            Save-Snapshot $Shell "showcase-$($theme.Label)"
        }
        # the agents' hooks pulse only active: half a pulse apart, the bolt differs and the star and diamond do not
        $polish = @(Get-SessionNodes $Shell.State | ? { $_.name -eq "sidebar polish" })[0].id
        Invoke-Ctl $Shell.State @("session", "status", "active", "--blink", "--shape", "bolt", "--target", $polish) | Out-Null
        Start-Sleep -Milliseconds 600
        Save-Snapshot $Shell "blink-a"
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "blink-b"
        # the agent's next state replaces the pulse: completed and blocked hold still
        foreach ($next in @(@("completed", "star"), @("blocked", "diamond"))) {
            Invoke-Ctl $Shell.State @("session", "status", $next[0], "--shape", $next[1], "--target", $polish) | Out-Null
            Start-Sleep -Milliseconds 600
            Save-Snapshot $Shell "after-$($next[0])-a"
            Start-Sleep -Milliseconds 500
            Save-Snapshot $Shell "after-$($next[0])-b"
            $node = Get-Node $Shell.State $polish
            if ($node.statusBlink) { $failures += "$($next[0]) after active --blink still blinks" }
        }
        $failures
    }
}

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermSidebarKeys {
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct GuiInfo {
        public int Size, Flags; public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret; public Rect CaretRect;
    }
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, IntPtr pid);
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
    [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, System.Text.StringBuilder name, int size);

    // Focus is the window's thread's keyboard focus
    public static IntPtr Focus(IntPtr window) {
        var info = new GuiInfo { Size = Marshal.SizeOf(typeof(GuiInfo)) };
        GetGUIThreadInfo(GetWindowThreadProcessId(window, IntPtr.Zero), ref info);
        return info.Focus;
    }
    public static string FocusClass(IntPtr window) {
        var name = new System.Text.StringBuilder(64);
        GetClassNameW(Focus(window), name, 64);
        return name.ToString();
    }
    // Tap posts a key to the focused window, through the message loop's shortcuts as a typed key goes
    public static void Tap(IntPtr window, byte key) {
        IntPtr focus = Focus(window);
        PostMessageW(focus, 0x0100, (IntPtr)key, (IntPtr)1);
        PostMessageW(focus, 0x0101, (IntPtr)key, (IntPtr)unchecked((int)0xC0000001));
    }
    [DllImport("user32.dll")] static extern bool ScreenToClient(IntPtr window, ref Point point);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr window, out Rect rect);
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    public static Point ToClient(IntPtr window, int x, int y) {
        var point = new Point { X = x, Y = y };
        ScreenToClient(window, ref point);
        return point;
    }
    public static int ClientHeight(IntPtr window) {
        Rect rect;
        GetClientRect(window, out rect);
        return rect.Bottom;
    }
    public static void Type(IntPtr window, string text) {
        IntPtr focus = Focus(window);
        foreach (char c in text) PostMessageW(focus, 0x0102, (IntPtr)c, (IntPtr)1);
    }
}
'@

function Get-SelectedName([string]$State) {
    function Walk($Node) {
        if ($null -eq $Node) { return }
        if ($Node -is [System.Array]) { foreach ($item in $Node) { Walk $item }; return }
        if ($Node -isnot [System.Management.Automation.PSCustomObject]) { return }
        if ($Node.PSObject.Properties.Name -contains "cwd" -and $Node.active -eq $true -and $Node.name) { $Node.name }
        foreach ($property in $Node.PSObject.Properties) { Walk $property.Value }
    }
    @(Walk (Invoke-Ctl $State @("tree")).result.tree.workspaces)[0]
}

# Keys in the drawn sidebar (#720): F6 in and out, arrows select as they go and keep the keyboard, Left climbs to the
# workspace and folds it, type-ahead finds by name; End scrolls the last entry into a short window.
$shellCases["sidebar-own-keys"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $state = $Shell.State
    New-ShowcaseScene $state
    # the helpers below add to it: a plain array's += in a function would make a copy of their own
    $failures = [System.Collections.ArrayList]::new()
    $step = 0
    function Press([string]$Label, [byte[]]$Keys, [string]$Typed = "") {
        foreach ($key in $Keys) { [AgtermSidebarKeys]::Tap($window, $key); Start-Sleep -Milliseconds 150 }
        if ($Typed) { [AgtermSidebarKeys]::Type($window, $Typed) }
        Start-Sleep -Milliseconds 500
        $script:step++
        Save-Snapshot $Shell ("keys-{0:d2}-{1}" -f $script:step, $Label)
        $site = @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.name -eq "site" })[0]
        Note ("{0}: selected '{1}', site collapsed {2}, focus {3}" -f $Label, (Get-SelectedName $state), [bool]$site.collapsed,
            [AgtermSidebarKeys]::FocusClass($window))
    }
    function Expect([string]$Label, [string]$Name, [string]$FocusClass) {
        $now = Get-SelectedName $state
        if ($Name -and $now -ne $Name) { [void]$failures.Add("$($Label): selected '$now', expected '$Name'") }
        $class = [AgtermSidebarKeys]::FocusClass($window)
        if ($FocusClass -and $class -ne $FocusClass) { [void]$failures.Add("$($Label): focus in '$class', expected '$FocusClass'") }
    }
    Expect "start" "sidebar polish" ""
    Press "f6-in" @(0x75)
    Expect "F6" "sidebar polish" "agterm-sidebar"
    Press "down" @(0x28)
    Expect "Down" "core tests" "agterm-sidebar"
    Press "down-down" @(0x28, 0x28)
    Expect "Down Down" "screenshots" "agterm-sidebar"
    Press "type-doc" @() "doc"
    Expect "type doc" "docs" "agterm-sidebar"
    Press "left" @(0x25)
    Expect "Left" "docs" "agterm-sidebar"
    Press "left-fold" @(0x25)
    if (-not @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.name -eq "site" })[0].collapsed) {
        [void]$failures.Add("Left on site did not fold it")
    }
    Press "right-unfold" @(0x27)
    # Left and Right folded and unfolded in place, so the keyboard is still on the workspace and Down reaches its first session
    Press "down-into" @(0x28)
    Expect "fold, unfold, Down" "docs" "agterm-sidebar"
    Press "end" @(0x23)
    Expect "End" "docs preview" "agterm-sidebar"
    Press "home" @(0x24)
    Expect "Home" "scratch notes" "agterm-sidebar"
    Press "f6-out" @(0x75)
    $class = [AgtermSidebarKeys]::FocusClass($window)
    if ($class -eq "agterm-sidebar") { [void]$failures.Add("F6 again left the keyboard in the sidebar") }
    # a short window: End must bring the last entry into view
    [AgtermSidebarKeys]::MoveWindow($window, 40, 40, 900, 320, $true) | Out-Null
    Start-Sleep -Milliseconds 400
    Press "short-f6" @(0x75)
    Press "short-end" @(0x23)
    Expect "short End" "docs preview" "agterm-sidebar"
    Press "short-home" @(0x24)
    # F2 renames the keyboard's entry in a field over its name; Enter keeps the text, Escape drops it
    Press "short-end-again" @(0x23)
    Press "f2" @(0x71)
    Expect "F2" "docs preview" "Edit"
    Press "f2-typed" @() "preview v2"
    Press "f2-enter" @(0x0D)
    Expect "F2 Enter" "preview v2" ""
    Press "f6-back" @(0x75)
    Press "f2-again" @(0x71)
    Press "f2-escape" @() "dropped"
    Press "f2-escaped" @(0x1B)
    Expect "F2 Escape" "preview v2" ""
    # the menu key opens the keyboard's entry's menu under it, a session's here and a workspace's on Left
    Press "f6-menu" @(0x75)
    foreach ($menuCase in @(@("session", "Rename Session"), @("workspace", "Rename Workspace"))) {
        if ($menuCase[0] -eq "workspace") { Press "left-to-site" @(0x25) }
        $sidebar = [AgtermSidebarKeys]::Focus($window)
        [AgtermWin32]::PostMessageW($sidebar, 0x007B, $sidebar, [IntPtr]-1) | Out-Null
        $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
        if (-not $menu) { [void]$failures.Add("the menu key opened no menu on the $($menuCase[0])"); continue }
        $script:step++
        Save-Snapshot $Shell ("keys-{0:d2}-menu-{1}" -f $script:step, $menuCase[0])
        if ([AgtermWin32]::MenuTitles($menu) -notcontains $menuCase[1]) {
            [void]$failures.Add("the $($menuCase[0]) menu has no $($menuCase[1]): $([AgtermWin32]::MenuTitles($menu) -join ',')")
        }
        # WM_CANCELMODE to the menu's owner: a posted Escape would also reach the sidebar once the menu closed
        [AgtermWin32]::PostMessageW($window, 0x001F, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768").Count -eq 0 } 5 | Out-Null
        $class = [AgtermSidebarKeys]::FocusClass($window)
        if ($class -ne "agterm-sidebar") { [void]$failures.Add("closing the $($menuCase[0]) menu moved the keyboard to '$class'") }
    }
    @($failures)
}

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermSidebarScroll {
    [DllImport("user32.dll")] public static extern int GetScrollPos(IntPtr window, int bar);
}
'@

# session select --no-reveal (#772, upstream #1279) leaves the drawn sidebar's scroll where it is; a plain select of the
# same off-screen session scrolls it into view.
$shellCases["sidebar-own-no-reveal"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $state = $Shell.State
    New-ShowcaseScene $state
    # a short window, so the last entry is below the fold
    [AgtermSidebarKeys]::MoveWindow($window, 40, 40, 900, 320, $true) | Out-Null
    Start-Sleep -Milliseconds 400
    $view = Get-SidebarView $window
    if (-not $view) { return @("no drawn sidebar") }
    $nodes = Get-SessionNodes $state
    $top = @($nodes | ? { $_.name -eq "sidebar polish" })[0].id
    $last = @($nodes | ? { $_.name -eq "docs preview" })[0].id
    if (-not $top -or -not $last) { return @("the showcase scene has no 'sidebar polish' or 'docs preview'") }
    $failures = @()
    $scroll = { [AgtermSidebarScroll]::GetScrollPos($view, 1) }  # SB_VERT
    Invoke-Ctl $state @("session", "select", "--target", $top) | Out-Null
    Start-Sleep -Milliseconds 500
    $start = & $scroll
    Save-Snapshot $Shell "no-reveal-01-top"
    $quiet = Invoke-Ctl $state @("session", "select", "--no-reveal", "--target", $last)
    if (-not $quiet.ok) { return @("session select --no-reveal replied $($quiet | ConvertTo-Json -Compress)") }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "no-reveal-02-selected-unrevealed"
    if ((Get-SelectedName $state) -ne "docs preview") { $failures += "--no-reveal selected '$(Get-SelectedName $state)', not 'docs preview'" }
    if ((& $scroll) -ne $start) { $failures += "--no-reveal scrolled the sidebar from $start to $(& $scroll)" }
    Invoke-Ctl $state @("session", "select", "--target", $top) | Out-Null
    Start-Sleep -Milliseconds 500
    Invoke-Ctl $state @("session", "select", "--target", $last) | Out-Null
    $revealed = Wait-Until { (& $scroll) -gt $start } 5
    Save-Snapshot $Shell "no-reveal-03-plain-select"
    if (-not $revealed) { $failures += "a plain select left the sidebar at $(& $scroll), not past $start" }
    $failures
}

# a host without the desktop runtime fails only the cases that read the sidebar through UI Automation
try { Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes } catch { }

# Get-SidebarEntries is the drawn sidebar's entries as UI Automation reads them, in order: name, info line and screen rect.
function Get-SidebarEntries([IntPtr]$Sidebar) {
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($Sidebar)
    $item = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::TreeItem)
    foreach ($entry in $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $item)) {
        [pscustomobject]@{ Name = $entry.Current.Name; Info = $entry.Current.HelpText; Rect = $entry.Current.BoundingRectangle; Element = $entry }
    }
}

function Get-SidebarView([IntPtr]$Window) { [AgtermWin32]::VisibleChildren($Window, "agterm-sidebar") | Select-Object -First 1 }

# Get-RowRect is the screen rect of the sidebar's `Row`-th entry from the top, as UI Automation reports it.
function Get-RowRect([IntPtr]$Window, [int]$Row) {
    $view = Get-SidebarView $Window
    if ($view) { @(Get-SidebarEntries $view)[$Row].Rect }
}

# Get-RowPoint is a screen point 40 px into the `Row`-th entry, `At` of the way down it.
function Get-RowPoint([IntPtr]$Window, [int]$Row, [double]$At = 0.5) {
    $rect = Get-RowRect $Window $Row
    if ($rect) { [pscustomobject]@{ X = [int]($rect.X + 40); Y = [int]($rect.Y + $rect.Height * $At) } }
}

function Get-WorkspaceOf([string]$State, [string]$Name) {
    foreach ($workspace in (Invoke-Ctl $State @("tree")).result.tree.workspaces) {
        if (@($workspace.sessions | ? { $_.name -eq $Name }).Count) { return $(if ($workspace.root) { "root" } else { $workspace.name }) }
    }
}

# Mouse in the drawn sidebar (#720), driven through its UI Automation tree: Ctrl clicks mark two sessions, a drag of one moves
# both into another workspace, a drag held by the bottom edge of a short window scrolls on its own and drops past the end.
$shellCases["sidebar-own-drag"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $state = $Shell.State
    New-ShowcaseScene $state
    $failures = [System.Collections.ArrayList]::new()
    $sidebar = [AgtermWin32]::VisibleChildren($window, "agterm-sidebar") | Select-Object -First 1
    if (-not $sidebar) { return @("no drawn sidebar") }
    $names = @(Get-SidebarEntries $sidebar | % Name)
    Note "UI Automation reads: $($names -join ', ')"
    $expected = "scratch notes", "agterm", "sidebar polish", "core tests", "release notes", "screenshots", "ci flakes", "site", "docs", "docs preview"
    if (($names -join "|") -ne ($expected -join "|")) { [void]$failures.Add("UI Automation read '$($names -join ', ')'") }
    $at = {
        param([string]$Name, [double]$Down = 0.5)
        $entry = @(Get-SidebarEntries $sidebar | ? Name -eq $Name)[0]
        if (-not $entry) { return $null }
        $point = [AgtermSidebarKeys]::ToClient($sidebar, [int]($entry.Rect.X + 60), [int]($entry.Rect.Y + $entry.Rect.Height * $Down))
        $point
    }
    $mouse = {
        param([uint32]$Message, $Point, [int]$Keys)
        [AgtermWin32]::PostMessageW($sidebar, $Message, [IntPtr]$Keys, [AgtermWin32]::At($Point.X, $Point.Y)) | Out-Null
        Start-Sleep -Milliseconds 60
    }
    $glide = {
        param($From, $To, [int]$Steps = 8)
        for ($step = 1; $step -le $Steps; $step++) {
            & $mouse 0x0200 ([pscustomobject]@{ X = [int]($From.X + ($To.X - $From.X) * $step / $Steps); Y = [int]($From.Y + ($To.Y - $From.Y) * $step / $Steps) }) 1
        }
    }
    # a click selects release notes, a Ctrl click adds screenshots: marks start from the selection
    $point = & $at "release notes"
    & $mouse 0x0201 $point 1
    & $mouse 0x0202 $point 0
    $point = & $at "screenshots"
    & $mouse 0x0201 $point 9   # MK_LBUTTON | MK_CONTROL
    & $mouse 0x0202 $point 8
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "drag-01-marked"
    $from = & $at "release notes"
    $to = & $at "site"
    & $mouse 0x0201 $from 1
    & $glide $from $to
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "drag-02-over-site"
    & $mouse 0x0202 $to 0
    Wait-Until { (Get-WorkspaceOf $state "screenshots") -eq "site" } 5 | Out-Null
    Save-Snapshot $Shell "drag-03-dropped"
    foreach ($name in "release notes", "screenshots") {
        $now = Get-WorkspaceOf $state $name
        if ($now -ne "site") { [void]$failures.Add("$name is in '$now' after the drag of the marked pair onto site") }
    }
    if ((Get-WorkspaceOf $state "sidebar polish") -ne "agterm") { [void]$failures.Add("the drag took sidebar polish, which was not marked") }
    # a short window: the drag held at the bottom edge scrolls until the last entry shows
    [AgtermSidebarKeys]::MoveWindow($window, 40, 40, 900, 320, $true) | Out-Null
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "drag-04-short"
    $from = & $at "scratch notes"
    $bottom = [pscustomobject]@{ X = $from.X; Y = [AgtermSidebarKeys]::ClientHeight($sidebar) - 4 }
    & $mouse 0x0201 $from 1
    & $glide $from $bottom
    # how far it has to scroll grows with the display scale, so wait for the end rather than a fixed time
    $lastShows = {
        $last = @(Get-SidebarEntries $sidebar)[-1]
        $client = [AgtermSidebarKeys]::ToClient($sidebar, [int]$last.Rect.X, [int]($last.Rect.Y + $last.Rect.Height))
        $client.Y -le [AgtermSidebarKeys]::ClientHeight($sidebar) + 2
    }
    if (-not (Wait-Until $lastShows 8)) { [void]$failures.Add("holding the drag at the bottom left the last entry below the view") }
    & $mouse 0x0200 $bottom 1
    Save-Snapshot $Shell "drag-05-scrolled"
    & $mouse 0x0202 $bottom 0
    Wait-Until { (Get-WorkspaceOf $state "scratch notes") -eq "site" } 5 | Out-Null
    Save-Snapshot $Shell "drag-06-dropped-at-end"
    $now = Get-WorkspaceOf $state "scratch notes"
    if ($now -ne "site") { [void]$failures.Add("scratch notes is in '$now' after the drop past the end, expected site") }
    @($failures)
}

# A selection inside a folded workspace or under a folded parent opens it on screen and leaves its saved fold alone; the
# group folds back once the selection leaves it: at once after a command, after a click once the double-click time has
# passed (upstream #1411). --no-reveal opens nothing, a group unfolded by hand meanwhile stays open, and Collapse Workspaces
# shows the current workspace open while it keeps its saved fold.
$shellCases["sidebar-own-reveal"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $state = $Shell.State
    New-ShowcaseScene $state
    $view = Get-SidebarView $window
    if (-not $view) { return @("no drawn sidebar") }
    $failures = [System.Collections.ArrayList]::new()
    $nodes = Get-SessionNodes $state
    $id = { param($name) @($nodes | ? { $_.name -eq $name })[0].id }
    $workspaces = (Invoke-Ctl $state @("tree")).result.tree.workspaces
    $site = @($workspaces | ? { $_.name -eq "site" })[0].id
    $agterm = @($workspaces | ? { $_.name -eq "agterm" })[0].id
    $shown = { @(Get-SidebarEntries $view | % Name) }
    $collapsed = { param($workspace) @((Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $workspace })[0].collapsed }
    $select = { param($name, [string[]]$extra = @()) Invoke-Ctl $state (@("session", "select", "--target", (& $id $name)) + $extra) | Out-Null }
    $expect = {
        param([string]$what, [scriptblock]$test)
        if (-not (Wait-Until $test 3)) { [void]$failures.Add("$what; the sidebar shows $((& $shown) -join ', ')") }
    }
    & $select "scratch notes"
    Invoke-Ctl $state @("workspace", "collapse", "--target", $site) | Out-Null
    Invoke-Ctl $state @("workspace", "collapse", "--target", $agterm) | Out-Null
    Invoke-Ctl $state @("session", "collapse", "--target", (& $id "sidebar polish")) | Out-Null
    & $expect "site and agterm did not fold" { (& $shown) -notcontains "docs" -and (& $shown) -notcontains "release notes" }
    Save-Snapshot $Shell "reveal-01-folded"

    Note "session select opens the folded workspace on screen and keeps its saved fold"
    & $select "docs"
    & $expect "selecting docs did not open site on screen" { (& $shown) -contains "docs" -and (& $shown) -contains "docs preview" }
    if ((& $collapsed $site) -ne $true) { [void]$failures.Add("the reveal saved site open: tree says collapsed $(& $collapsed $site)") }
    $siteEntry = @(Get-SidebarEntries $view | ? Name -eq "site")[0]
    if ($siteEntry) {
        $pattern = $siteEntry.Element.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($pattern.Current.ExpandCollapseState -ne "Expanded") { [void]$failures.Add("UI Automation reads site $($pattern.Current.ExpandCollapseState) while it shows open") }
    }
    Save-Snapshot $Shell "reveal-02-entered"
    & $select "scratch notes"
    & $expect "site stayed open after the selection left it" { (& $shown) -notcontains "docs" }
    Save-Snapshot $Shell "reveal-03-left"

    Note "a companion under a folded parent in a folded workspace opens both, and both fold back"
    & $select "core tests"
    & $expect "selecting core tests did not open agterm and sidebar polish" { (& $shown) -contains "core tests" }
    Save-Snapshot $Shell "reveal-04-companion"
    if ((& $collapsed $agterm) -ne $true) { [void]$failures.Add("the reveal saved agterm open") }
    & $select "scratch notes"
    & $expect "agterm stayed open after the selection left core tests" { (& $shown) -notcontains "core tests" -and (& $shown) -notcontains "release notes" }

    Note "--no-reveal opens nothing"
    & $select "docs" @("--no-reveal")
    Start-Sleep -Milliseconds 500
    if ((& $shown) -contains "docs") { [void]$failures.Add("session select --no-reveal opened site") }
    & $select "docs"
    & $expect "a plain select of docs, already selected with --no-reveal, did not open site" { (& $shown) -contains "docs" }
    & $select "scratch notes"

    Note "a click on another row folds the group once the double-click time has passed"
    $double = [int](Get-ItemProperty "HKCU:\Control Panel\Mouse").DoubleClickSpeed
    $read = $null
    # a read that outlasts the double-click time proves nothing, so it repeats; a slow VM makes one now and then
    foreach ($try in 1..3) {
        & $select "docs"
        & $expect "selecting docs again did not open site" { (& $shown) -contains "docs" }
        $entry = @(Get-SidebarEntries $view | ? Name -eq "scratch notes")[0]
        $point = [AgtermSidebarKeys]::ToClient($view, [int]($entry.Rect.X + 60), [int]($entry.Rect.Y + $entry.Rect.Height / 2))
        $clock = [Diagnostics.Stopwatch]::StartNew()
        [AgtermWin32]::PostMessageW($view, 0x0201, [IntPtr]1, [AgtermWin32]::At($point.X, $point.Y)) | Out-Null
        [AgtermWin32]::PostMessageW($view, 0x0202, [IntPtr]0, [AgtermWin32]::At($point.X, $point.Y)) | Out-Null
        Start-Sleep -Milliseconds 100
        $soon = @(& $shown)
        if ($clock.ElapsedMilliseconds -lt $double) { $read = $soon; break }
    }
    if ($null -eq $read) { [void]$failures.Add("three reads of the sidebar each outlasted the double-click time") }
    elseif ($read -notcontains "docs") { [void]$failures.Add("site folded under the click, before a second click could follow") }
    if ((Get-SelectedName $state) -ne "scratch notes") { [void]$failures.Add("the click selected '$(Get-SelectedName $state)'") }
    & $expect "site stayed open after the double-click time" { (& $shown) -notcontains "docs" }

    Note "a group unfolded by hand while it shows the selection stays open"
    & $select "docs"
    Invoke-Ctl $state @("workspace", "expand", "--target", $site) | Out-Null
    & $select "scratch notes"
    Start-Sleep -Milliseconds 500
    if ((& $shown) -notcontains "docs") { [void]$failures.Add("site folded after it was unfolded by hand") }
    Invoke-Ctl $state @("workspace", "collapse", "--target", $site) | Out-Null

    Note "Collapse Workspaces shows the current workspace open and keeps its saved fold"
    & $select "docs"
    Invoke-Ctl $state @("sidebar", "collapse") | Out-Null
    Start-Sleep -Milliseconds 300
    if ((& $shown) -notcontains "docs") { [void]$failures.Add("Collapse Workspaces folded the current workspace") }
    if ((& $collapsed $site) -ne $true) { [void]$failures.Add("Collapse Workspaces saved site open") }
    & $select "scratch notes"
    & $expect "site stayed open after Collapse Workspaces and leaving it" { (& $shown) -notcontains "docs" }
    @($failures)
}
