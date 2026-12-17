# Edit > Preferences > Edit Remotes... writes remotes.conf's commented starter when it is missing and opens it with the
# program Windows associates with .conf, else the Open with dialog. Dot-sourced by shell-cases.ps1; it posts the
# menu command as settings-cases.ps1 does, with its $commandMessage.

$editRemotesCommand = 71  # NativeMenu.Command.editRemotes

Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class AgtermOpenWith {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowExW(IntPtr parent, IntPtr after, string className, string title);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, StringBuilder name, int capacity);
    [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    public static void Close(IntPtr window) { PostMessageW(window, 0x0010, IntPtr.Zero, IntPtr.Zero); }  // WM_CLOSE
    // Window finds a visible top-level window of `pid`. FindWindowEx walks every band, where EnumWindows and Get-Process's
    // MainWindowHandle miss OpenWith.exe's immersive dialog.
    public static IntPtr Window(int pid) {
        for (IntPtr window = FindWindowExW(IntPtr.Zero, IntPtr.Zero, null, null); window != IntPtr.Zero;
             window = FindWindowExW(IntPtr.Zero, window, null, null)) {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == pid && IsWindowVisible(window)) return window;
        }
        return IntPtr.Zero;
    }
    // Windows lists `pid`'s top-level windows with their class and visibility, for a failure message.
    public static string Windows(int pid) {
        var list = new StringBuilder();
        for (IntPtr window = FindWindowExW(IntPtr.Zero, IntPtr.Zero, null, null); window != IntPtr.Zero;
             window = FindWindowExW(IntPtr.Zero, window, null, null)) {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != pid) continue;
            var name = new StringBuilder(256);
            GetClassNameW(window, name, 256);
            list.Append(name).Append(IsWindowVisible(window) ? "" : " (hidden)").Append("; ");
        }
        return list.ToString();
    }
}
'@

# Close-OpenedEditor waits for what an Edit command opened `$Name` with and takes its snapshot: an editor window titled
# with it, closed gently and only when the command started it, since an editor may show the file in a window it already
# had and a forced stop could take its other unsaved documents; or, when the type has no program, the Open with dialog
# of a new OpenWith.exe, closed with WM_CLOSE and stopped only when that fails. OpenWith.exe may also open the file itself with the
# type's last pick, so it is not waited on alone. It returns the failure, nothing when something opened.
function Close-OpenedEditor($Shell, [string]$Name, [string]$Snapshot, [datetime]$Started, [int[]]$Before) {
    $opened = Wait-Until {
        Get-Process | % {
            if ($_.Name -eq "OpenWith" -and $Before -notcontains $_.Id) {
                $dialog = [AgtermOpenWith]::Window($_.Id)
                if ($dialog -ne [IntPtr]::Zero) { [pscustomobject]@{ Process = $_; Dialog = $dialog } }
            } elseif ($_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle -like "*$Name*") {
                [pscustomobject]@{ Process = $_; Dialog = [IntPtr]::Zero }
            }
        } | Select-Object -First 1
    } 30
    if (-not $opened) {
        Save-ScreenSnapshot $Shell "$Snapshot-missing"
        $openWith = @(Get-Process OpenWith -ErrorAction SilentlyContinue | ? { $Before -notcontains $_.Id })
        $openWith | % { Stop-Process -Id $_.Id -ErrorAction SilentlyContinue }
        return "showed neither a window titled $Name nor the Open with dialog; OpenWith.exe windows: " +
               (($openWith | % { [AgtermOpenWith]::Windows($_.Id) }) -join " | ")
    }
    Start-Sleep -Milliseconds 500
    $process = $opened.Process
    if ($opened.Dialog -ne [IntPtr]::Zero) {
        Save-ScreenSnapshot $Shell $Snapshot
        [AgtermOpenWith]::Close($opened.Dialog)
        if (-not $process.WaitForExit(5000)) {
            Stop-Process -Id $process.Id -ErrorAction SilentlyContinue
            return "the Open with dialog did not close on WM_CLOSE"
        }
    } else {
        Save-Snapshot $Shell $Snapshot $process.MainWindowHandle
        if ($Before -notcontains $process.Id -and $process.StartTime -ge $Started) { $process.CloseMainWindow() | Out-Null }
    }
}

$shellCases["edit-remotes"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    # a session settles the launch, and the launch's own seed writes the file first, so it cannot race the command's
    if (-not (New-PowerShellSession $state)) { return @("session new failed") }
    $file = Join-Path $state "config\remotes.conf"
    if (-not (Wait-Until { Test-Path $file } 10)) { return @("the launch wrote no $file") }
    Remove-Item $file
    $started = Get-Date
    $before = @(Get-Process | % Id)
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$editRemotesCommand, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Path $file } 10)) { return @("Edit Remotes... wrote no $file") }
    $failures = @()
    $text = Get-Content $file
    $entries = @($text | ? { $_.Trim() -and $_.TrimStart()[0] -ne '#' })
    if ($entries.Count) { $failures += "the starter holds entries: $($entries -join ' | ')" }
    if (-not ($text | ? { $_ -like "# remotes.conf:*" })) { $failures += "the starter lacks its header comment" }
    $editor = Close-OpenedEditor $Shell "remotes.conf" "edit-remotes" $started $before
    if ($editor) { $failures += "Edit Remotes... $editor" }
    $failures
}

# remotes-migration (#568): a launch moves a macOS-format remotes.conf and remote.properties into the TOML remotes.conf
# once, keeps both originals, says so in the notice bar, and lists every remote
$shellPreparations["remotes-migration"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    [IO.File]::WriteAllText((Join-Path $config "remotes.conf"), "# from a Mac`nagterm-mac-host Mac host`n")
    [IO.File]::WriteAllText((Join-Path $config "remote.properties"),
        "agterm-props-wsl = wsl.exe -d agterm-props-wsl -e`nagterm-props-box = docker exec -i {tty} agterm-props-box`n")
}
$shellCases["remotes-migration"] = {
    param($Shell)
    $state = $Shell.State
    $config = Join-Path $state "config"
    $failures = @()
    if (-not (New-PowerShellSession $state)) { return @("session new failed") }
    $text = Get-Content (Join-Path $config "remotes.conf") -Raw
    foreach ($line in @("[remote.agterm-mac-host]`nssh = 'agterm-mac-host'", "[remote.agterm-props-wsl]`ncmd = 'wsl.exe -d agterm-props-wsl -e'",
                        "[remote.agterm-props-box]`ncmd = 'docker exec -i {tty} agterm-props-box'")) {
        if (-not $text.Replace("`r`n", "`n").Contains($line)) { $failures += "remotes.conf lacks $line`: $text" }
    }
    if (Test-Path (Join-Path $config "remote.properties")) { $failures += "remote.properties is still there" }
    foreach ($kept in @("remotes.conf.mac", "remote.properties.migrated")) {
        if (-not (Test-Path (Join-Path $config $kept))) { $failures += "$kept was not kept" }
    }
    $hosts = @((Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.remote } | % { $_.remote.host })
    if (($hosts -join ",") -ne "agterm-mac-host,agterm-props-wsl,agterm-props-box") { $failures += "window list reports remotes '$($hosts -join ',')'" }
    $window = Get-ShellWindow $Shell
    $notice = Wait-Until { $bar = if ($window) { Get-NoticeBar $window }; if ($bar) { (@([AgtermWin32]::TextOf($bar)) -join " ") } } 10
    if ($notice -notmatch "remote\.properties\.migrated") { $failures += "the notice bar shows '$notice'" }
    Save-Snapshot $Shell "remotes-migration"
    $failures
}
