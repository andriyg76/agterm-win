# The title bar's cases: they send the window the messages Windows sends it (hit tests, clicks, presses on the
# frame's buttons), read the outcome back through Win32 and agtermctl, and check the pixels the bar painted.
# Dot-sourced by shell-cases.ps1 after its helpers; the geometry mirrors TitleBar.swift.

Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class AgtermWin32 {
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct Size { public int X, Y; }
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateFontW(int height, int width, int escapement, int orientation,
        int weight, uint italic, uint underline, uint strike, uint charset, uint precision, uint clip, uint quality, uint pitch, string face);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr item);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr item);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern bool GetTextExtentPoint32W(IntPtr dc, string text, int length, out Size size);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr window, IntPtr dc);
    // MenuTextWidth is a menu tab label's width as nt_title_bar_text_width measures it: 13 px Segoe UI at `dpi`
    public static int MenuTextWidth(string text, uint dpi) {
        IntPtr font = CreateFontW(-(int)Math.Round(13.0 * dpi / 96, MidpointRounding.AwayFromZero), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, "Segoe UI");
        IntPtr dc = GetDC(IntPtr.Zero);
        IntPtr previous = SelectObject(dc, font);
        Size size;
        GetTextExtentPoint32W(dc, text, text.Length, out size);
        SelectObject(dc, previous);
        ReleaseDC(IntPtr.Zero, dc);
        DeleteObject(font);
        return size.X;
    }
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct MonitorInfo { public int Size; public Rect Monitor, Work; public uint Flags; }
    public delegate bool EnumProc(IntPtr window, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc proc, IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, StringBuilder name, int capacity);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Point point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("user32.dll")] public static extern bool GetMonitorInfoW(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr window, IntPtr menu, uint position, out Rect rect);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetMenuStringW(IntPtr menu, uint position, StringBuilder text, int capacity, uint flags);
    [DllImport("user32.dll")] static extern uint GetMenuItemID(IntPtr menu, int position);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    public static string ClassOf(IntPtr window) {
        var name = new StringBuilder(256);
        GetClassNameW(window, name, name.Capacity);
        return name.ToString();
    }

    public static string TextOf(IntPtr window) {
        var text = new StringBuilder(1024);
        GetWindowTextW(window, text, text.Capacity);
        return text.ToString();
    }

    // Visible is the process's visible top-level windows of a class: its main window, a menu (#32768), a dialog (#32770).
    public static IntPtr[] Visible(int pid, string className) { return Owned(pid, className, true); }

    // Owned also lists hidden windows: in session 0, where ssh runs, a window never reads visible.
    public static IntPtr[] Owned(int pid, string className, bool visibleOnly) {
        var found = new List<IntPtr>();
        EnumProc each = delegate(IntPtr window, IntPtr data) {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == pid && (!visibleOnly || IsWindowVisible(window)) && ClassOf(window) == className) found.Add(window);
            return true;
        };
        EnumWindows(each, IntPtr.Zero);
        return found.ToArray();
    }

    public static IntPtr[] VisibleChildren(IntPtr parent, string className) {
        var found = new List<IntPtr>();
        EnumProc each = delegate(IntPtr window, IntPtr data) {
            if (IsWindowVisible(window) && ClassOf(window) == className) found.Add(window);
            return true;
        };
        EnumChildWindows(parent, each, IntPtr.Zero);
        return found.ToArray();
    }

    public static IntPtr At(int x, int y) { return (IntPtr)(((y & 0xFFFF) << 16) | (x & 0xFFFF)); }

    public static string[] MenuTitles(IntPtr menuWindow) {
        IntPtr menu = SendMessageW(menuWindow, 0x01E1, IntPtr.Zero, IntPtr.Zero);
        var titles = new List<string>();
        int count = GetMenuItemCount(menu);
        for (uint i = 0; i < count; i++) {
            var text = new StringBuilder(256);
            if (GetMenuStringW(menu, i, text, text.Capacity, 0x400) > 0)
                titles.Add(text.ToString().Split('\t')[0]);
        }
        return titles.ToArray();
    }

    public static bool MenuItemBounds(IntPtr menuWindow, uint position, out Rect rect) {
        IntPtr menu = SendMessageW(menuWindow, 0x01E1, IntPtr.Zero, IntPtr.Zero);
        return GetMenuItemRect(IntPtr.Zero, menu, position, out rect);
    }

    // MenuIds reads the items of a shown popup menu through MN_GETHMENU; a submenu's id is 0xFFFFFFFF.
    public static uint[] MenuIds(IntPtr menuWindow) {
        IntPtr menu = SendMessageW(menuWindow, 0x01E1, IntPtr.Zero, IntPtr.Zero);
        var ids = new List<uint>();
        int count = GetMenuItemCount(menu);
        for (int i = 0; i < count; i++) ids.Add(GetMenuItemID(menu, i));
        return ids.ToArray();
    }

    [DllImport("user32.dll")] static extern uint GetMenuState(IntPtr menu, uint id, uint flags);

    // MenuEnabled says whether the item titled `title` takes a click: false when it is grayed or there is none.
    public static bool MenuEnabled(IntPtr menuWindow, string title) {
        int position = MenuPosition(menuWindow, title);
        if (position < 0) return false;
        IntPtr menu = SendMessageW(menuWindow, 0x01E1, IntPtr.Zero, IntPtr.Zero);
        return (GetMenuState(menu, (uint)position, 0x400) & 0x3) == 0;
    }

    // MenuPosition is the position of the item titled `title`, counting separators as MenuItemBounds does; -1 if none.
    public static int MenuPosition(IntPtr menuWindow, string title) {
        IntPtr menu = SendMessageW(menuWindow, 0x01E1, IntPtr.Zero, IntPtr.Zero);
        int count = GetMenuItemCount(menu);
        for (uint i = 0; i < count; i++) {
            var text = new StringBuilder(256);
            if (GetMenuStringW(menu, i, text, text.Capacity, 0x400) > 0 && text.ToString().Split('\t')[0] == title) return (int)i;
        }
        return -1;
    }
}
'@

