# The sidebar rows' context menus, opened at a row as a right click opens them, and what their items do. Dot-sourced by shell-cases.ps1 after
# title-bar-cases.ps1, whose AgtermWin32 helpers it uses.

# Open-RowMenu opens the context menu of the sidebar's `Row`-th row from the top and returns the menu window.
function Open-RowMenu($Shell, [IntPtr]$Window, [int]$Row) {
    $view = Get-SidebarView $Window
    $point = Get-RowPoint $Window $Row
    if (-not $view -or -not $point) { return $null }
    [AgtermWin32]::PostMessageW($Window, 0x007B, $view, [AgtermWin32]::At($point.X, $point.Y)) | Out-Null
    Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
}

# Choose-MenuItem clicks the item titled `Title` and waits for the menu to close; false when the menu has no such item.
function Choose-MenuItem($Shell, [IntPtr]$Menu, [string]$Title) {
    $position = [AgtermWin32]::MenuPosition($Menu, $Title)
    if ($position -lt 0) { Send-Escape $Menu; return $false }
    $clicked = Click-MenuItem $Menu ([uint32]$position)
    Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768").Count -eq 0 } 5 | Out-Null
    $clicked
}

# Read-Clipboard is the clipboard's text, null while another process holds it open.
function Read-Clipboard { try { Get-Clipboard -Raw -ErrorAction Stop } catch { $null } }

# Copy Name puts a session's and a workspace's name on the clipboard, not the terminal's selection
$shellCases["copy-name"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Get-SessionNodes $state | ? { $_.id -ne $id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    Invoke-Ctl $state @("session", "rename", "Build Box", "--target", $id) | Out-Null
    Invoke-Ctl $state @("workspace", "new", "Release Notes") | Out-Null
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 1 -and (Get-Node $state $id).name -eq "Build Box" } 10)) {
        return @("the window did not settle on one session named Build Box")
    }
    $failures = @()
    Invoke-Ctl $state @("session", "selectall", "--target", $id) | Out-Null
    Set-Clipboard -Value "before"

    Note "session row"
    $menu = Open-RowMenu $Shell $window 0
    if (-not $menu) { return @("a right click on the session row opened no menu") }
    if ([AgtermWin32]::MenuTitles($menu) -notcontains "Rename Session") { $failures += "row 0 is not the session: $([AgtermWin32]::MenuTitles($menu) -join ',')" }
    if (-not (Choose-MenuItem $Shell $menu "Copy Name")) { return $failures + "the session row's menu has no Copy Name" }
    if (-not (Wait-Until { (Read-Clipboard) -ceq "Build Box" } 5)) { $failures += "the clipboard holds '$(Read-Clipboard)', not the session's name" }

    Note "workspace row"
    $menu = Open-RowMenu $Shell $window 1
    if (-not $menu) { return $failures + "a right click on the workspace row opened no menu" }
    if ([AgtermWin32]::MenuTitles($menu) -notcontains "Rename Workspace") { $failures += "row 1 is not the workspace: $([AgtermWin32]::MenuTitles($menu) -join ',')" }
    if (-not (Choose-MenuItem $Shell $menu "Copy Name")) { return $failures + "the workspace row's menu has no Copy Name" }
    if (-not (Wait-Until { (Read-Clipboard) -ceq "Release Notes" } 5)) { $failures += "the clipboard holds '$(Read-Clipboard)', not the workspace's name" }
    $failures
}

# Get-FolderWindows is every Explorer folder window on the desktop, whichever explorer.exe process draws it.
function Get-FolderWindows { @(Get-Process explorer -ErrorAction SilentlyContinue | % { [AgtermWin32]::Visible($_.Id, "CabinetWClass") }) }

