# hooks.conf: a hook line runs under cmd.exe with the event on stdin and AGT_* set, `hooks list`/`hooks reload` read
# it back, File > Settings > Edit Hooks... writes the commented starter when the file is missing, and Reload Hooks
# applies an edit. Dot-sourced by shell-cases.ps1; it posts menu commands as edit-remotes-cases.ps1 does.

$editHooksCommand = 80    # NativeMenu.Command.editHooks
$reloadHooksCommand = 81  # NativeMenu.Command.reloadHooks

$shellPreparations["hooks"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    $out = Join-Path $state "hooks-out"
    New-Item -ItemType Directory -Force $out | Out-Null
    Set-Content (Join-Path $config "hooks.conf") @(
        "on app.launched echo %AGT_EVENT_KIND%> `"$out\launched.txt`""
        "on session.created echo %AGT_SESSION_ID%> `"$out\created.txt`" & more > `"$out\created.json`""
    )
}

$shellCases["hooks"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $out = Join-Path $state "hooks-out"
    $failures = @()
    if (-not (Wait-Until { Test-Path "$out\launched.txt" } 10)) { $failures += "the app.launched hook wrote nothing" }
    elseif ((Get-Content "$out\launched.txt").Trim() -ne "app.launched") { $failures += "AGT_EVENT_KIND was $(Get-Content "$out\launched.txt")" }

    $id = New-PowerShellSession $state
    if (-not $id) { return $failures + @("session new failed") }
    if (-not (Wait-Until { (Test-Path "$out\created.json") -and (Get-Item "$out\created.json").Length -gt 0 } 10)) {
        $failures += "the session.created hook wrote nothing"
    } else {
        if ((Get-Content "$out\created.txt").Trim() -ne $id) { $failures += "AGT_SESSION_ID was $(Get-Content "$out\created.txt"), not $id" }
        $event = Get-Content -Raw "$out\created.json" | ConvertFrom-Json
        if ($event.kind -ne "session.created" -or $event.session -ne $id) { $failures += "stdin held $(Get-Content -Raw "$out\created.json")" }
    }

    $list = Invoke-Ctl $state @("hooks", "list")
    $kinds = @($list.result.hooks.hooks | % kind)
    if (-not $list.ok -or ($kinds -join ",") -ne "app.launched,session.created") { $failures += "hooks list replied $($list | ConvertTo-Json -Compress -Depth 6)" }

    $file = Join-Path $state "config\hooks.conf"
    Add-Content $file "bogus line"
    $reload = Invoke-Ctl $state @("hooks", "reload")
    if (-not $reload.ok -or $reload.result.count -ne 1) { $failures += "hooks reload replied $($reload | ConvertTo-Json -Compress)" }

    $settings = Open-Settings $Shell $window "keyMapping"
    if (-not $settings) { return $failures + @("Settings did not open") }
    $shown = [AgtermSettings]::Text((Get-Control $settings "hooksDiagnostics"))
    if ($shown -notmatch "line 3: unknown verb 'bogus'") { $failures += "Settings' Hooks diagnostics read '$shown'" }
    Set-Content $file "on status echo x"
    Send-Notification $settings "reloadHooks" 0
    $shown = [AgtermSettings]::Text((Get-Control $settings "hooksDiagnostics"))
    if ($shown -ne "No issues.") { $failures += "after the Hooks Reload the diagnostics read '$shown'" }
    Save-Snapshot $Shell "settings-hooks" $settings
    if (-not (Close-Settings $settings $false)) { return $failures + @("Cancel did not close Settings") }

    Set-Content $file "on session.closed echo %AGT_SESSION_ID%> `"$out\closed.txt`""
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$reloadHooksCommand, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { @((Invoke-Ctl $state @("hooks", "list")).result.hooks.hooks | % kind) -join "," -eq "session.closed" } 10)) {
        $failures += "Reload Hooks did not apply the edited file"
    }
    Invoke-Ctl $state @("session", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { Test-Path "$out\closed.txt" } 10)) { $failures += "the reloaded session.closed hook wrote nothing" }

    Remove-Item $file
    $started = Get-Date
    [AgtermSettings]::PostMessageW($window, $commandMessage, [IntPtr]$editHooksCommand, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { Test-Path $file } 10)) { return $failures + @("Edit Hooks... wrote no $file") }
    $text = Get-Content $file
    $entries = @($text | ? { $_.Trim() -and $_.TrimStart()[0] -ne '#' })
    if ($entries.Count) { $failures += "the starter holds entries: $($entries -join ' | ')" }
    if (-not ($text | ? { $_ -like "*cmd.exe /d /s /c*" })) { $failures += "the starter does not name cmd.exe" }
    $opened = { Get-CimInstance Win32_Process | ? { $_.CreationDate -ge $started -and ($_.ParentProcessId -eq $Shell.Process.Id -or
                                                     $_.Name -eq "notepad.exe") -and
                                                     $_.Name -notin @("powershell.exe", "conhost.exe", "OpenConsole.exe", "zmx.exe", "cmd.exe", "more.com") } }
    $editor = Wait-Until { & $opened | % { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue } |
                           ? { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1 } 10
    if (-not $editor) {
        $failures += "Edit Hooks... opened no editor; started since: $((& $opened | % Name) -join ', ')"
    } else {
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "edit-hooks" $editor.MainWindowHandle
        Stop-Process -Id $editor.Id -Force -ErrorAction SilentlyContinue
    }
    $failures
}
