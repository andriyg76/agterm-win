# docker-server-click-file (#443): a path Ctrl+clicked in a server pane goes to the Linux agterm-server as `link.click`,
# which opens the page from its own files and hands it to this window; a path the server cannot find opens nothing. An
# `open` rule takes a server file as a copy here, and Ctrl+Alt+click saves one where the Save dialog says (upstream
# #1465, #1472). No
# local-server twin: agterm-server's link resolution reads POSIX paths only. Dot-sourced by shell-cases.ps1 after
# server-panes-cases.ps1 and link-open-cases.ps1, whose backend and click helpers it uses.

function Invoke-ServerClickFile($Shell, $Backend) {
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.presentation.state -eq "connected" -and $n.presentation.mode -eq "presenter" } 30)) {
        return @("presentation is not a connected presenter: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)")
    }
    if (-not (Wait-Until { (Get-PaneText $state $id "left") -match $Backend.Prompt } 30)) { return @("the server pane never showed a prompt") }
    $path = & $Backend.Write "clicked.md" ([Text.Encoding]::UTF8.GetBytes("# Clicked on the server`n`nopened by **link.click**`n"))
    $terminal = Get-LargestTerminal $window
    if (-not $terminal) { return @("no terminal pane in the server window") }
    $failures = @()

    Note "a server path opens the server's page"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s\n' $path`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($path) } 15)) { return @("$path never printed on the first row") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    $node = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n } } 30
    if (-not $node) {
        $failures += "a Ctrl+click on the server's $path showed no page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress -Depth 4)"
    } else {
        if ($node.htmlOverlays[0].markdown -ne $path) { $failures += "the server page is $($node.htmlOverlays[0] | ConvertTo-Json -Compress -Depth 4), not $path" }
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "server-click-markdown" $window
    }
    & $Backend.Ctl @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the clicked server page left it on Windows" }

    Note "a path the server does not have opens nothing"
    $missing = "/home/agterm/pages/missing.md"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s\n' $missing`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($missing) } 15)) { return $failures + @("$missing never printed on the first row") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    Start-Sleep -Seconds 3
    if ((Get-Node $state $id).htmlOverlays) { $failures += "a click on a path the server does not have opened a page" }

    Note "an open rule takes a server file as a copy here"
    $csv = "a,b`n1,2`n"
    $sheet = & $Backend.Write "table.xlsx" ([Text.Encoding]::UTF8.GetBytes($csv))
    $opened = Join-Path $state "server-opened.txt"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s
' $sheet`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($sheet) } 15)) { return $failures + @("$sheet never printed on the first row") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    $copy = Wait-Until { if (Test-Path $opened) { (Get-Content $opened -Raw).Trim() } } 30
    if (-not $copy) { $failures += "the open rule for *.xlsx never ran on the server's $sheet" }
    elseif ($copy -eq $sheet -or -not (Test-Path -LiteralPath $copy)) { $failures += "the open rule got '$copy', not a copy here" }
    elseif (([IO.File]::ReadAllText($copy) -replace "`r", "") -ne $csv) { $failures += "the copy $copy does not hold the server's file" }
    elseif (-not (Get-Content -LiteralPath $copy -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
        $failures += "the copy $copy of a file no page shows carries no Mark of the Web"
    }

    Note "Ctrl+Alt+click saves a server file here"
    $report = & $Backend.Write "report.txt" ([Text.Encoding]::UTF8.GetBytes("saved from the server`n"))
    $target = Join-Path $state "saved-report.txt"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s
' $report`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($report) } 15)) { return $failures + @("$report never printed on the first row") }
    [AgtermLinkClick]::CtrlAltClick($terminal, 14, 10)
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Where-Object { [AgtermWin32]::TextOf($_) -like "Save*" } | Select-Object -First 1 } 30
    if (-not $dialog) { $failures += "Ctrl+Alt+click on the server's $report showed no Save dialog: $((Get-Node $state $id).hud | ConvertTo-Json -Compress)" }
    else {
        if ([AgtermWin32]::TextOf($dialog) -notlike "*$report on $($Backend.Name)*") { $failures += "the Save dialog is titled '$([AgtermWin32]::TextOf($dialog))'" }
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "server-save-dialog" $dialog
        $filled = @(Complete-SaveDialog $dialog $target)
        if ($filled) {
            $failures += $filled
            [AgtermWin32]::PostMessageW($dialog, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # WM_CLOSE, so the steps after it run
        }
        $saved = Wait-Until { if (Test-Path -LiteralPath $target) { [IO.File]::ReadAllText($target) } } 15
        if (($saved -replace "`r", "") -ne "saved from the server`n") { $failures += "the saved $target holds '$saved'" }
        elseif (-not (Get-Content -LiteralPath $target -Stream Zone.Identifier -ErrorAction SilentlyContinue)) { $failures += "the saved $target carries no Mark of the Web" }
    }

    Note "a server path that names no file says why it was not saved"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s
' $missing`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($missing) } 15)) { return $failures + @("$missing never printed on the first row") }
    [AgtermLinkClick]::CtrlAltClick($terminal, 14, 10)
    $hud = Wait-Until { $h = (Get-Node $state $id).hud; if ($h -and $h.message -like "Save*") { $h } } 30
    if (-not $hud) { $failures += "saving the server's missing $missing showed no panel" }
    else {
        if ($hud.message -notlike "*${missing}: no such file on $($Backend.Name)*") { $failures += "the failed save's panel says '$($hud.message)'" }
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "server-save-failed" $window
    }
    $failures
}

