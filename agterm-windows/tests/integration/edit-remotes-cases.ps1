# File > Settings > Edit Remotes... writes remote.properties' commented starter when it is missing and opens it in an
# editor. Dot-sourced by shell-cases.ps1; it posts the menu command as settings-cases.ps1 does, with its $commandMessage.

$editRemotesCommand = 71  # NativeMenu.Command.editRemotes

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
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$editRemotesCommand, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Path $file } 10)) { return @("Edit Remotes... wrote no $file") }
    $failures = @()
    $text = Get-Content $file
    $entries = @($text | ? { $_.Trim() -and $_.TrimStart()[0] -notin @('#', '!') })
    if ($entries.Count) { $failures += "the starter holds entries: $($entries -join ' | ')" }
    if (-not ($text | ? { $_ -like "# remote.properties:*" })) { $failures += "the starter lacks its header comment" }
    # whatever Windows opens .properties with, Notepad, or its Open with dialog when the type has no program
    $opened = { Get-CimInstance Win32_Process | ? { $_.CreationDate -ge $started -and ($_.ParentProcessId -eq $Shell.Process.Id -or
                                                     $_.Name -in @("notepad.exe", "OpenWith.exe")) -and
                                                     $_.Name -notin @("powershell.exe", "conhost.exe", "OpenConsole.exe", "zmx.exe") } }
    $editor = Wait-Until { & $opened | % { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue } |
                           ? { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1 } 10
    if (-not $editor) {
        $failures += "Edit Remotes... opened no editor; started since: $((& $opened | % Name) -join ', ')"
    } else {
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "edit-remotes" $editor.MainWindowHandle
        Stop-Process -Id $editor.Id -Force -ErrorAction SilentlyContinue
    }
    $failures
}