$hitClient = 1; $hitCaption = 2; $hitTop = 12; $hitMinimize = 8; $hitMaximize = 9; $hitClose = 20

function Get-ShellWindow($Shell) {
    Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "agterm-shell") | Select-Object -First 1 } 10
}

# Get-ServerShellWindow is the window of the one agterm-server a case opened, minimized or not.
function Get-ServerShellWindow($Shell, [int]$Seconds = 30) {
    Wait-Until { [AgtermWin32]::Owned($Shell.Process.Id, "agterm-server", $false) | Select-Object -First 1 } $Seconds
}

# Get-Bar is TitleBar's layout at the window's size and dpi: each part's horizontal centre, in client pixels. The overlay
# toggle is hidden by default, as Settings ▸ Interface leaves it on macOS; `$Overlays` is a bar that shows it. `$Names` are
# the tabs' shown names by their English key (session, edit, …), for a bar in another language; the keys stay English.
function Get-Bar([IntPtr]$Window, [double]$SidebarWidthPts = 220, [switch]$Overlays, [hashtable]$Names = @{}) {
    $dpi = [AgtermWin32]::GetDpiForWindow($Window)
    $scaled = { param($v) [int][Math]::Floor(($v * $dpi + 48) / 96) }
    $client = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetClientRect($Window, [ref]$client) | Out-Null
    $width = $client.Right; $action = & $scaled 40; $caption = & $scaled 46; $height = & $scaled 40
    $sidebar = [int][Math]::Round($SidebarWidthPts * $dpi / 96)
    $gap = [int][Math]::Floor($action / 4)
    $toggle = [Math]::Max($action, $sidebar - $action)
    $start = [Math]::Max($sidebar, $toggle + $action) + $gap
    $edge = $width - 3 * $caption
    $actions = @("recent", "scratch", "split") + $(if ($Overlays) { @("overlays") } else { @() }) + @("zoom")
    $n = $actions.Count + 3
    # MenuBarLayout measures a tab in the strip's font; the gap between tabs keeps the 7 px a letter estimate
    $labelW = { param($t) [AgtermWin32]::MenuTextWidth($t, $dpi) + (& $scaled 20) }
    $menuGap = [Math]::Floor((& $scaled 27) / 5)
    # MenuBarLayout: the tabs that leave 120 px of title before the actions; the rest go under a closing "…" tab
    $all = @("Session", "Edit", "View", "Navigate", "Window", "Help")
    $end = $edge - $n * $action - 2 * $gap - (& $scaled 120)
    for ($count = $all.Count; $count -ge 0; $count--) {
        $labels = @($all | Select-Object -First $count) + $(if ($count -lt $all.Count) { @("…") } else { @() })
        $menus = [ordered]@{}; $x = $start
        foreach ($label in $labels) {
            $w = & $labelW $(if ($Names[$label.ToLowerInvariant()]) { $Names[$label.ToLowerInvariant()] } else { $label })
            $menus[$(if ($label -eq "…") { "more" } else { $label.ToLowerInvariant() })] = @($x, ($x + $w))
            $x += $w + $menuGap
        }
        if (-not $menus.Count -or @($menus.Values)[-1][1] -le $end) { break }
    }
    # as MenuBarLayout, a bar with no room even for "…" shows no menu at all
    if ($menus.Count -and @($menus.Values)[-1][1] -gt $end) { $menus = [ordered]@{} }
    $hidden = @($all | Select-Object -Skip $(if ($menus.Contains("more")) { $menus.Count - 1 } else { $all.Count }))
    $edge = $width - 3 * $caption
    $menuEnd = if ($menus.Count) { @($menus.Values)[-1][1] } else { [Math]::Max($sidebar, $toggle + $action) }
    $titleLeft = $menuEnd + $gap
    $titleRight = $edge - $n * $action - 2 * $gap
    $spans = [ordered]@{}
    foreach ($key in $menus.Keys) { $spans[$key] = $menus[$key] }
    $spans.sidebar = @($toggle, ($toggle + $action))
    for ($i = 0; $i -lt $actions.Count; $i++) {
        $spans[$actions[$i]] = @(($edge - ($n - $i) * $action - $gap), ($edge - ($n - $i - 1) * $action - $gap))
    }
    $spans.dashboard = @(($edge - 3 * $action), ($edge - 2 * $action))
    $spans.quick = @(($edge - 2 * $action), ($edge - $action))
    $spans.settings = @(($edge - $action), $edge)
    $spans.minimize = @(($width - 3 * $caption), ($width - 2 * $caption))
    $spans.maximize = @(($width - 2 * $caption), ($width - $caption))
    $spans.close = @(($width - $caption), $width)
    [pscustomobject]@{ Height = $height; Width = $width; Action = $action; Caption = $caption; Middle = [int]($height / 2)
                       MenuMiddle = [int]($height / 2); ContentTop = $height
                       Spans = $spans; Title = @($titleLeft, $titleRight); Hidden = $hidden }
}

