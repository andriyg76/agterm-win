# Named windows: the library in windows.json, each local window's own tree, and window.* driving them.

function Get-Windows([string]$State) { @((Invoke-Ctl $State @("window", "list")).result.windows | ? { -not $_.remote }) }

function Get-WindowSessions([string]$State, [string]$Window) {
    @((Invoke-Ctl $State @("tree", "--window", $Window)).result.tree.workspaces | % { $_.sessions } | % { $_.id })
}

function Get-LocalShellWindows($Shell) { @([AgtermWin32]::Visible($Shell.Process.Id, "agterm-shell")) }

$shellCases["windows"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $first = @(Get-Windows $state)
    if ($first.Count -ne 1 -or $first[0].name -ne "window 1" -or -not $first[0].open -or -not $first[0].active) {
        return @("a fresh state directory lists $($first | ConvertTo-Json -Compress)")
    }
    $one = $first[0].id
    $kept = New-PowerShellSession $state
    if (-not $kept) { return @("no session in the first window") }

    $made = Invoke-Ctl $state @("window", "new", "build")
    if (-not $made.ok) { return @("window new replied $($made | ConvertTo-Json -Compress)") }
    $build = $made.result.id
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 2 } 10)) { $failures += "window new put no second window on screen" }
    $listed = @(Get-Windows $state)
    if (($listed | % { $_.name }) -join "," -ne "window 1,build" -or @($listed | ? { $_.open }).Count -ne 2) {
        $failures += "window list after new reads $($listed | ConvertTo-Json -Compress)"
    }
    if (-not ($listed | ? { $_.id -eq $build }).active) { $failures += "the new window is not the active one" }

    $built = New-PowerShellSession $state @("--window", "build")
    if (-not $built) { return $failures + @("session new --window build made nothing") }
    if ((Get-WindowSessions $state $build) -notcontains $built) { $failures += "the build window's tree does not list its session" }
    if ((Get-WindowSessions $state $one) -contains $built) { $failures += "the first window's tree lists the build window's session" }
    # a request naming a session runs in the window holding it, whichever window is in front
    $selected = Invoke-Ctl $state @("session", "select", "--target", $kept)
    if (-not $selected.ok) { $failures += "selecting the first window's session from the build window replied $($selected | ConvertTo-Json -Compress)" }

    $renamed = Invoke-Ctl $state @("window", "rename", "build", "logs")
    if (-not $renamed.ok -or ((Get-Windows $state) | ? { $_.id -eq $build }).name -ne "logs") { $failures += "window rename replied $($renamed | ConvertTo-Json -Compress)" }
    if ((Invoke-Ctl $state @("window", "rename", $build, " ")).ok) { $failures += "a blank window name was taken" }
    $went = Invoke-Ctl $state @("window", "go", "--to", "next")
    if (-not $went.ok) { $failures += "window go next replied $($went | ConvertTo-Json -Compress)" }

    Note "close and reopen"
    $closed = Invoke-Ctl $state @("window", "close", $build)
    if (-not $closed.ok) { return $failures + @("window close replied $($closed | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 1 } 10)) { $failures += "the closed window is still on screen" }
    if (((Get-Windows $state) | ? { $_.id -eq $build }).open) { $failures += "window list still reads the closed window open" }
    if ((Invoke-Ctl $state @("tree", "--window", $build)).ok) { $failures += "a closed window answered tree" }
    $library = Get-Content (Join-Path $state "windows.json") -Raw | ConvertFrom-Json
    if (($library.windows | ? { $_.id -eq $build }).isOpen -ne $false) { $failures += "windows.json does not keep the window closed: $($library | ConvertTo-Json -Compress -Depth 4)" }
    $opened = Invoke-Ctl $state @("window", "select", "logs")
    if (-not $opened.ok) { return $failures + @("window select replied $($opened | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 2 } 10)) { $failures += "window select did not reopen the window" }
    if ((Get-WindowSessions $state $build) -notcontains $built) { $failures += "the reopened window lost its session" }

    Note "delete"
    $deleted = Invoke-Ctl $state @("window", "delete", $build)
    if (-not $deleted.ok) { return $failures + @("window delete replied $($deleted | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 1 } 10)) { $failures += "the deleted window is still on screen" }
    if (@(Get-Windows $state).Count -ne 1) { $failures += "window list after delete reads $(Get-Windows $state | ConvertTo-Json -Compress)" }
    if (Test-Path (Join-Path $state "windows\$build.json")) { $failures += "the deleted window's tree file is still there" }
    if ((Invoke-Ctl $state @("window", "delete", $one)).ok) { $failures += "the last window was deleted" }
    if ((Get-WindowSessions $state $one) -notcontains $kept) { $failures += "the first window lost its session" }
    $failures
}

$shellCases["window-menu"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $window = Get-ShellWindow $Shell
    if (-not (Run-Command $window "new window" "New Window")) { return @("the command palette has no New Window") }
    $second = Wait-Until { Get-LocalShellWindows $Shell | ? { $_ -ne $window } | Select-Object -First 1 } 10
    if (-not $second) { return @("New Window put no window on screen") }
    if ((Get-Windows $state | % { $_.name }) -join "," -ne "window 1,window 2") { $failures += "the new window is not window 2: $(Get-Windows $state | ConvertTo-Json -Compress)" }

    Note "rename"
    if (-not (Run-Command $second "rename window" "Rename Window…")) { return $failures + @("the command palette has no Rename Window…") }
    # the dialog is modal: nothing but Win32 reaches the app until it closes
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $dialog) { return $failures + @("Rename Window… opened no dialog") }
    Save-Snapshot $Shell "rename-window" $dialog
    [AgtermInput]::SetText([AgtermSettings]::GetDlgItem($dialog, 0xFFFC), "notes")   # the card's text field
    [AgtermWin32]::PostMessageW([AgtermSettings]::GetDlgItem($dialog, 1), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { -not ([AgtermWin32]::Visible($Shell.Process.Id, "#32770")) } 10)) { return $failures + @("the rename dialog stayed open") }
    if (-not (Wait-Until { (Get-Windows $state | % { $_.name }) -join "," -eq "window 1,notes" } 10)) {
        $failures += "the rename did not take: $(Get-Windows $state | ConvertTo-Json -Compress)"
    }

    Note "open window and step"
    if (-not (Run-Command $second "window: window 1" "Window: window 1")) { $failures += "the command palette has no Window: window 1" }
    elseif (-not (Wait-Until { ((Get-Windows $state) | ? { $_.name -eq "window 1" }).active } 10)) { $failures += "Window: window 1 did not raise window 1" }
    if (-not (Run-Command $window "next window" "Next Window")) { $failures += "the command palette has no Next Window" }
    elseif (-not (Wait-Until { ((Get-Windows $state) | ? { $_.name -eq "notes" }).active } 10)) { $failures += "Next Window did not raise notes" }

    Note "close box"
    [AgtermWin32]::PostMessageW($second, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null   # WM_CLOSE
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 1 } 10)) { return $failures + @("closing the second window left it on screen") }
    $notes = (Get-Windows $state) | ? { $_.name -eq "notes" }
    if (-not $notes -or $notes.open) { $failures += "a closed window should stay in the library, closed: $(Get-Windows $state | ConvertTo-Json -Compress)" }
    if ($Shell.Process.HasExited) { $failures += "closing one of two windows quit agterm" }
    $failures
}

# window.resize, move, zoom and minimize, each read back through window.list as on a Mac (#366).
$shellCases["window-geometry"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $node = { @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1 }
    $id = (& $node).id
    if (-not (& $node).geometry) { return @("window list reported no geometry: $(& $node | ConvertTo-Json -Compress)") }

    Note "resize and move, read back in points"
    $resized = Invoke-Ctl $state @("window", "resize", $id, "--width", "900", "--height", "600")
    if (-not $resized.ok -or $resized.result.width -ne 900 -or $resized.result.height -ne 600) { $failures += "resize replied $($resized | ConvertTo-Json -Compress)" }
    if (-not (Invoke-Ctl $state @("window", "move", $id, "--x", "120", "--y", "90")).ok) { $failures += "move failed" }
    $geometry = (& $node).geometry
    if ($geometry.x -ne 120 -or $geometry.y -ne 90 -or $geometry.width -ne 900 -or $geometry.height -ne 600) {
        $failures += "geometry after resize and move is $($geometry | ConvertTo-Json -Compress)"
    }
    Save-Snapshot $Shell "window-geometry" $window
    $huge = Invoke-Ctl $state @("window", "resize", $id, "--width", "99999", "--height", "99999")
    if (-not $huge.ok -or $huge.result.width -ge 99999) { $failures += "an oversized resize was not clamped: $($huge | ConvertTo-Json -Compress)" }
    $range = Invoke-Ctl $state @("window", "move", $id, "--x", "0", "--y", "0", "--display", "99")
    if ($range.ok -or $range.error -notmatch '^display 99 out of range') { $failures += "a missing display replied $($range | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("window", "resize", $id, "--width", "900", "--height", "600") | Out-Null

    Note "zoom maximizes and a second zoom restores"
    Invoke-Ctl $state @("window", "zoom", $id) | Out-Null
    if (-not (Wait-Until { (& $node).zoomed -eq $true } 5) -or -not [AgtermWin32]::IsZoomed($window)) { $failures += "zoom did not maximize: $(& $node | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("window", "zoom", $id) | Out-Null
    if (-not (Wait-Until { (& $node).zoomed -eq $false } 5)) { $failures += "a second zoom did not restore" }
    if ((& $node).geometry.width -ne 900) { $failures += "the restored width is $((& $node).geometry.width), not 900" }

    Note "minimize on and off are idempotent and keep the restore frame"
    Invoke-Ctl $state @("window", "minimize", $id, "on") | Out-Null
    Invoke-Ctl $state @("window", "minimize", $id, "on") | Out-Null
    if (-not (Wait-Until { (& $node).minimized -eq $true } 5) -or -not [AgtermWin32]::IsIconic($window)) { $failures += "minimize on did not minimize" }
    if ((& $node).geometry.width -ne 900) { $failures += "a minimized window reported $((& $node).geometry | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("window", "minimize", $id, "off") | Out-Null
    if (-not (Wait-Until { (& $node).minimized -eq $false } 5) -or [AgtermWin32]::IsIconic($window)) { $failures += "minimize off did not restore" }

    Note "a full-screen window refuses minimize"
    Invoke-Ctl $state @("window", "fullscreen", $id) | Out-Null
    $refused = Invoke-Ctl $state @("window", "minimize", $id, "on")
    if ($refused.ok -or $refused.error -notmatch 'full-screen') { $failures += "minimize under full screen replied $($refused | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("window", "fullscreen", $id) | Out-Null
    $failures
}

# Ctrl+Shift+Q quits from the sidebar and the dashboard, not only from a terminal (#309); the quit question is an ask
# panel under the terminal dialog style, so Esc answers Cancel and the case keeps its window
$shellCases["quit-chord"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $a = New-PowerShellSession $state
    $b = New-PowerShellSession $state @("--no-select")
    if (-not $a -or -not $b) { return @("session new failed") }
    if (-not (Wait-Prompt $state $a)) { return @("the session showed no prompt") }
    Invoke-Ctl $state @("dialog", "style", "terminal") | Out-Null
    $script:InFront = Bring-Front $window
    $ask = {
        param($where)
        Send-Chord $window ([byte]0x51) $true
        $panel = Wait-Until { Get-AskPanel $window } 5
        if (-not $panel) { return "Ctrl+Shift+Q from the $where asked nothing" }
        Save-Snapshot $Shell "quit-from-$where"
        Send-Key $panel 0x1B
        if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { return "Esc left the quit question up over the $where" }
        if ($Shell.Process.HasExited) { return "Cancel on the quit question from the $where quit" }
    }

    Note "sidebar"
    $tree = [AgtermWin32]::VisibleChildren($window, "SysTreeView32") | Select-Object -First 1
    [AgtermInput]::FocusOn($tree)
    if (-not (Wait-Until { [AgtermInput]::FocusOf($window) -eq $tree } 5)) { return $failures + @("the sidebar tree never took focus") }
    $failures += @(& $ask "sidebar")

    Note "dashboard"
    Invoke-Ctl $state @("dashboard", $a, $b) | Out-Null
    if (-not (Wait-Until { @((Invoke-Ctl $state @("tree")).result.tree.dashboardMembers).Count -eq 2 } 5)) { return $failures + @("the dashboard did not open") }
    if (-not (Wait-Until { [AgtermInput]::FocusOf($window) -eq $window } 5)) { return $failures + @("the dashboard did not take the keyboard") }
    $failures += @(& $ask "dashboard")
    Invoke-Ctl $state @("dashboard", "--close") | Out-Null
    @($failures | ? { $_ })
}

# #342: a window another window covers keeps rendering, so it is current when uncovered and in a window capture.
$shellCases["window-covered-renders"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $Shell.Process.Refresh()
    $window = $Shell.Process.MainWindowHandle
    $rect = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($window, [ref]$rect) | Out-Null
    $cover = New-Object System.Windows.Forms.Form
    $cover.FormBorderStyle = "None"
    $cover.StartPosition = "Manual"
    $cover.TopMost = $true
    $cover.ShowInTaskbar = $false
    $cover.BackColor = [System.Drawing.Color]::Magenta
    $cover.Bounds = New-Object System.Drawing.Rectangle ($rect.Left - 20), ($rect.Top - 20), ($rect.Right - $rect.Left + 40), ($rect.Bottom - $rect.Top + 40)
    $failures = @()
    $hash = { param($label) Save-Snapshot $Shell $label $window; (Get-FileHash (Join-Path $Shell.Dir "$label.png")).Hash }
    try {
        $cover.Show()
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 700
        $before = & $hash "covered-before"
        Start-Sleep -Milliseconds 700
        $idle = & $hash "covered-idle"
        if ($before -ne $idle) { Note "the covered window's capture changed with no output (a blinking cursor?)" }
        Invoke-Ctl $state @("session", "type", "--target", $id, "Write-Host ('#' * 60); Write-Host ('#' * 60)`r") | Out-Null
        if (-not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text -match "#{60}" } 10)) {
            return @("the typed command never ran")
        }
        Start-Sleep -Milliseconds 700
        $after = & $hash "covered-after"
        if ($after -eq $idle) { $failures += "a covered window's capture kept its old frame after new output" }
    } finally {
        $cover.Close()
        $cover.Dispose()
    }
    Start-Sleep -Milliseconds 700
    $uncovered = & $hash "uncovered"
    if ($uncovered -eq $idle) { $failures += "the uncovered window still shows the frame from before the output" }
    $failures
}

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermRepaint {
    [DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr window, IntPtr rect, IntPtr region, uint flags);
}
'@

# Get-SidebarPixels is the sidebar's pixels as the window's DWM surface holds them (PrintWindow's full content), so a row
# left stale on screen reads stale here too; a fresh WM_PRINT of the tree would draw it anew.
function Get-SidebarPixels([IntPtr]$Window, [IntPtr]$Tree, [string]$Path) {
    $outer = New-Object AgtermSnapshot+Rect; $inner = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($Window, [ref]$outer) | Out-Null
    [AgtermSnapshot]::GetWindowRect($Tree, [ref]$inner) | Out-Null
    $whole = New-Object System.Drawing.Bitmap ($outer.Right - $outer.Left), ($outer.Bottom - $outer.Top)
    $graphics = [System.Drawing.Graphics]::FromImage($whole)
    $dc = $graphics.GetHdc()
    [AgtermSnapshot]::PrintWindow($Window, $dc, 2) | Out-Null
    $graphics.ReleaseHdc($dc); $graphics.Dispose()
    $area = New-Object System.Drawing.Rectangle ($inner.Left - $outer.Left), ($inner.Top - $outer.Top), ($inner.Right - $inner.Left), ($inner.Bottom - $inner.Top)
    $crop = $whole.Clone($area, $whole.PixelFormat)
    $whole.Dispose()
    $stream = New-Object IO.MemoryStream
    $crop.Save($stream, [System.Drawing.Imaging.ImageFormat]::Bmp)
    $crop.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $crop.Dispose()
    [Convert]::ToBase64String([Security.Cryptography.SHA256]::Create().ComputeHash($stream.ToArray()))
}

# Workspaces and sessions created and deleted in quick succession, rows growing and losing their info line, leave the
# sidebar drawn as a full repaint draws it: no row painted over another (#341).
$shellCases["sidebar-churn"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $Shell.Process.Refresh()
    $window = $Shell.Process.MainWindowHandle
    $tree = Get-Sidebar $window
    if (-not $tree) { return @("no sidebar tree") }
    # straight to agtermctl: Invoke-Ctl pauses and snapshots after every change, which is not quick succession
    $quick = {
        param([string[]]$Arguments)
        $ErrorActionPreference = "Continue"
        $env:AGTERM_STATE_DIR = $state
        try { ((& $ctl @Arguments --json 2>&1 | Out-String).Trim() | ConvertFrom-Json).result.id } catch { $null } finally { Remove-Item Env:AGTERM_STATE_DIR }
    }
    $failures = @()
    for ($round = 0; $round -lt 3; $round++) {
        $made = @()
        for ($i = 0; $i -lt 10; $i++) {
            $made += & $quick @("workspace", "new", "churn $round-$i")
            $session = & $quick @("session", "new", "--command", "cmd.exe")
            if ($session -and $i % 2 -eq 0) { & $quick @("session", "info", "line $i", "--target", $session) | Out-Null }
            if ($session -and $i % 3 -eq 0) { & $quick @("session", "status", "completed", "--target", $session) | Out-Null }
        }
        foreach ($workspace in $made | Select-Object -Skip 1) { if ($workspace) { & $quick @("workspace", "delete", "--target", $workspace) | Out-Null } }
        Start-Sleep -Milliseconds 600
        $before = Get-SidebarPixels $window $tree (Join-Path $Shell.Dir "churn-$round-before.png")
        # RDW_INVALIDATE | RDW_ERASE | RDW_UPDATENOW
        [AgtermRepaint]::RedrawWindow($tree, [IntPtr]::Zero, [IntPtr]::Zero, 0x0001 -bor 0x0004 -bor 0x0100) | Out-Null
        Start-Sleep -Milliseconds 300
        $after = Get-SidebarPixels $window $tree (Join-Path $Shell.Dir "churn-$round-after.png")
        if ($before -ne $after) { $failures += "round $($round): the sidebar changed on a full repaint (churn-$round-before.png vs churn-$round-after.png)" }
    }
    $failures
}

# window.tint colors the window's name in the title bar; Invoke-Ctl snapshots each step for review.
$shellCases["window-tint"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $active = { (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.active } | Select-Object -First 1 }
    $renamed = Invoke-Ctl $state @("window", "rename", "active", "prod")
    if (-not $renamed.ok) { return @("window rename replied $($renamed | ConvertTo-Json -Compress)") }
    $steps = @(
        @{ Args = @("teal"); Tint = "teal"; On = @("name") },
        @{ Args = @("teal", "--on", "icon"); Tint = "teal"; On = @("icon") },
        @{ Args = @("teal", "--on", "name"); Tint = "teal"; On = @("name") },
        @{ Args = @("yellow", "--on", "icon,name"); Tint = "yellow"; On = @("icon", "name") },
        @{ Args = @("indigo"); Tint = "indigo"; On = @("icon", "name") },
        @{ Args = @("#202040"); Tint = "#202040"; On = @("icon", "name") },
        @{ Args = @("clear"); Tint = $null; On = $null })
    foreach ($theme in @("Dracula", "Atom One Light")) {
        $set = Invoke-Ctl $state @("theme", "set", $theme, "--always-dark", "off")
        if (-not $set.ok) { $failures += "theme set $theme replied $($set | ConvertTo-Json -Compress)"; continue }
        Note "$theme`: untinted name"
        Invoke-Ctl $state @("window", "list") | Out-Null
        foreach ($step in $steps) {
            Note "$theme`: window tint $($step.Args -join ' ')"
            $reply = Invoke-Ctl $state (@("window", "tint") + $step.Args)
            if (-not $reply.ok) { $failures += "window tint $($step.Args -join ' ') replied $($reply | ConvertTo-Json -Compress)"; continue }
            $node = & $active
            if ($node.tint -ne $step.Tint -or (@($node.tintOn) -join ",") -ne (@($step.On) -join ",")) {
                $failures += "after window tint $($step.Args -join ' ') window list read $($node | ConvertTo-Json -Compress)"
            }
        }
    }
    Invoke-Ctl $state @("window", "rename", "active", "a much longer window name than fits") | Out-Null
    Note "long name, capsule"
    Invoke-Ctl $state @("window", "tint", "#d55e00", "--on", "name") | Out-Null
    Invoke-Ctl $state @("window", "tint", "clear") | Out-Null
    $rejected = Invoke-Ctl $state @("window", "tint", "clear", "--on", "name")
    if ($rejected.ok) { $failures += "clear with --on should be refused" }
    $made = Invoke-Ctl $state @("window", "new", "staging", "--tint", "green", "--tint-on", "name")
    if (-not $made.ok) { $failures += "window new --tint replied $($made | ConvertTo-Json -Compress)" }
    else {
        $node = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $made.result.id } | Select-Object -First 1
        if ($node.tint -ne "green" -or (@($node.tintOn) -join ",") -ne "name") { $failures += "window new --tint read $($node | ConvertTo-Json -Compress)" }
        Invoke-Ctl $state @("window", "close", $made.result.id) | Out-Null
    }
    $plain = Invoke-Ctl $state @("window", "new", "qa", "--tint", "green")
    if ($plain.ok) {
        $node = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $plain.result.id } | Select-Object -First 1
        if ((@($node.tintOn) -join ",") -ne "name") { $failures += "window new --tint without --tint-on read $($node | ConvertTo-Json -Compress)" }
        Invoke-Ctl $state @("window", "close", $plain.result.id) | Out-Null
    } else { $failures += "window new --tint green replied $($plain | ConvertTo-Json -Compress)" }
    $failures
}

# Pause-ForDemo holds a step on screen for a recording; AGTERM_WIN_DEMO_PAUSE is its length in ms, unset in CI.
function Pause-ForDemo { if ($env:AGTERM_WIN_DEMO_PAUSE) { Start-Sleep -Milliseconds ([int]$env:AGTERM_WIN_DEMO_PAUSE) } }

# Invoke-WindowTintUi tints window `Id` as a user does: a real right click on its drag area opens the window's own menu,
# whose Tint starts on the name, and the palette's Show On rows move it. Real input, since Windows answers a caption's
# right click itself and a posted WM_CONTEXTMENU skips that.
function Invoke-WindowTintUi($Shell, [IntPtr]$Window, [string]$Id) {
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $node = { (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.id -eq $Id } | Select-Object -First 1 }
    $tinted = { param($Color, $On) $read = & $node; $read.tint -eq $Color -and (@($read.tintOn) -join ",") -eq $On }
    Invoke-Ctl $state @("window", "tint", $Id, "clear") | Out-Null
    if (-not (Bring-Front $Window)) { return @("could not bring the window forward") }
    $failures = @()

    Note "right click on the drag area"
    Pause-ForDemo
    $bar = Get-Bar $Window
    $drag = Get-ScreenPoint $Window ([int](($bar.Title[0] + $bar.Title[1]) / 2)) $bar.Middle
    [AgtermInput]::RightClick($drag.X, $drag.Y)
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if (-not $menu) { return @("a right click on the drag area opened no menu") }
    $titles = @([AgtermWin32]::MenuTitles($menu))
    Save-ScreenSnapshot $Shell "window-menu-real"
    Pause-ForDemo
    if ($titles -notcontains "Tint") { Send-Escape $menu; return @("the drag area's menu is not the window's: $($titles -join ',')") }
    $submenu = Open-Submenu $Shell $menu "Tint"
    if (-not $submenu) { Send-Escape $menu; return @("Tint opened no submenu") }
    Pause-ForDemo
    if (-not (Choose-MenuItem $Shell $submenu "Teal")) { return @("the Tint submenu has no Teal: $(@([AgtermWin32]::MenuTitles($submenu)) -join ',')") }
    if (-not (Wait-Until { & $tinted "teal" "name" } 15)) { $failures += "Tint > Teal read $(& $node | ConvertTo-Json -Compress -Depth 4)" }
    Pause-ForDemo

    foreach ($step in @(@{ Title = "Tint Window: Show On Icon"; On = "icon" }, @{ Title = "Tint Window: Show On Icon and Name"; On = "icon,name" },
                        @{ Title = "Tint Window: Show On Name"; On = "name" })) {
        Note $step.Title
        if (-not (Run-Command $Window $step.Title $step.Title)) { $failures += "the palette did not offer $($step.Title)"; continue }
        if (-not (Wait-Until { & $tinted "teal" $step.On } 15)) { $failures += "$($step.Title) read $(& $node | ConvertTo-Json -Compress -Depth 4)" }
        Pause-ForDemo
    }
    Save-Snapshot $Shell "window-tint-ui" $Window
    Invoke-Ctl $state @("window", "tint", $Id, "clear") | Out-Null
    $failures
}

$shellCases["window-tint-ui"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    if (-not (Invoke-Ctl $Shell.State @("window", "rename", "active", "prod")).ok) { return @("window rename failed") }
    $id = ((Invoke-Ctl $Shell.State @("window", "list")).result.windows | ? { $_.active } | Select-Object -First 1).id
    Invoke-WindowTintUi $Shell $window $id
}
