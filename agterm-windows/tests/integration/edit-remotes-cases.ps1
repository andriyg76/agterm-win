# File > Settings > Edit Remotes... writes remote.properties' commented starter when it is missing and opens it with the
# program Windows associates with .properties, else the Open with dialog. Dot-sourced by shell-cases.ps1; it posts the
# menu command as settings-cases.ps1 does, with its $commandMessage.

$editRemotesCommand = 71  # NativeMenu.Command.editRemotes

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermOpenWith {
    delegate bool EachWindow(IntPtr window, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EachWindow each, IntPtr data);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    // Window finds a visible top-level window of `pid`, which Get-Process's MainWindowHandle misses for OpenWith.exe.
    public static IntPtr Window(int pid) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((window, data) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == pid && IsWindowVisible(window)) { found = window; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
'@

# Close-OpenedEditor waits for what an Edit command opened `$Name` with and takes its snapshot: an editor window titled
# with it, closed gently and only when the command started it, since an editor may show the file in a window it already
# had and a forced stop could take its other unsaved documents; or, when the type has no program, the Open with dialog
# of a new OpenWith.exe, which holds no document and is stopped. OpenWith.exe may also open the file itself with the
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
        return "showed neither a window titled $Name nor the Open with dialog"
    }
    Start-Sleep -Milliseconds 500
    $process = $opened.Process
    if ($opened.Dialog -ne [IntPtr]::Zero) {
        Save-ScreenSnapshot $Shell $Snapshot
        Stop-Process -Id $process.Id -ErrorAction SilentlyContinue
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
    $file = Join-Path $state "config\remote.properties"
    if (-not (Wait-Until { Test-Path $file } 10)) { return @("the launch wrote no $file") }
    Remove-Item $file
    $started = Get-Date
    $before = @(Get-Process | % Id)
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$editRemotesCommand, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Path $file } 10)) { return @("Edit Remotes... wrote no $file") }
    $failures = @()
    $text = Get-Content $file
    $entries = @($text | ? { $_.Trim() -and $_.TrimStart()[0] -notin @('#', '!') })
    if ($entries.Count) { $failures += "the starter holds entries: $($entries -join ' | ')" }
    if (-not ($text | ? { $_ -like "# remote.properties:*" })) { $failures += "the starter lacks its header comment" }
    $editor = Close-OpenedEditor $Shell "remote.properties" "edit-remotes" $started $before
    if ($editor) { $failures += "Edit Remotes... $editor" }
    $failures
}