function Get-Centre($Bar, [string]$Part) { [int](($Bar.Spans[$Part][0] + $Bar.Spans[$Part][1]) / 2) }

function Get-ScreenPoint([IntPtr]$Window, [int]$X, [int]$Y) {
    $point = New-Object AgtermWin32+Point
    $point.X = $X; $point.Y = $Y
    [AgtermWin32]::ClientToScreen($Window, [ref]$point) | Out-Null
    $point
}

function Get-Hit([IntPtr]$Window, [int]$X, [int]$Y) {
    $screen = Get-ScreenPoint $Window $X $Y
    [int][AgtermWin32]::SendMessageW($Window, 0x0084, [IntPtr]::Zero, [AgtermWin32]::At($screen.X, $screen.Y))
}

# Send-Click is a left click on the client, as the window gets it from the mouse (MK_LBUTTON while it is down).
function Send-Click([IntPtr]$Window, [int]$X, [int]$Y) {
    $at = [AgtermWin32]::At($X, $Y)
    [AgtermWin32]::PostMessageW($Window, 0x0201, [IntPtr]1, $at) | Out-Null
    [AgtermWin32]::PostMessageW($Window, 0x0202, [IntPtr]::Zero, $at) | Out-Null
}

# Send-FrameClick presses and releases a caption button, as Windows reports them with the hit test's code.
function Send-FrameClick([IntPtr]$Window, [int]$Code, [int]$X, [int]$Y) {
    $screen = Get-ScreenPoint $Window $X $Y
    $at = [AgtermWin32]::At($screen.X, $screen.Y)
    [AgtermWin32]::PostMessageW($Window, 0x00A1, [IntPtr]$Code, $at) | Out-Null
    [AgtermWin32]::PostMessageW($Window, 0x00A2, [IntPtr]$Code, $at) | Out-Null
}

