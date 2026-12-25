# agterm as Windows' default terminal (#908): Settings > System's Open console programs in agterm writes the handoff
# chain for this user, a console program started outside a terminal then opens as a session in agterm, and turning it
# off gives HKCU\Console\%%Startup back. The case puts the user's own %%Startup values back whatever happens, since a
# wrong value there sends every console program of the runner's account to a terminal that is gone. Dot-sourced by
# shell-cases.ps1 after settings-cases.ps1 and ssh-link-cases.ps1, whose helpers it uses.

$defaultTerminalClsid = "{5C270304-1889-451F-BBC7-67FB692348ED}"
$startupKey = "HKCU:\Console\%%Startup"

function Get-Delegation([string]$Name) { (Get-ItemProperty -Path $startupKey -Name $Name -ErrorAction SilentlyContinue).$Name }

# Set-DefaultTerminalBox ticks or clears System's box and saves Settings; false when Settings did not open.
function Set-DefaultTerminalBox($Shell, [IntPtr]$Window, [bool]$On) {
    $settings = Open-Settings $Shell $Window "system"
    if (-not $settings) { return $false }
    $box = Get-Control $settings "defaultTerminal"
    if (-not [AgtermSettings]::IsWindowEnabled($box)) { Note "the box is disabled: $([AgtermSettings]::Text((Get-Control $settings 'defaultTerminalState')))" }
    [AgtermSettings]::SendMessageW($box, 0x00F1, [IntPtr]$(if ($On) { 1 } else { 0 }), [IntPtr]::Zero) | Out-Null  # BM_SETCHECK
    if ($On) { Start-Sleep -Milliseconds 500; Save-Snapshot $Shell "default-terminal-settings" $settings }
    [AgtermSettings]::PostMessageW($settings, 0x0111, [IntPtr]1, [IntPtr]::Zero) | Out-Null  # IDOK: Save
    Wait-Until { -not [AgtermSettings]::IsWindow($settings) } 10 | Out-Null
    $true
}

$shellCases["default-terminal"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    Invoke-Ctl $state @("window", "resize", "--width", "900", "--height", "560") | Out-Null
    $failures = @()
    $console = Get-Delegation "DelegationConsole"
    $terminal = Get-Delegation "DelegationTerminal"
    Note "before: DelegationConsole $console, DelegationTerminal $terminal"
    $program = $null
    try {
        Note "Settings > System makes agterm the default terminal"
        if (-not (Set-DefaultTerminalBox $Shell $window $true)) { return @("Settings did not open") }
        if (-not (Wait-Until { (Get-Delegation "DelegationTerminal") -eq $defaultTerminalClsid } 10)) {
            return @("DelegationTerminal is $(Get-Delegation 'DelegationTerminal'), not agterm's $defaultTerminalClsid")
        }

        Note "a console program started outside a terminal opens as a session"
        $before = @(Get-SessionNodes $state | % { $_.id })
        $program = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList '/d /k echo agterm-defterm-case' -PassThru
        $handed = Wait-Until { @(Get-SessionNodes $state | ? { $before -notcontains $_.id }) | Select-Object -First 1 } 30
        if (-not $handed) { $failures += "no session opened for a cmd.exe started with its own console" }
        else {
            $text = Wait-Until { $t = (Invoke-Ctl $state @("session", "text", "--target", $handed.id)).result.text; if ($t -match "agterm-defterm-case") { $t } } 15
            if (-not $text) { $failures += "the handed-over session never showed cmd's output" }
            Invoke-Ctl $state @("session", "type", "--target", $handed.id, "echo typed-into-handoff`r") | Out-Null
            if (-not (Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $handed.id)).result.text -match "typed-into-handoff" } 10)) {
                $failures += "typing into the handed-over session reached no program"
            }
            Start-Sleep -Milliseconds 500
            Save-Snapshot $Shell "default-terminal-session"
            Invoke-Ctl $state @("session", "close", "--target", $handed.id) | Out-Null
            if (-not $program.WaitForExit(10000)) { $failures += "closing the session left cmd.exe running" }
        }

        Note "turning it off gives the choice back"
        Set-DefaultTerminalBox $Shell $window $false | Out-Null
        $restored = Wait-Until { (Get-Delegation "DelegationTerminal") -ne $defaultTerminalClsid } 10
        if (-not $restored) { $failures += "DelegationTerminal is still agterm's after turning it off" }
        elseif ("$(Get-Delegation 'DelegationTerminal')" -ne "$terminal" -and $terminal) {
            $failures += "DelegationTerminal is $(Get-Delegation 'DelegationTerminal'), not the $terminal it was"
        }
    } finally {
        if ($program -and -not $program.HasExited) { Stop-Process -Id $program.Id -Force -ErrorAction SilentlyContinue }
        if ($console) { Set-ItemProperty -Path $startupKey -Name DelegationConsole -Value $console } else { Remove-ItemProperty -Path $startupKey -Name DelegationConsole -ErrorAction SilentlyContinue }
        if ($terminal) { Set-ItemProperty -Path $startupKey -Name DelegationTerminal -Value $terminal } else { Remove-ItemProperty -Path $startupKey -Name DelegationTerminal -ErrorAction SilentlyContinue }
    }
    $failures
}