# Wait-NewFolderWindow waits for a folder window that was not in `Before`, titled `Title`, and closes it.
function Wait-NewFolderWindow($Before, [string]$Title) {
    $opened = Wait-Until { Get-FolderWindows | ? { $Before -notcontains $_ -and [AgtermWin32]::TextOf($_) -like "$Title*" } | Select-Object -First 1 } 15
    if ($opened) { [AgtermWin32]::PostMessageW($opened, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }   # WM_CLOSE
    [bool]$opened
}

# Reveal in Explorer opens the session's folder in its parent, from the row menu and session.reveal; a folder that
# is gone is refused
$shellCases["reveal-explorer"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $parent = Join-Path $env:TEMP "agterm-reveal-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $dir = Join-Path $parent "work"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    try {
        $id = New-PowerShellSession $state @("--cwd", $dir)
        if (-not $id -or -not (Wait-Until { (Get-Node $state $id).cwd -eq (ConvertTo-WirePath $dir) } 30)) { return @("the session never reported $dir") }
        Get-SessionNodes $state | ? { $_.id -ne $id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
        if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 1 } 10)) { return @("the other sessions did not close") }
        $failures = @()
        $leaf = Split-Path $parent -Leaf
        # without the foreground, the folder window opens behind and is closed, but not required
        $script:InFront = Bring-Front $window

        Note "session.reveal"
        $before = Get-FolderWindows
        $reply = Invoke-Ctl $state @("session", "reveal", "--target", $id)
        if (-not $reply.ok) { $failures += "session reveal refused an existing folder: $($reply.error)" }
        elseif (-not (Wait-NewFolderWindow $before $leaf) -and $script:InFront) { $failures += "session reveal opened no Explorer window on $leaf" }

        Note "row menu"
        $script:InFront = Bring-Front $window
        $before = Get-FolderWindows
        $menu = Open-RowMenu $Shell $window 0
        if (-not $menu) { return $failures + "a right click on the session row opened no menu" }
        if (-not (Choose-MenuItem $Shell $menu "Reveal in Explorer")) { return $failures + "the session row's menu has no Reveal in Explorer" }
        if (-not (Wait-NewFolderWindow $before $leaf) -and $script:InFront) { $failures += "Reveal in Explorer opened no Explorer window on $leaf" }

        Note "a folder that is gone"
        # the shell holds its folder; the session keeps the folder it last reported once the shell exits
        Invoke-Ctl $state @("session", "type", "exit`r", "--target", $id) | Out-Null
        if (-not (Wait-Until { Remove-Item -Recurse -Force $parent -ErrorAction SilentlyContinue; -not (Test-Path $parent) } 15)) {
            return $failures + "$parent could not be removed after the shell exited"
        }
        $reply = Invoke-Ctl $state @("session", "reveal", "--target", $id)
        if ($reply.ok -or $reply.error -ne "session cwd is not an existing directory") { $failures += "session reveal on a removed folder answered $($reply | ConvertTo-Json -Compress)" }
        $failures
    } finally { Remove-Item -Recurse -Force $parent -ErrorAction SilentlyContinue }
}

# Get-Folds is each named workspace's `collapsed`, by name.
function Get-Folds([string]$State) {
    $folds = @{}
    (Invoke-Ctl $State @("tree")).result.tree.workspaces | ? { $_.name } | % { $folds[$_.name] = [bool]$_.collapsed }
    $folds
}

