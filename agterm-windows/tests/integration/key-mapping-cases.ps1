# Settings > Key Mapping: the keymap's folder from native.json, its problems after Reload, Use Default dropped by Cancel and
# moving the keymap back on Save, and the held keyboard layout kept on Save. Dot-sourced by shell-cases.ps1 after $shellPreparations, which it
# fills; uses settings-cases.ps1's helpers.

$shellPreparations["settings-key-mapping"] = {
    param($state)
    $custom = Join-Path $state "custom-config"
    New-Item -ItemType Directory -Force $custom | Out-Null
    # a problem at launch would open a message box, so the bad line comes after the window is up
    Set-Content (Join-Path $custom "keymap.conf") "map ctrl+alt+t new_session"
    Set-Content (Join-Path $state "native.json") (@{ keyMapping = @{ configDirectory = $custom } } | ConvertTo-Json -Compress)
}

$shellCases["settings-key-mapping"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $custom = Join-Path $state "custom-config"
    $path = (Invoke-Ctl $state @("keymap", "list")).result.keymap.path
    if ($path -notlike "*custom-config*") { $failures += "keymap list reads '$path', not the folder native.json names" }
    Add-Content (Join-Path $custom "keymap.conf") "map ctrl+alt+f attach_remote"

    $settings = Open-Settings $Shell $window "keyMapping"
    if (-not $settings) { return $failures + @("Settings did not open") }
    $shown = [AgtermSettings]::Text((Get-Control $settings "configDirectory"))
    if ($shown.TrimEnd("\") -ne $custom) { $failures += "the folder reads '$shown', not '$custom'" }
    if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "defaultConfig"))) { $failures += "Use Default is off for a folder of the user's" }
    Send-Notification $settings "reloadKeymap" 0
    $diagnostics = [AgtermSettings]::Text((Get-Control $settings "keymapDiagnostics"))
    if ($diagnostics -notmatch "'attach_remote' is not available on Windows") { $failures += "after Reload the diagnostics read '$diagnostics'" }
    Save-Snapshot $Shell "settings-key-mapping" $settings

    Send-Notification $settings "defaultConfig" 0
    $shown = [AgtermSettings]::Text((Get-Control $settings "configDirectory"))
    if ($shown.TrimEnd("\") -ne (Join-Path $state "config")) { $failures += "after Use Default the folder reads '$shown'" }
    $diagnostics = [AgtermSettings]::Text((Get-Control $settings "keymapDiagnostics"))
    if ($diagnostics -ne "The keymap in this folder is read on Save.") { $failures += "after Use Default the diagnostics read '$diagnostics'" }
    if ([AgtermSettings]::IsWindowEnabled((Get-Control $settings "defaultConfig"))) { $failures += "Use Default stays on for the default folder" }
    if ((Get-Saved $state).keyMapping.configDirectory -ne $custom) { $failures += "Use Default saved the folder before Save" }
    $path = (Invoke-Ctl $state @("keymap", "list")).result.keymap.path
    if ($path -notlike "*custom-config*") { $failures += "keymap list reads '$path' after Use Default, before Save" }
    if (-not (Close-Settings $settings $false)) { return $failures + @("Cancel did not close Settings") }
    if ((Get-Saved $state).keyMapping.configDirectory -ne $custom) { $failures += "native.json lost the folder after Cancel" }
    $path = (Invoke-Ctl $state @("keymap", "list")).result.keymap.path
    if ($path -notlike "*custom-config*") { $failures += "keymap list reads '$path' after Cancel" }

    $settings = Open-Settings $Shell $window "keyMapping"
    if (-not $settings) { return $failures + @("Settings did not open again") }
    $shown = [AgtermSettings]::Text((Get-Control $settings "configDirectory"))
    if ($shown.TrimEnd("\") -ne $custom) { $failures += "after Cancel the folder reads '$shown', not '$custom'" }
    Send-Notification $settings "defaultConfig" 0

    $layouts = [int][AgtermSettings]::SendMessageW((Get-Control $settings "inputLayout"), 0x0146, [IntPtr]::Zero, [IntPtr]::Zero)  # CB_GETCOUNT
    if ($layouts -lt 2) { $failures += "Layout in agterm lists $layouts rows, no installed layout" }
    if ([AgtermSettings]::IsWindowEnabled((Get-Control $settings "inputLayoutMode"))) { $failures += "Mode is on while the layout is Off" }
    Set-Row $settings "inputLayout" 1
    if (-not [AgtermSettings]::IsWindowEnabled((Get-Control $settings "inputLayoutMode"))) { $failures += "Mode stays off with a layout chosen" }
    Set-Row $settings "inputLayoutMode" 1
    Save-Snapshot $Shell "settings-key-mapping-layout" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + @("Save did not close Settings") }
    if ($null -ne (Get-Saved $state).keyMapping.configDirectory) { $failures += "native.json keeps the folder after Use Default and Save" }
    $path = (Invoke-Ctl $state @("keymap", "list")).result.keymap.path
    if ($path -like "*custom-config*") { $failures += "keymap list still reads '$path' after Use Default and Save" }
    $held = (Get-Saved $state).keyMapping.terminalInputSource
    if ($held -notmatch "^[0-9A-F]{8}$") { $failures += "native.json holds layout '$held'" }
    $mode = (Get-Saved $state).keyMapping.inputSourceMode
    if ($mode -ne "switchOnFocus") { $failures += "native.json holds layout mode '$mode', not switchOnFocus" }
    $failures
}

# agtermctl keymap check (#406): Windows' own keymap rules beside the parser's, with no app involved.
$shellCases["keymap-check"] = {
    param($Shell)
    $ErrorActionPreference = "Continue"
    $failures = @()
    $bad = Join-Path $Shell.State "check-bad.conf"
    Set-Content $bad "map ctrl+shift+c new_session`nmap ctrl+alt+d attach_remote`nmapp x"
    $out = @(& $ctl keymap check $bad 2>&1 | % { "$_" })
    if ($LASTEXITCODE -ne 1) { $failures += "keymap check of a bad file exited $LASTEXITCODE, not 1" }
    foreach ($line in @("line 3: unknown verb 'mapp'", "ctrl+shift+c for 'new_session' is Copy's on Windows", "'attach_remote' is not available on Windows")) {
        if (-not ($out | ? { $_ -like "*$line*" })) { $failures += "keymap check printed no '$line': $($out -join ' | ')" }
    }
    $clean = Join-Path $Shell.State "check-clean.conf"
    Set-Content $clean "map ctrl+alt+t new_session"
    $out = @(& $ctl keymap check $clean 2>&1 | % { "$_" })
    if ($LASTEXITCODE -ne 0 -or ($out -join "") -ne "ok") { $failures += "keymap check of a clean file gave '$($out -join ' | ')' (exit $LASTEXITCODE), not ok" }
    $failures
}