function Send-Escape([IntPtr]$Window) {
    [AgtermWin32]::PostMessageW($Window, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
}

function Click-MenuItem([IntPtr]$Menu, [uint32]$Position) {
    $rect = New-Object AgtermWin32+Rect
    if (-not [AgtermWin32]::MenuItemBounds($Menu, $Position, [ref]$rect)) { return $false }
    [AgtermInput]::Click([int](($rect.Left + $rect.Right) / 2), [int](($rect.Top + $rect.Bottom) / 2))
    $true
}

# Get-Shot draws the window as Save-Snapshot does and keeps where its client starts inside the picture.
function Get-Shot([IntPtr]$Window) {
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($Window, [ref]$rect) | Out-Null
    $origin = Get-ScreenPoint $Window 0 0
    $bitmap = New-Object System.Drawing.Bitmap ([Math]::Max(1, $rect.Right - $rect.Left)), ([Math]::Max(1, $rect.Bottom - $rect.Top))
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $dc = $graphics.GetHdc()
    [AgtermSnapshot]::PrintWindow($Window, $dc, 2) | Out-Null
    $graphics.ReleaseHdc($dc)
    $graphics.Dispose()
    [pscustomobject]@{ Bitmap = $bitmap; X = $origin.X - $rect.Left; Y = $origin.Y - $rect.Top }
}

# Show-Pixels writes a client rectangle into the log as text, one character per 2x2 pixels: '#' bright, '+' mid,
# '.' near the bar's background, for a check whose picture is not at hand.
function Show-Pixels($Shot, [string]$Label, [int]$Left, [int]$Right, [int]$Top, [int]$Bottom) {
    Write-Host "    $Label pixels ($Left..$Right x $Top..$Bottom):"
    for ($y = $Top; $y -lt $Bottom; $y += 2) {
        $line = ""
        for ($x = $Left; $x -lt $Right; $x += 2) {
            $px = $x + $Shot.X; $py = $y + $Shot.Y
            if ($px -lt 0 -or $py -lt 0 -or $px -ge $Shot.Bitmap.Width -or $py -ge $Shot.Bitmap.Height) { $line += " "; continue }
            $c = $Shot.Bitmap.GetPixel($px, $py); $v = ($c.R + $c.G + $c.B) / 3
            $line += if ($v -gt 0x90) { "#" } elseif ($v -gt 0x50) { "+" } elseif ($v -gt 0x30) { "-" } else { "." }
        }
        Write-Host "    |$line|"
    }
}

# Get-InkCount counts the pixels in a client rectangle well off the bar's #252526: a glyph's or the title's.
function Get-InkCount($Shot, [int]$Left, [int]$Right, [int]$Top, [int]$Bottom) {
    $ink = 0
    for ($x = $Left; $x -lt $Right; $x += 1) {
        for ($y = $Top; $y -lt $Bottom; $y += 1) {
            $px = $x + $Shot.X; $py = $y + $Shot.Y
            if ($px -lt 0 -or $py -lt 0 -or $px -ge $Shot.Bitmap.Width -or $py -ge $Shot.Bitmap.Height) { continue }
            $c = $Shot.Bitmap.GetPixel($px, $py)
            if (($c.R + $c.G + $c.B) / 3 -gt 0x50) { $ink++ }
        }
    }
    $ink
}

function Get-SessionNodes([string]$State) {
    @((Invoke-Ctl $State @("tree")).result.tree.workspaces | % { $_.sessions } | ? { $_ })
}

$shellCases["title-bar"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    if ([AgtermWin32]::IsZoomed($window)) { [AgtermWin32]::ShowWindow($window, 9) | Out-Null }
    $failures = @()
    $sidebarPts = (Invoke-Ctl $state @("tree")).result.tree.sidebarWidth
    if (-not $sidebarPts) { $sidebarPts = 220 }
    $bar = Get-Bar $window $sidebarPts

    Note "hit tests"
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($window, [ref]$rect) | Out-Null
    $origin = Get-ScreenPoint $window 0 0
    if ($origin.Y -ne $rect.Top) { $failures += "the client starts $($origin.Y - $rect.Top) px below the window's top: Windows' caption is still there" }

    $expected = [ordered]@{ sidebar = $hitClient; scratch = $hitClient; split = $hitClient; zoom = $hitClient; dashboard = $hitClient; quick = $hitClient; settings = $hitClient
                            minimize = $hitMinimize; maximize = $hitMaximize; close = $hitClose }
    foreach ($label in @("session", "edit", "view", "navigate", "window", "help", "more")) {
        if ($bar.Hidden -contains $label -or ($label -eq "more" -and -not $bar.Hidden)) { continue }
        if (-not $bar.Spans[$label] -or (Get-Hit $window (Get-Centre $bar $label) $bar.MenuMiddle) -ne $hitClient) {
            $failures += "the hit test on the $label menu tab is not client"
        }
    }
    foreach ($part in $expected.Keys) {
        $hit = Get-Hit $window (Get-Centre $bar $part) $bar.Middle
        if ($hit -ne $expected[$part]) { $failures += "the hit test on $part is $hit, not $($expected[$part])" }
    }
    $dragX = [int](($bar.Title[0] + $bar.Title[1]) / 2)
    if (($hit = Get-Hit $window $dragX $bar.Middle) -ne $hitCaption) { $failures += "the hit test on the drag area is $hit, not $hitCaption" }
    if (($hit = Get-Hit $window $dragX 1) -ne $hitTop) { $failures += "the hit test on the top edge is $hit, not $hitTop" }
    if (($hit = Get-Hit $window $dragX ($bar.ContentTop + 20)) -ne $hitClient) { $failures += "the hit test under the bar is $hit, not $hitClient" }

    Note "title follows the session"
    $named = Invoke-Ctl $state @("session", "new", "--name", "title-check", "--command", "powershell.exe -NoLogo -NoProfile")
    if (-not $named.ok) { return $failures + @("session new failed: $($named | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { [AgtermWin32]::TextOf($window) -eq "title-check" })) {
        $failures += "the window's title is '$([AgtermWin32]::TextOf($window))', not the selected session's 'title-check'"
    }
    Invoke-Ctl $state @("session", "rename", "--target", $named.result.id, "renamed") | Out-Null
    if (-not (Wait-Until { [AgtermWin32]::TextOf($window) -eq "renamed" })) { $failures += "a rename left the title '$([AgtermWin32]::TextOf($window))'" }

    Note "painted bar"
    Start-Sleep -Milliseconds 500
    $shot = Get-Shot $window
    try {
        $c = $shot.Bitmap.GetPixel($dragX + $shot.X, 2 + $shot.Y)
        if ($c.R -gt 0x20 -or $c.G -gt 0x20 -or $c.B -gt 0x20) {
            $failures += "the bar's background is #{0:X2}{1:X2}{2:X2}, expected dark chrome from the terminal theme" -f $c.R, $c.G, $c.B
        }
        foreach ($part in $bar.Spans.Keys) {
            if ($part -match '^(session|edit|view|navigate|window|help|more)$') { continue }
            $span = $bar.Spans[$part]
            if ((Get-InkCount $shot $span[0] $span[1] 0 $bar.Height) -lt 4) {
                $failures += "the $part button drew no glyph"
                Show-Pixels $shot $part $span[0] $span[1] 0 $bar.Height
            }
        }
        if ($bar.Spans.file -and (Get-InkCount $shot $bar.Spans.file[0] $bar.Spans.file[1] 0 $bar.Height) -lt 8) {
            $failures += "the File tab drew no label"
        }
        if ((Get-InkCount $shot $bar.Title[0] ([Math]::Min($bar.Title[1], $bar.Title[0] + 200)) 0 $bar.Height) -lt 20) {
            $failures += "the bar drew no title"
        }
    } finally {
        Save-Bitmap $shot.Bitmap (Join-Path $Shell.Dir "title-bar.png")
    }

    Note "sidebar toggle preserves the width and restores the footer"
    $footer = [AgtermSettings]::GetDlgItem($window, 8)
    Send-Click $window (Get-Centre $bar "sidebar") $bar.Middle
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.sidebarVisible -eq $false })) {
        $failures += "the title button did not hide the sidebar"
    }
    if ([AgtermWin32]::IsWindowVisible($footer)) { $failures += "the hidden sidebar kept its footer visible" }
    # the hidden sidebar's toggle closes up to the icon, so the restoring click lands there
    Send-Click $window (Get-Centre (Get-Bar $window 0) "sidebar") $bar.Middle
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.sidebarVisible -eq $true })) {
        $failures += "the title button did not restore the sidebar"
    }
    if ((Invoke-Ctl $state @("tree")).result.tree.sidebarWidth -ne $sidebarPts) { $failures += "hiding the sidebar changed its saved width" }

    Note "hiding the focused sidebar gives the terminal the keys"
    $tree = Get-SidebarView $window
    [AgtermInput]::FocusOn($tree)
    if (-not (Wait-Until { [AgtermInput]::FocusOf($window) -eq $tree } 5)) { $failures += "the sidebar tree never took focus" }
    else {
        Invoke-Ctl $state @("sidebar", "hide") | Out-Null
        if (-not (Wait-Until { $f = [AgtermInput]::FocusOf($window); $f -ne [IntPtr]::Zero -and $f -ne $tree } 5)) {
            $failures += "the hidden sidebar kept the keyboard focus"
        }
        Invoke-Ctl $state @("sidebar", "show") | Out-Null
    }

    Note "footer hover changes its background and clears on leave"
    $buttonRect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($footer, [ref]$buttonRect) | Out-Null
    $sample = Get-ScreenPoint $window 0 0
    $sampleX = $buttonRect.Left - $sample.X + 2
    $sampleY = $buttonRect.Top - $sample.Y + 2
    [AgtermWin32]::SetCursorPos(($sample.X + $dragX), ($sample.Y + $bar.Middle)) | Out-Null
    Start-Sleep -Milliseconds 100
    $normal = Get-Shot $window
    try { $normalColor = $normal.Bitmap.GetPixel($sampleX + $normal.X, $sampleY + $normal.Y).ToArgb() }
    finally { $normal.Bitmap.Dispose() }
    [AgtermWin32]::SetCursorPos(($buttonRect.Left + 2), ($buttonRect.Top + 2)) | Out-Null
    Start-Sleep -Milliseconds 100
    $hover = Get-Shot $window
    try { $hoverColor = $hover.Bitmap.GetPixel($sampleX + $hover.X, $sampleY + $hover.Y).ToArgb() }
    finally { $hover.Bitmap.Dispose() }
    if ($normalColor -eq $hoverColor) { $failures += "the footer button has no hover background" }
    [AgtermWin32]::SetCursorPos(($sample.X + $dragX), ($sample.Y + $bar.Middle)) | Out-Null
    Start-Sleep -Milliseconds 100
    $left = Get-Shot $window
    try {
        if ($left.Bitmap.GetPixel($sampleX + $left.X, $sampleY + $left.Y).ToArgb() -ne $normalColor) {
            $failures += "the footer hover did not clear on leave"
        }
    } finally { $left.Bitmap.Dispose() }

    Note "new session from the sidebar footer"
    $before = @(Get-SessionNodes $state).Count
    $footerSession = [AgtermSettings]::GetDlgItem($window, 8)
    if (-not $footerSession -or -not [AgtermWin32]::IsWindowVisible($footerSession)) { $failures += "no visible footer New Session button" }
    else {
        [AgtermWin32]::PostMessageW($footerSession, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
        if (-not $menu) { $failures += "the footer session button opened no launch menu" }
        else {
            if ([AgtermWin32]::MenuTitles($menu) -notcontains "Local Profiles") { $failures += "the footer lost local profiles" }
            if (-not (Click-MenuItem $menu 0)) { $failures += "could not click the footer's default launch item" }
            if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq $before + 1 })) { $failures += "the footer did not launch a session" }
        }
    }

    Note "maximize"
    Send-FrameClick $window $hitMaximize (Get-Centre $bar "maximize") $bar.Middle
    if (-not (Wait-Until { [AgtermWin32]::IsZoomed($window) } 5)) { $failures += "maximize did not maximize" }
    else {
        $monitor = New-Object AgtermWin32+MonitorInfo
        $monitor.Size = [System.Runtime.InteropServices.Marshal]::SizeOf($monitor)
        [AgtermWin32]::GetMonitorInfoW([AgtermWin32]::MonitorFromWindow($window, 2), [ref]$monitor) | Out-Null
        $top = (Get-ScreenPoint $window 0 0).Y
        if ($top -ne $monitor.Work.Top) { $failures += "maximized, the bar starts at $top, not the work area's top $($monitor.Work.Top)" }
        $wide = Get-Bar $window
        if (($hit = Get-Hit $window ([int](($wide.Title[0] + $wide.Title[1]) / 2)) 1) -ne $hitCaption) { $failures += "maximized, the top edge hit tests $hit, not the drag area" }
        Save-Snapshot $Shell "maximized"
        Send-FrameClick $window $hitMaximize (Get-Centre $wide "maximize") $wide.Middle
        if (-not (Wait-Until { -not [AgtermWin32]::IsZoomed($window) } 5)) { $failures += "restore did not restore" }
    }

    Note "minimize"
    Send-FrameClick $window $hitMinimize (Get-Centre $bar "minimize") $bar.Middle
    if (-not (Wait-Until { [AgtermWin32]::IsIconic($window) } 5)) { $failures += "minimize did not minimize" }
    [AgtermWin32]::ShowWindow($window, 9) | Out-Null
    Wait-Until { -not [AgtermWin32]::IsIconic($window) } 5 | Out-Null

    # sessions still run, so close asks first
    Note "close"
    Send-FrameClick $window $hitClose (Get-Centre $bar "close") $bar.Middle
    if (-not (Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -gt 0 } 5)) {
        $failures += "close with running sessions did not ask before quitting"
    }
    Save-ScreenSnapshot $Shell "quit-question"
    $failures
}