# Expand Workspaces opens every workspace and Collapse Workspaces folds all but the current one, from View and
# sidebar.expand/collapse; a workspace row's fold item is titled for what it does
$shellCases["workspace-folds"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $dev = (Invoke-Ctl $state @("workspace", "new", "dev", "--collapsed")).result.id
    $ops = (Invoke-Ctl $state @("workspace", "new", "ops", "--collapsed")).result.id
    if (-not $dev -or -not $ops) { return @("workspace new did not create dev and ops") }
    $id = New-PowerShellSession $state @("--workspace", $dev)
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Get-SessionNodes $state | ? { $_.id -ne $id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 1 } 10)) { return @("the other sessions did not close") }
    $failures = @()

    Note "sidebar expand and collapse"
    Invoke-Ctl $state @("sidebar", "expand") | Out-Null
    $folds = Get-Folds $state
    if ($folds.dev -or $folds.ops) { $failures += "sidebar expand left dev collapsed=$($folds.dev), ops collapsed=$($folds.ops)" }
    Invoke-Ctl $state @("sidebar", "collapse") | Out-Null
    $folds = Get-Folds $state
    if ($folds.dev -or -not $folds.ops) { $failures += "sidebar collapse gave dev collapsed=$($folds.dev), ops collapsed=$($folds.ops)" }

    # rows top down: dev, its session, ops
    Note "workspace row"
    $menu = Open-RowMenu $Shell $window 2
    if (-not $menu) { return $failures + "a right click on the ops row opened no menu" }
    if ([AgtermWin32]::MenuTitles($menu) -notcontains "Rename Workspace") { $failures += "row 2 is not a workspace: $([AgtermWin32]::MenuTitles($menu) -join ',')" }
    if (-not (Choose-MenuItem $Shell $menu "Expand Workspace")) { return $failures + "the folded ops row's menu has no Expand Workspace" }
    if (-not (Wait-Until { -not (Get-Folds $state).ops } 5)) { $failures += "Expand Workspace left ops folded" }

    Note "View menu"
    $sidebarPts = (Invoke-Ctl $state @("tree")).result.tree.sidebarWidth
    $bar = Get-Bar $window $(if ($sidebarPts) { $sidebarPts } else { 220 })
    Send-Click $window (Get-Centre $bar "view") $bar.MenuMiddle
    $menu = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if (-not $menu) { return $failures + "View opened no menu" }
    if ([AgtermWin32]::MenuTitles($menu) -notcontains "Collapse Workspace") { $failures += "View does not offer the open dev's Collapse Workspace" }
    if (-not (Choose-MenuItem $Shell $menu "Collapse Workspaces")) { return $failures + "View has no Collapse Workspaces" }
    if (-not (Wait-Until { $f = Get-Folds $state; $f.ops -and -not $f.dev } 5)) { $failures += "Collapse Workspaces did not fold ops alone" }
    $failures
}

# Open-Submenu opens the item titled `Title` of an open menu and returns the submenu's window.
function Open-Submenu($Shell, [IntPtr]$Menu, [string]$Title) {
    $before = @([AgtermWin32]::Visible($Shell.Process.Id, "#32768"))
    $position = [AgtermWin32]::MenuPosition($Menu, $Title)
    if ($position -lt 0 -or -not (Click-MenuItem $Menu ([uint32]$position))) { return $null }
    Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | ? { $before -notcontains $_ } | Select-Object -First 1 } 5
}

# Choose-Tint picks Tint > `Title` on the `Row`-th row's menu.
function Choose-Tint($Shell, [IntPtr]$Window, [int]$Row, [string]$Title) {
    $menu = Open-RowMenu $Shell $Window $Row
    if (-not $menu) { return $false }
    $tint = Open-Submenu $Shell $menu "Tint"
    if (-not $tint) { Send-Escape $menu; return $false }
    Choose-MenuItem $Shell $tint $Title
}

# Get-TealSpan is how wide the teal pixels (macOS teal, light or dark) of the sidebar's `Row`-th row spread, 0 with none.
function Get-TealSpan($Shell, [IntPtr]$Window, [int]$Row) {
    $box = Get-RowRect $Window $Row
    $client = Get-ScreenPoint $Window 0 0
    $shot = Get-Shot $Window
    $left = $null
    $right = $null
    for ($x = 0; $x -lt [int]$box.Width; $x++) {
        for ($y = 0; $y -lt [int]$box.Height; $y++) {
            $c = $shot.Bitmap.GetPixel([int]$box.X - $client.X + $x + $shot.X, [int]$box.Y - $client.Y + $y + $shot.Y)
            $light = [Math]::Abs($c.R - 0x30) + [Math]::Abs($c.G - 0xB0) + [Math]::Abs($c.B - 0xC7)
            $dark = [Math]::Abs($c.R - 0x40) + [Math]::Abs($c.G - 0xC8) + [Math]::Abs($c.B - 0xE0)
            if ([Math]::Min($light, $dark) -le 24) {
                if ($null -eq $left) { $left = $x }
                $right = $x
            }
        }
    }
    $shot.Bitmap.Dispose()
    if ($null -eq $left) { 0 } else { $right - $left + 1 }
}

