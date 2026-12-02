# File > Settings > Edit Remotes... writes remote.properties' commented starter when it is missing and opens it with the
# program Windows associates with .properties, else the Open with dialog. Dot-sourced by shell-cases.ps1; it posts the
# menu command as settings-cases.ps1 does, with its $commandMessage.

$editRemotesCommand = 71  # NativeMenu.Command.editRemotes

# Close-OpenedEditor waits for what an Edit command opened `$Name` with and takes its snapshot: an editor window titled
# with it, closed gently and only when the command started it, since an editor may show the file in a window it already
# had and a forced stop could take its other unsaved documents; or, when the type has no program, the Open with dialog,
# an OpenWith.exe whose window Get-Process does not report, so the desktop is taken and the process stopped. It returns
# the failure, nothing when something opened.
function Close-OpenedEditor($Shell, [string]$Name, [string]$Snapshot, [datetime]$Started, [int[]]$Before) {
    $opened = Wait-Until { Get-Process | ? { ($_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle -like "*$Name*") -or
                                             ($_.Name -eq "OpenWith" -and $Before -notcontains $_.Id) } | Select-Object -First 1 } 10
    if (-not $opened) { return "showed neither a window titled $Name nor the Open with dialog" }
    Start-Sleep -Seconds 2
    if ($opened.Name -eq "OpenWith") {
        Save-ScreenSnapshot $Shell $Snapshot
        Stop-Process -Id $opened.Id -ErrorAction SilentlyContinue
    } else {
        Save-Snapshot $Shell $Snapshot $opened.MainWindowHandle
        if ($Before -notcontains $opened.Id -and $opened.StartTime -ge $Started) { $opened.CloseMainWindow() | Out-Null }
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