# with no session running, close quits at once
$shellCases["title-bar-close"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $bar = Get-Bar $window
    Send-FrameClick $window $hitClose (Get-Centre $bar "close") $bar.Middle
    if (-not $Shell.Process.WaitForExit(10000)) { @("close did not quit within 10 s") }
}

# Title-bar menu tabs open under the label; a right click on the drag area opens the window's menu, on the app icon the
# system menu, on a button nothing
$shellCases["title-bar-menus"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $processId = $Shell.Process.Id
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $sidebarPts = (Invoke-Ctl $Shell.State @("tree")).result.tree.sidebarWidth
    if (-not $sidebarPts) { $sidebarPts = 220 }
    $bar = Get-Bar $window $sidebarPts

    # Test-OverflowMenu opens `$Label` as a submenu of the "…" tab, which holds the menus the bar has no room for
    function Test-OverflowMenu([string]$Label) {
        $title = (Get-Culture).TextInfo.ToTitleCase($Label)
        Send-Click $window (Get-Centre $bar "more") $bar.MenuMiddle
        $more = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
        if (-not $more) { return ,@(@("… opened no menu"), @()) }
        $holds = @([AgtermWin32]::MenuTitles($more) | ? { $_ })
        $menu = Open-Submenu $Shell $more $title
        if (-not $menu) { Send-Escape $more; return ,@(@("… holds $($holds -join ','), not $title"), @()) }
        $titles = [AgtermWin32]::MenuTitles($menu)
        Save-ScreenSnapshot $Shell "$Label-menu"
        Send-Escape $menu; Send-Escape $more
        if (-not (Wait-Until { [AgtermWin32]::Visible($processId, "#32768").Count -eq 0 } 5)) { return ,@(@("Escape did not close …"), $titles) }
        return ,@(@(), $titles)
    }

    function Test-MenuTab([string]$Label) {
        if ($bar.Hidden -contains $Label) { return Test-OverflowMenu $Label }
        if (-not $bar.Spans[$Label]) { return @("no $Label tab in the layout") }
        Send-Click $window (Get-Centre $bar $Label) $bar.MenuMiddle
        $menu = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
        if (-not $menu) { return @("$Label opened no menu") }
        $titles = [AgtermWin32]::MenuTitles($menu)
        $span = $bar.Spans[$Label]
        $under = Get-ScreenPoint $window $span[0] $bar.ContentTop
        $menuRect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($menu, [ref]$menuRect) | Out-Null
        $out = @()
        # a menu taller than the space below the tab is lifted by Windows until it meets the work area's bottom
        Add-Type -AssemblyName System.Windows.Forms
        $work = [System.Windows.Forms.Screen]::FromHandle($window).WorkingArea
        $lifted = $menuRect.Top -lt $under.Y -and $menuRect.Bottom -ge $work.Bottom - 2
        if (([Math]::Abs($menuRect.Top - $under.Y) -gt 4 -and -not $lifted) -or [Math]::Abs($menuRect.Left - $under.X) -gt 12) {
            $out += "$Label opened at ($($menuRect.Left), $($menuRect.Top)), not under $($under.X), $($under.Y)"
        }
        Save-ScreenSnapshot $Shell "$Label-menu"
        Send-Escape $menu
        if (-not (Wait-Until { [AgtermWin32]::Visible($processId, "#32768").Count -eq 0 } 5)) { return $out + @("Escape did not close $Label's menu") }
        return ,@($out, $titles)
    }

    foreach ($expected in @(@("session", "Quit"), @("edit", "Preferences"), @("view", "Find…"), @("navigate", "Go to Attention…"), @("window", "Close Window"), @("help", "About"))) {
        $label = $expected[0]
        $result = Test-MenuTab $label
        if ($result[0].Count -gt 0) { $failures += $result[0] }
        elseif ($result[1] -notcontains $expected[1]) { $failures += "$label lacks $($expected[1]): $($result[1] -join ',')" }
        elseif ($label -eq "help" -and (@($result[1]) -join ",") -ne "Developer Documentation…,Check for Updates…,About") { $failures += "Help holds $($result[1] -join ',')" }
        elseif ($label -eq "navigate" -and $result[1] -contains "Find…") { $failures += "Find is still in Navigate" }
        elseif ($label -eq "session" -and ($result[1] -contains "Close Window" -or $result[1] -notcontains "Remote")) { $failures += "Session holds $($result[1] -join ',')" }
    }

    Note "window menu"
    $drag = Get-ScreenPoint $window ([int](($bar.Title[0] + $bar.Title[1]) / 2)) $bar.Middle
    [AgtermWin32]::PostMessageW($window, 0x007B, $window, [AgtermWin32]::At($drag.X, $drag.Y)) | Out-Null
    $own = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
    if (-not $own) { $failures += "a right click on the drag area opened no menu" }
    else {
        $titles = @([AgtermWin32]::MenuTitles($own))
        $expected = "New Session,New Window,Rename Window…,Show to Other Hosts,Tint,Close Window,Delete Window"
        if ((($titles | ? { $_ }) -join ",") -ne $expected) { $failures += "the drag area's menu holds $($titles -join ',')" }
        Save-ScreenSnapshot $Shell "window-menu"
        Send-Escape $own
        if (-not (Wait-Until { [AgtermWin32]::Visible($processId, "#32768").Count -eq 0 } 5)) { return $failures + @("Escape did not close the window menu") }
    }

    Note "system menu"
    $icon = Get-ScreenPoint $window ([int]($bar.Action / 2)) $bar.Middle
    [AgtermWin32]::PostMessageW($window, 0x007B, $window, [AgtermWin32]::At($icon.X, $icon.Y)) | Out-Null
    $system = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
    if (-not $system) { $failures += "a right click on the app icon opened no menu" }
    else {
        $ids = [AgtermWin32]::MenuIds($system)
        if (-not ($ids -contains 0xF060)) { $failures += "the app icon's menu is not the system menu: ids $($ids -join ',')" }
        Save-ScreenSnapshot $Shell "system-menu"
        Send-Escape $system
        if (-not (Wait-Until { [AgtermWin32]::Visible($processId, "#32768").Count -eq 0 } 5)) { return $failures + @("Escape did not close the system menu") }
    }

    Note "right click on Split"
    $plus = Get-ScreenPoint $window (Get-Centre $bar "split") $bar.Middle
    [AgtermWin32]::PostMessageW($window, 0x007B, $window, [AgtermWin32]::At($plus.X, $plus.Y)) | Out-Null
    Start-Sleep -Milliseconds 1500
    if ([AgtermWin32]::Visible($processId, "#32768").Count -gt 0) { $failures += "a right click on Split opened a menu" }
    Note "Help opens About"
    Send-Click $window (Get-Centre $bar $(if ($bar.Hidden -contains "help") { "more" } else { "help" })) $bar.MenuMiddle
    $helpMenu = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
    if ($helpMenu -and $bar.Hidden -contains "help") { $helpMenu = Open-Submenu $Shell $helpMenu "Help" }
    if ($helpMenu) {
        if (-not (Click-MenuItem $helpMenu 3)) { $failures += "could not click Help → About" }
        $about = Wait-Until {
            [AgtermWin32]::Visible($processId, "#32770") | Where-Object { [AgtermWin32]::TextOf($_) -eq "About agterm" } | Select-Object -First 1
        } 5
        if ($about) {
            $text = ([AgtermWin32]::VisibleChildren($about, "Static") | ForEach-Object { [AgtermWin32]::TextOf($_) }) -join "`n"
            if ($text -notmatch 'Version \d+\.\d+\.\d+ \(agterm \d+\.\d+\.\d+\)') { $failures += "About has no version with its upstream: $text" }
            if ($text -notmatch 'Built \d{4}-\d{2}-\d{2}T') { $failures += "About has no build date: $text" }
            if ($text -notmatch '(?m)^(Installed (from|with) .+|Portable zip|Development build)$') { $failures += "About does not say how it was installed: $text" }
            Save-ScreenSnapshot $Shell "about"
            $buttons = @([AgtermWin32]::VisibleChildren($about, "Button") | ForEach-Object { [AgtermWin32]::TextOf($_) })
            $channelPage = @{ "Installed from Microsoft Store" = "Microsoft Store,"; "Installed with winget" = "winget,"; "Installed with Chocolatey" = "Chocolatey,"
                "Installed with the GitHub installer" = "Release,"; "Portable zip" = "Release," }
            $installLine = @($text -split "`n" | Where-Object { $channelPage.ContainsKey($_) })[0]
            $expectedButtons = "Website,GitHub,$(if ($installLine) { $channelPage[$installLine] })Licenses,Close"
            if (($buttons -join ",") -ne $expectedButtons) { $failures += "About has the buttons $($buttons -join ',')" }
            [AgtermWin32]::PostMessageW($about, 0x0111, [IntPtr]2, [IntPtr]::Zero) | Out-Null   # WM_COMMAND IDCANCEL, as Esc sends it
            $closed = Wait-Until { -not ([AgtermWin32]::Visible($processId, "#32770") | Where-Object { $_ -eq $about }) } 5
            if (-not $closed) { $failures += "Esc did not close About" }
        } else { $failures += "Help → About opened no About dialog" }
    } else { $failures += "Help did not reopen for About" }
    $failures
}

