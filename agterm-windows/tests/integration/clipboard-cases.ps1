# A program's OSC 52 write reaches the Windows clipboard under Settings > General > Programs may set the clipboard:
# Allow writes, Never drops, Ask first asks and writes on Allow. Dot-sourced by shell-cases.ps1 after settings-cases.ps1,
# whose Open-Settings, Set-Row, Close-Settings and Get-Saved it uses, and sidebar-menu-cases.ps1's Read-Clipboard.

# Send-Osc52 has the session's PowerShell print an OSC 52 write of `$Base64`.
function Send-Osc52([string]$State, [string]$Id, [string]$Base64) {
    Invoke-Ctl $State @("session", "type", "--target", $Id, "Write-Host -NoNewline ([char]27 + ']52;c;$Base64' + [char]7)`r") | Out-Null
}

function Set-ClipboardWrite($Shell, [IntPtr]$Window, [int]$Row) {
    $settings = Open-Settings $Shell $Window
    if (-not $settings) { return $false }
    Set-Row $settings "clipboardWrite" $Row
    Close-Settings $settings $true
}

$shellCases["clipboard-write"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $failures = @()

    Note "Allow, the default"
    Set-Clipboard -Value "before"
    Send-Osc52 $state $id "bHo="
    if (-not (Wait-Until { (Read-Clipboard) -eq "lz" } 10)) { $failures += "an OSC 52 write left the clipboard '$(Read-Clipboard)', not 'lz'" }

    Note "Never"
    if (-not (Set-ClipboardWrite $Shell $window 2)) { return $failures + @("Settings did not take Never") }
    $saved = (Get-Saved $state).general.clipboardWrite
    if ($saved -ne "deny") { $failures += "native.json general.clipboardWrite is '$saved', not 'deny'" }
    Set-Clipboard -Value "kept"
    Send-Osc52 $state $id "bm8="
    Start-Sleep -Seconds 2
    if ((Read-Clipboard) -ne "kept") { $failures += "Never let an OSC 52 write set the clipboard to '$(Read-Clipboard)'" }

    Note "Ask first, then Allow"
    if (-not (Set-ClipboardWrite $Shell $window 1)) { return $failures + @("Settings did not take Ask first") }
    Send-Osc52 $state $id "eWVz"
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $dialog) { return $failures + @("Ask first showed no prompt") }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "clipboard-write-ask" $dialog
    if ((Read-Clipboard) -ne "kept") { $failures += "the write set the clipboard before the prompt was answered" }
    # a real click on the first button, whose WM_COMMAND once reached the card as its text field's and was dropped (#305)
    [AgtermWin32]::PostMessageW([AgtermSettings]::GetDlgItem($dialog, 100), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # BM_CLICK Allow
    if (-not (Wait-Until { (Read-Clipboard) -eq "yes" } 10)) { $failures += "Allow left the clipboard '$(Read-Clipboard)', not 'yes'" }
    if (-not (Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 } 5)) { $failures += "the prompt stayed open after Allow" }
    $failures
}