# Tint from the row menus colors a session's dot, then its name, a workspace starting on the last Show On pick, and
# None clears it; the tree reads each back and session.tint's hex shows as the menu's checked Custom entry
$shellCases["sidebar-tint"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Get-SessionNodes $state | ? { $_.id -ne $id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    $workspace = (Invoke-Ctl $state @("workspace", "new", "Tinted")).result.id
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 1 } 10)) { return @("the window did not settle on one session") }
    $failures = @()
    if ((Get-TealSpan $Shell $window 0) -ne 0) { $failures += "an untinted row already shows teal" }

    Note "Tint > Teal starts on the icon"
    if (-not (Choose-Tint $Shell $window 0 "Teal")) { return $failures + "the session row's menu has no Tint > Teal" }
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.tint -eq "teal" -and ($n.tintOn -join ",") -eq "icon" } 5)) {
        $n = Get-Node $state $id
        return $failures + "the session reads back tint '$($n.tint)' on '$($n.tintOn -join ",")', not teal on icon"
    }
    $dot = Wait-Until { $s = Get-TealSpan $Shell $window 0; if ($s -gt 0) { $s } } 5
    if (-not $dot) { $failures += "no teal dot was drawn on the row" }
    Save-ScreenSnapshot $Shell "tint-icon"

    Note "Show On > Name"
    if (-not (Choose-Tint $Shell $window 0 "Name")) { return $failures + "the Tint submenu has no Name" }
    if (-not (Wait-Until { ((Get-Node $state $id).tintOn -join ",") -eq "name" } 5)) { $failures += "Show On > Name did not move the tint to the name" }
    $name = Wait-Until { $s = Get-TealSpan $Shell $window 0; if ($s -gt 2 * $dot) { $s } } 5
    if (-not $name) { $failures += "the teal name is no wider than the dot ($(Get-TealSpan $Shell $window 0) px vs $dot)" }
    Save-ScreenSnapshot $Shell "tint-name"

    Note "a workspace starts on the last Show On pick"
    if (-not (Choose-Tint $Shell $window 1 "Orange")) { return $failures + "the workspace row's menu has no Tint > Orange" }
    $tinted = Wait-Until { (Invoke-Ctl $state @("tree")).result.tree.workspaces | ? { $_.id -eq $workspace -and $_.tint -eq "orange" } } 5
    if (-not $tinted) { $failures += "the workspace did not read back orange" }
    elseif (($tinted.tintOn -join ",") -ne "name") { $failures += "the workspace started on '$($tinted.tintOn -join ",")', not the last pick, name" }

    Note "None clears"
    if (-not (Choose-Tint $Shell $window 0 "None")) { return $failures + "the Tint submenu has no None" }
    if (-not (Wait-Until { -not (Get-Node $state $id).tint } 5)) { $failures += "None left the session tinted" }
    if (-not (Wait-Until { (Get-TealSpan $Shell $window 0) -eq 0 } 5)) { $failures += "a cleared row still shows teal" }

    Note "a hex from session.tint"
    Invoke-Ctl $state @("session", "tint", "#123abc", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).tint -eq "#123abc" } 5)) { $failures += "session tint set #123abc did not read back" }
    $menu = Open-RowMenu $Shell $window 0
    $tint = if ($menu) { Open-Submenu $Shell $menu "Tint" }
    if (-not $tint) { $failures += "the Tint submenu did not open" }
    elseif ([AgtermWin32]::MenuTitles($tint) -notcontains "Custom #123abc") { $failures += "the submenu lists $([AgtermWin32]::MenuTitles($tint) -join ',')" }
    if ($tint) { Send-Escape $tint }
    if ($menu) { Send-Escape $menu }
    $failures
}