function Get-WindowRect([IntPtr]$Window) {
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($Window, [ref]$rect) | Out-Null
    $rect
}

function Get-Fullscreen([string]$State) { [bool]((Invoke-Ctl $State @("window", "list")).result.windows | Select-Object -First 1).fullscreen }

# Full screen covers the monitor with no title bar, from window.fullscreen and F11, and leaving it puts back the
# bounds a normal window had and the maximized state of a maximized one
$shellCases["fullscreen"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $monitor = New-Object AgtermWin32+MonitorInfo
    $monitor.Size = [System.Runtime.InteropServices.Marshal]::SizeOf($monitor)
    [AgtermWin32]::GetMonitorInfoW([AgtermWin32]::MonitorFromWindow($window, 2), [ref]$monitor) | Out-Null
    $screen = $monitor.Monitor
    $failures = @()
    $before = Get-WindowRect $window
    $bar = Get-Bar $window
    $dragX = [int](($bar.Title[0] + $bar.Title[1]) / 2)

    Note "window fullscreen"
    if (-not (Invoke-Ctl $state @("window", "fullscreen")).ok) { return @("window fullscreen was refused") }
    if (-not (Wait-Until { Get-Fullscreen $state } 5)) { $failures += "window list does not read full screen back" }
    $full = Wait-Until { $r = Get-WindowRect $window; if ($r.Left -eq $screen.Left -and $r.Top -eq $screen.Top -and $r.Right -eq $screen.Right -and $r.Bottom -eq $screen.Bottom) { $r } } 5
    if (-not $full) { $r = Get-WindowRect $window; $failures += "full screen is ($($r.Left),$($r.Top),$($r.Right),$($r.Bottom)), not the monitor's" }
    if ((Get-Hit $window $dragX $bar.Middle) -ne $hitClient) { $failures += "the top of a full-screen window still hits the title bar" }
    Save-ScreenSnapshot $Shell "fullscreen"

    Note "F11 leaves"
    $terminal = [AgtermInput]::FocusOf($window)
    [AgtermWin32]::PostMessageW($terminal, 0x0100, [IntPtr]0x7A, [IntPtr]::Zero) | Out-Null
    [AgtermWin32]::PostMessageW($terminal, 0x0101, [IntPtr]0x7A, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { -not (Get-Fullscreen $state) } 5)) { return $failures + "F11 did not leave full screen" }
    $after = Wait-Until { $r = Get-WindowRect $window; if ($r.Left -eq $before.Left -and $r.Top -eq $before.Top -and $r.Right -eq $before.Right -and $r.Bottom -eq $before.Bottom) { $r } } 5
    if (-not $after) { $r = Get-WindowRect $window; $failures += "leaving put the window at ($($r.Left),$($r.Top),$($r.Right),$($r.Bottom)), not where it was" }
    if ((Get-Hit $window $dragX $bar.Middle) -ne $hitCaption) { $failures += "the title bar did not come back" }

    Note "a maximized window"
    [AgtermWin32]::ShowWindow($window, 3) | Out-Null
    if (-not (Wait-Until { [AgtermWin32]::IsZoomed($window) } 5)) { return $failures + "the window did not maximize" }
    Invoke-Ctl $state @("window", "fullscreen") | Out-Null
    Invoke-Ctl $state @("window", "fullscreen") | Out-Null
    if (Get-Fullscreen $state) { $failures += "two toggles left the window full screen" }
    if (-not (Wait-Until { [AgtermWin32]::IsZoomed($window) } 5)) { $failures += "leaving full screen lost the maximized state" }
    $work = $monitor.Work
    $top = (Get-ScreenPoint $window 0 0).Y
    if ($top -ne $work.Top) { $failures += "back from full screen, the maximized client starts at $top, not the work area's top $($work.Top)" }
    [AgtermWin32]::ShowWindow($window, 9) | Out-Null
    $failures
}