# Complete-SaveDialog types `$Path` into the system Save dialog's file name and presses Save, through the dialog's own
# windows: the File name edit (control 1001 inside its combo box) and the Save button (control 1). UI Automation finds
# the edit only while the dialog has the focus, which a case run from a scheduled task does not give it.
Add-Type -Namespace AgtermSaveDialog -Name Win -MemberDefinition @'
public delegate bool EnumProc(System.IntPtr window, System.IntPtr data);
[System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool EnumChildWindows(System.IntPtr parent, EnumProc proc, System.IntPtr data);
[System.Runtime.InteropServices.DllImport("user32.dll")] static extern int GetDlgCtrlID(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] static extern int GetClassNameW(System.IntPtr window, System.Text.StringBuilder name, int capacity);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] static extern System.IntPtr SendMessageW(System.IntPtr window, uint message, System.IntPtr wParam, string lParam);
[System.Runtime.InteropServices.DllImport("user32.dll")] static extern System.IntPtr SendMessageW(System.IntPtr window, uint message, System.IntPtr wParam, System.IntPtr lParam);
public static System.IntPtr Child(System.IntPtr dialog, string className, int id) {
    System.IntPtr found = System.IntPtr.Zero;
    EnumChildWindows(dialog, (window, data) => {
        var name = new System.Text.StringBuilder(64);
        GetClassNameW(window, name, name.Capacity);
        if (name.ToString() == className && GetDlgCtrlID(window) == id) { found = window; return false; }
        return true;
    }, System.IntPtr.Zero);
    return found;
}
// typed as characters: WM_SETTEXT changes the edit without the notice the dialog reads the name from, so Save kept the default
public static void SetText(System.IntPtr window, string text) {
    SendMessageW(window, 0x00B1, System.IntPtr.Zero, (System.IntPtr)(-1));  // EM_SETSEL, all of it
    SendMessageW(window, 0x0102, (System.IntPtr)8, System.IntPtr.Zero);  // WM_CHAR backspace
    foreach (char c in text) { SendMessageW(window, 0x0102, (System.IntPtr)c, System.IntPtr.Zero); }
}
[System.Runtime.InteropServices.DllImport("user32.dll")] static extern System.IntPtr GetParent(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool PostMessageW(System.IntPtr window, uint message, System.IntPtr wParam, System.IntPtr lParam);
// WM_COMMAND with BN_CLICKED, as the button sends it; BM_CLICK presses by mouse messages, which an inactive dialog can drop
public static void Click(System.IntPtr button) { PostMessageW(GetParent(button), 0x0111, (System.IntPtr)GetDlgCtrlID(button), button); }
'@
function Complete-SaveDialog([IntPtr]$Dialog, [string]$Path) {
    $name = [AgtermSaveDialog.Win]::Child($Dialog, "Edit", 1001)
    if ($name -eq [IntPtr]::Zero) { return @("the Save dialog has no file name field") }
    $save = [AgtermSaveDialog.Win]::Child($Dialog, "Button", 1)
    if ($save -eq [IntPtr]::Zero) { return @("the Save dialog has no Save button") }
    [AgtermSaveDialog.Win]::SetText($name, $Path)
    [AgtermSaveDialog.Win]::Click($save)
    @()
}

# no closures here: run.ps1 dot-sources the case files into its script scope, which a GetNewClosure module cannot see
$shellPreparations["docker-server-click-file"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    Set-Content (Join-Path $config "keymap.conf") "open *.xlsx echo %AGT_PATH%>`"$(Join-Path $state 'server-opened.txt')`""
    Start-DockerRemote $state
}
$shellCaseLimits["docker-server-click-file"] = 300
$shellTeardowns["docker-server-click-file"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-click-file"] = { param($Shell) if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }; Invoke-ServerClickFile $Shell $dockerServerBackend }