# Choose-RowSubmenu picks `Parent` > `Title` on the `Row`-th row's menu.
function Choose-RowSubmenu($Shell, [IntPtr]$Window, [int]$Row, [string]$Parent, [string]$Title) {
    $menu = Open-RowMenu $Shell $Window $Row
    if (-not $menu) { return "row $Row opened no menu" }
    $titles = [AgtermWin32]::MenuTitles($menu) -join ","
    $submenu = Open-Submenu $Shell $menu $Parent
    if (-not $submenu) { Send-Escape $menu; return "row $Row's menu has no $Parent submenu: $titles" }
    $items = [AgtermWin32]::MenuTitles($submenu) -join ","
    if (-not (Choose-MenuItem $Shell $submenu $Title)) { Send-Escape $menu; return "$Parent lists '$items', not $Title" }
    $null
}

$shellCases["companion-moves"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $ids = @{}
    foreach ($name in @("alpha", "beta")) {
        $reply = Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")
        if (-not $reply.ok) { return @("session new $name failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$name] = $reply.result.id
    }
    $reply = Invoke-Ctl $state @("session", "new", "--parent", $ids.alpha, "--name", "logs", "--command", "cmd.exe /d /k")
    if (-not $reply.ok) { return @("session new --parent failed: $($reply | ConvertTo-Json -Compress)") }
    $logs = $reply.result.id
    Get-SessionNodes $state | ? { @($ids.Values) + $logs -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 3 } 10)) { return @("the window did not settle on alpha, logs and beta") }
    Invoke-Ctl $state @("session", "expand", "--target", $ids.alpha) | Out-Null
    $failures = @()

    Note "Move Under beta"
    $problem = Choose-RowSubmenu $Shell $window 1 "Move Under" "beta"
    if ($problem) { return @($problem) }
    if (-not (Wait-Until { (Get-Node $state $logs).parent -eq $ids.beta } 5)) { $failures += "Move Under left logs under '$((Get-Node $state $logs).parent)', not beta" }
    Invoke-Ctl $state @("session", "expand", "--target", $ids.beta) | Out-Null
    Save-Snapshot $Shell "moved-under"

    Note "Move to Top Level promotes it"
    $problem = Choose-RowSubmenu $Shell $window 2 "Move to" "Top Level"
    if ($problem) { return $failures + @($problem) }
    if (-not (Wait-Until { -not (Get-Node $state $logs).parent } 5)) { $failures += "Move to Top Level left logs under '$((Get-Node $state $logs).parent)'" }
    if (@(Get-SessionNodes $state | ? { $_.id -eq $logs }).Count -ne 1) { $failures += "the promoted companion is not the same session" }
    Save-Snapshot $Shell "promoted"
    $menu = Open-RowMenu $Shell $window 2
    if ($menu) {
        if ([AgtermWin32]::MenuTitles($menu) -contains "Move Under") { $failures += "a top-level row offers Move Under" }
        Send-Escape $menu
    }

    # umputun/agterm#1119 (#627): --expect-companions closes the group only while its companions are the ones named
    Note "session close --expect-companions"
    $notes = (Invoke-Ctl $state @("session", "new", "--parent", $ids.alpha, "--name", "notes", "--command", "cmd.exe /d /k", "--no-select")).result.id
    $local = "$((@((Invoke-Ctl $state @("window", "list")).result.windows | ? { -not $_.remote }) | Select-Object -First 1).id)"
    if (-not $notes -or -not $local) { return $failures + @("no companion '$notes' or local window '$local' for the checked close") }
    # a list naming another companion is stale; an empty value would not survive Windows PowerShell's argument passing
    $stale = Invoke-Ctl $state @("session", "close", "--window", $local, "--target", $ids.alpha, "--expect-companions", [guid]::NewGuid().ToString().ToUpper())
    if ($stale.ok -or "$($stale.error)" -notmatch "companions changed") { $failures += "a stale companion list replied $($stale | ConvertTo-Json -Compress)" }
    if (-not (Get-Node $state $ids.alpha)) { $failures += "a refused checked close still closed alpha" }
    $checked = Invoke-Ctl $state @("session", "close", "--window", $local, "--target", $ids.alpha, "--expect-companions", $notes)
    if (-not $checked.ok) { $failures += "the checked close replied $($checked | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { -not (Get-Node $state $ids.alpha) -and -not (Get-Node $state $notes) } 10)) { $failures += "the checked close left alpha or its companion" }
    $failures
}

# Drag-Row drags the `From`-th tree row onto the `To`-th, at `At` of its height: under a third drops before it, the middle
# third on it, over two thirds after it.
function Drag-Row([IntPtr]$Window, [int]$From, [int]$To, [double]$At, [switch]$Hold) {
    $grab = Get-RowPoint $Window $From
    $drop = Get-RowPoint $Window $To $At
    Bring-Front $Window | Out-Null
    if ($Hold) { [AgtermInput]::Hold($grab.X, $grab.Y, $drop.X, $drop.Y) } else { [AgtermInput]::Drag($grab.X, $grab.Y, $drop.X, $drop.Y) }
}

# Click-Row clicks the `Row`-th tree row, with Ctrl (0x11) or Shift (0x10) held when `Key` names one.
function Click-Row([IntPtr]$Window, [int]$Row, [byte]$Key = 0) {
    $point = Get-RowPoint $Window $Row
    Bring-Front $Window | Out-Null
    if ($Key) { [AgtermInput]::ModifiedClick($point.X, $point.Y, $Key) } else { [AgtermInput]::Click($point.X, $point.Y) }
    Start-Sleep -Milliseconds 300
}

# Get-Order lists each workspace's sessions in tree order, a companion as `parent>name`: "top:a,b|dev:c|ops:d".
function Get-Order([string]$State) {
    $workspaces = (Invoke-Ctl $State @("tree")).result.tree.workspaces
    $names = @{}
    $workspaces | % { $_.sessions } | ? { $_ } | % { $names[$_.id] = $_.name }
    # the tree lists the top-level sessions last; the sidebar shows them first
    @(@($workspaces | ? { $_.root }) + @($workspaces | ? { -not $_.root }) | ? { @($_.sessions).Count } | % {
        $label = if ($_.root) { "top" } else { $_.name }
        "${label}:" + (@($_.sessions | % { if ($_.parent) { "$($names[$_.parent])>$($_.name)" } else { $_.name } }) -join ",")
    }) -join "|"
}

$shellCases["sidebar-drag"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    # a new workspace takes the selection, so the top-level sessions come first
    $ids = @{}
    foreach ($name in @("a", "b")) {
        $reply = Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")
        if (-not $reply.ok) { return @("session new $name failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$name] = $reply.result.id
    }
    foreach ($pair in @(@("dev", "c"), @("ops", "d"))) {
        $workspace = (Invoke-Ctl $state @("workspace", "new", $pair[0])).result.id
        $reply = Invoke-Ctl $state @("session", "new", "--name", $pair[1], "--command", "cmd.exe /d /k", "--workspace", $workspace)
        if (-not $reply.ok) { return @("session new in $($pair[0]) failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$pair[1]] = $reply.result.id
    }
    Get-SessionNodes $state | ? { @($ids.Values) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { (Get-Order $state) -eq "top:a,b|dev:c|ops:d" } 10)) { return @("the window settled on '$(Get-Order $state)'") }
    $failures = @()
    $steps = @(
        @("a after b", 0, 1, 0.85, "top:b,a|dev:c|ops:d"),
        @("a onto dev", 1, 2, 0.5, "top:b|dev:c,a|ops:d"),
        @("ops before dev", 4, 1, 0.15, "top:b|ops:d|dev:c,a"),
        @("b nests under d", 0, 2, 0.5, "ops:d,d>b|dev:c,a"),
        @("b promoted before c", 2, 4, 0.15, "ops:d|dev:b,c,a"),
        @("dev onto c is refused", 2, 4, 0.5, "ops:d|dev:b,c,a")
    )
    foreach ($step in $steps) {
        Note "drag $($step[0])"
        Drag-Row $window $step[1] $step[2] $step[3]
        if (-not (Wait-Until { (Get-Order $state) -eq $step[4] } 5)) { $failures += "$($step[0]) left '$(Get-Order $state)', not '$($step[4])'" }
        Save-Snapshot $Shell ($step[0] -replace " ", "-")
    }
    Note "Esc cancels a drag in flight"
    Drag-Row $window 5 4 0.15 -Hold
    Save-Snapshot $Shell "a-held-before-c"
    [AgtermInput]::Press(0x1B)
    [AgtermInput]::Release()
    Start-Sleep -Milliseconds 500
    if ((Get-Order $state) -ne "ops:d|dev:b,c,a") { $failures += "a cancelled drag left '$(Get-Order $state)'" }
    if (@(Get-SessionNodes $state | ? { @($ids.Values) -contains $_.id }).Count -ne 4) { $failures += "a dragged session is not the same session" }
    $failures
}

# sidebar-drag-several (#662, umputun/agterm#1227): Ctrl+click and Shift+click mark rows beside the selection without
# moving it, and a drag of a marked row drags them all: top-level sessions dropped on another's middle nest under it in
# sidebar order, and those companions dropped before a top-level row become top-level there, still in order. A plain click
# clears the marks, so the next drag moves one row.
$shellCases["sidebar-drag-several"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $ids = @{}
    foreach ($name in @("a", "b")) {
        $reply = Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")
        if (-not $reply.ok) { return @("session new $name failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$name] = $reply.result.id
    }
    foreach ($pair in @(@("dev", "c"), @("ops", "d"))) {
        $workspace = (Invoke-Ctl $state @("workspace", "new", $pair[0])).result.id
        $reply = Invoke-Ctl $state @("session", "new", "--name", $pair[1], "--command", "cmd.exe /d /k", "--workspace", $workspace)
        if (-not $reply.ok) { return @("session new in $($pair[0]) failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$pair[1]] = $reply.result.id
    }
    Get-SessionNodes $state | ? { @($ids.Values) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { (Get-Order $state) -eq "top:a,b|dev:c|ops:d" } 10)) { return @("the window settled on '$(Get-Order $state)'") }
    $failures = @()

    # rows: a, b, dev, c, ops, d
    Note "select a, Ctrl+click b, drag b onto d"
    Click-Row $window 0
    if (-not (Wait-Until { (Get-Node $state $ids.a).active } 5)) { return @("a click did not select a") }
    Click-Row $window 1 0x11
    if (-not (Get-Node $state $ids.a).active) { $failures += "Ctrl+click moved the selection off a" }
    $selection = @((Invoke-Ctl $state @("tree")).result.tree.sidebarSelection) -join ","
    if ($selection -ne "$($ids.a),$($ids.b)") { $failures += "tree's sidebarSelection is '$selection', not a and b" }
    Save-Snapshot $Shell "a-and-b-marked"
    Drag-Row $window 1 5 0.5
    if (-not (Wait-Until { (Get-Order $state) -eq "dev:c|ops:d,d>a,d>b" } 5)) { $failures += "a and b onto d left '$(Get-Order $state)'" }
    Save-Snapshot $Shell "nested-under-d"

    # rows: dev, c, ops, d, a, b
    Note "select a, Shift+click b, drag a before c"
    Click-Row $window 4
    Click-Row $window 5 0x10
    Drag-Row $window 4 1 0.15
    if (-not (Wait-Until { (Get-Order $state) -eq "dev:a,b,c|ops:d" } 5)) { $failures += "a and b before c left '$(Get-Order $state)'" }
    Save-Snapshot $Shell "promoted-before-c"

    # rows: dev, a, b, c, ops, d
    Note "a plain click clears the marks: dragging b moves b alone"
    Click-Row $window 1
    Click-Row $window 2 0x11
    Click-Row $window 2
    $selection = @((Invoke-Ctl $state @("tree")).result.tree.sidebarSelection) -join ","
    if ($selection -ne "$($ids.b)") { $failures += "after a plain click tree's sidebarSelection is '$selection', not b alone" }
    Drag-Row $window 2 5 0.5
    if (-not (Wait-Until { (Get-Order $state) -eq "dev:a,c|ops:d,d>b" } 5)) { $failures += "b alone onto d left '$(Get-Order $state)'" }
    if (@(Get-SessionNodes $state | ? { @($ids.Values) -contains $_.id }).Count -ne 4) { $failures += "a dragged session is not the same session" }
    $failures
}

# sidebar-batch-menu (#830, umputun/agterm#1274): a row menu opened on one of several marked sessions acts on all of them,
# as a Mac's selection does: Flag Sessions, Move to, Snooze N Sessions and Close N Sessions, without the one-session items.
$shellCases["sidebar-batch-menu"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $ids = @{}
    foreach ($name in @("a", "b", "c")) {
        $reply = Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")
        if (-not $reply.ok) { return @("session new $name failed: $($reply | ConvertTo-Json -Compress)") }
        $ids[$name] = $reply.result.id
    }
    Invoke-Ctl $state @("workspace", "new", "dev") | Out-Null
    Get-SessionNodes $state | ? { @($ids.Values) -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { (Get-Order $state) -eq "top:a,b,c" } 10)) { return @("the window settled on '$(Get-Order $state)'") }
    $failures = @()

    # rows: a, b, c, dev
    Note "select a, Ctrl+click b, open b's menu"
    Click-Row $window 0
    if (-not (Wait-Until { (Get-Node $state $ids.a).active } 5)) { return @("a click did not select a") }
    Click-Row $window 1 0x11
    $menu = Open-RowMenu $Shell $window 1
    if (-not $menu) { return @("a right click on a marked row opened no menu") }
    $titles = [AgtermWin32]::MenuTitles($menu)
    foreach ($title in @("Flag Sessions", "Snooze 2 Sessions", "Close 2 Sessions", "Move to")) {
        if ($titles -notcontains $title) { $failures += "the menu on two marked sessions has no '$title': $($titles -join ',')" }
    }
    foreach ($title in @("Rename Session", "Copy Name", "New Companion", "Duplicate Session")) {
        if ($titles -contains $title) { $failures += "the menu on two marked sessions still offers '$title'" }
    }
    Save-ScreenSnapshot $Shell "batch-menu"
    if (-not (Choose-MenuItem $Shell $menu "Flag Sessions")) { return $failures + "Flag Sessions could not be picked" }
    if (-not (Wait-Until { (Get-Node $state $ids.a).flagged -and (Get-Node $state $ids.b).flagged } 5)) { $failures += "Flag Sessions did not flag a and b" }
    if ((Get-Node $state $ids.c).flagged) { $failures += "Flag Sessions flagged c, which was not marked" }

    Note "the marks stay: Unflag Sessions, then Move to dev"
    $menu = Open-RowMenu $Shell $window 0
    if (-not $menu) { return $failures + "a right click on a opened no menu" }
    if ([AgtermWin32]::MenuTitles($menu) -notcontains "Unflag Sessions") { $failures += "two flagged marked sessions do not offer Unflag Sessions" }
    $move = Open-Submenu $Shell $menu "Move to"
    if (-not $move -or -not (Choose-MenuItem $Shell $move "dev")) { Send-Escape $menu; return $failures + "Move to > dev could not be picked" }
    if (-not (Wait-Until { (Get-Order $state) -eq "top:c|dev:a,b" } 5)) { $failures += "Move to dev left '$(Get-Order $state)'" }

    # rows: c, dev, a, b
    Note "Snooze 2 Sessions > 1 Hour"
    $menu = Open-RowMenu $Shell $window 3
    if (-not $menu) { return $failures + "a right click on b opened no menu" }
    $snooze = Open-Submenu $Shell $menu "Snooze 2 Sessions"
    if (-not $snooze -or -not (Choose-MenuItem $Shell $snooze "1 Hour")) { Send-Escape $menu; return $failures + "Snooze 2 Sessions > 1 Hour could not be picked" }
    if (-not (Wait-Until { (Get-Node $state $ids.a).snoozeEffectiveUntil -and (Get-Node $state $ids.b).snoozeEffectiveUntil } 5)) {
        $failures += "Snooze 2 Sessions did not snooze a and b"
    }
    if ((Get-Node $state $ids.c).snoozeEffectiveUntil) { $failures += "Snooze 2 Sessions snoozed c, which was not marked" }
    Save-Snapshot $Shell "batch-snoozed"
    $failures
}