# A window that quits in full screen comes back in full screen, and leaving it returns to the bounds it had before
$shellCases["fullscreen-restore"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $before = Get-WindowRect $window
    if (-not (Invoke-Ctl $state @("window", "fullscreen")).ok) { return @("window fullscreen was refused") }
    if (-not (Wait-Until { Get-Fullscreen $state } 5)) { return @("window list does not read full screen back") }

    Note "quit in full screen"
    [AgtermWin32]::PostMessageW($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE
    if (-not $Shell.Process.WaitForExit(15000)) { return @("the app did not quit on WM_CLOSE") }
    $failures = @()
    if (-not (Get-Saved $state).fullscreen) { $failures += "native.json does not record full screen" }

    Note "restart"
    $again = Start-Shell (Split-Path $Shell.Dir -Leaf) $null @{ CaseWaits = $true }
    $watchdog = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList @("-NoProfile", "-Command",
        "Start-Sleep -Seconds 60; Stop-Process -Id $($again.Process.Id) -Force -ErrorAction SilentlyContinue")
    try {
        if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the restarted app did not answer") }
        if (-not (Wait-Until { Get-Fullscreen $state } 5)) { $failures += "the restarted window is not full screen" }
        $window = Get-ShellWindow $again
        $monitor = New-Object AgtermWin32+MonitorInfo
        $monitor.Size = [System.Runtime.InteropServices.Marshal]::SizeOf($monitor)
        [AgtermWin32]::GetMonitorInfoW([AgtermWin32]::MonitorFromWindow($window, 2), [ref]$monitor) | Out-Null
        $screen = $monitor.Monitor
        $r = Get-WindowRect $window
        if ($r.Left -ne $screen.Left -or $r.Top -ne $screen.Top -or $r.Right -ne $screen.Right -or $r.Bottom -ne $screen.Bottom) {
            $failures += "the restarted full screen is ($($r.Left),$($r.Top),$($r.Right),$($r.Bottom)), not the monitor's"
        }
        Save-ScreenSnapshot $again "fullscreen-restored"
        Invoke-Ctl $state @("window", "fullscreen") | Out-Null
        $after = Wait-Until { $r = Get-WindowRect $window; if ($r.Left -eq $before.Left -and $r.Top -eq $before.Top -and $r.Right -eq $before.Right -and $r.Bottom -eq $before.Bottom) { $r } } 5
        if (-not $after) { $r = Get-WindowRect $window; $failures += "leaving put the window at ($($r.Left),$($r.Top),$($r.Right),$($r.Bottom)), not where it was before the restart" }
    } finally {
        Stop-Process -Id $watchdog.Id -Force -ErrorAction SilentlyContinue
        Stop-Shell $again
    }
    $failures
}

# title-bar-narrow: at 560 wide the bar drops action buttons from the left and moves the sidebar toggle left, so no two
# buttons touch; TitleBarTests checks the spans, this case shoots the bar with the sidebar shown and hidden
$shellCases["title-bar-narrow"] = {
    param($Shell)
    $state = $Shell.State
    $node = @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1
    if (-not $node) { return @("no open window in the tree") }
    $failures = @()
    $resized = Invoke-Ctl $state @("window", "resize", $node.id, "--width", "560", "--height", "420")
    if (-not $resized.ok) { return @("window resize replied $($resized | ConvertTo-Json -Compress)") }
    foreach ($sidebar in @("on", "off")) {
        $set = Invoke-Ctl $state @("sidebar", "visibility", $(if ($sidebar -eq "on") { "show" } else { "hide" }))
        if (-not $set.ok) { $failures += "sidebar $sidebar replied $($set | ConvertTo-Json -Compress)"; continue }
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "title-bar-narrow-sidebar-$sidebar" | Out-Null
    }
    Invoke-Ctl $state @("sidebar", "visibility", "show") | Out-Null
    $failures
}
