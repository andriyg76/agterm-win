# The log level: the default, Log Level… and agtermctl log. Dot-sourced by shell-cases.ps1 after palette-cases.ps1 and
# pick-ask-cases.ps1, whose palette and ask helpers it uses.

# the case starts at the default level, not the one shell-cases.ps1 runs the others at
$shellLaunches["palette-log-level"] = @{ Environment = { @{ AGTERM_LOG_LEVEL = "" } } }
$shellCases["palette-log-level"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State; $failures = @()
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $file = Join-Path $state "agterm-win.log"
    function Log-Lines { @(Get-Content $file -Encoding UTF8 -ErrorAction SilentlyContinue) }
    function Current-Level { (Invoke-Ctl $state @("log")).result.text }
    Invoke-Ctl $state @("session", "select", "--target", "nosuch") | Out-Null
    $odd = @(Log-Lines | ? { $_ -notmatch '^\S+ (warn|error): ' })
    if ($odd) { $failures += "the default level wrote: $($odd[0])" }
    if (-not (Log-Lines | ? { $_ -match ' warn: control: session\.select ' })) { $failures += "a refused command left no warning" }

    # Pick-Level opens Log Level… from the palette, moves the list to `$Level` with the arrows and answers OK
    $levels = "off", "error", "warn", "debug", "trace"
    function Pick-Level([string]$From, [string]$Level, [string]$Shot) {
        $palette = Open-Palette $window $true
        if (-not $palette) { return "Ctrl+Shift+P opened no palette" }
        [AgtermInput]::SetText($palette.Edit, "Log Level")
        if (-not (Wait-Until { @(Get-Rows $palette)[0] -match "^Log Level" } 5)) { return "the palette has no Log Level…: $((Get-Rows $palette) -join '|')" }
        if ($Shot) { Save-Snapshot $Shell "$Shot-palette" }
        Send-Key $palette.Edit 0x0D
        $panel = Wait-Until { Get-AskPanel $window } 5
        if (-not $panel) { return "Log Level… asked nothing" }
        $steps = $levels.IndexOf($Level) - $levels.IndexOf($From)
        for ($i = 0; $i -lt [math]::Abs($steps); $i++) { Send-Key $panel $(if ($steps -gt 0) { 0x28 } else { 0x26 }); Start-Sleep -Milliseconds 150 }
        # the arrows move the row, Space picks it, Enter is OK
        Send-Key $panel 0x20
        Start-Sleep -Milliseconds 300
        if ($Shot) { Save-Snapshot $Shell "$Shot-dialog" }
        Send-Key $panel 0x0D
        if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { return "Enter left the dialog up" }
        if (-not (Wait-Until { (Current-Level) -eq $Level } 5)) { return "picking $Level left the level at '$(Current-Level)'" }
        if ($Shot) { Start-Sleep -Milliseconds 400; Save-Snapshot $Shell "$Shot-hud" }
    }
    Invoke-Ctl $state @("session", "new", "--name", "first") | Out-Null
    $script:InFront = Bring-Front $window

    # the classic card, the default style: Cancel leaves the level alone
    $palette = Open-Palette $window $true
    if (-not $palette) { return $failures + "Ctrl+Shift+P opened no palette" }
    [AgtermInput]::SetText($palette.Edit, "Log Level")
    Wait-Until { @(Get-Rows $palette)[0] -match "^Log Level" } 5 | Out-Null
    Send-Key $palette.Edit 0x0D
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $card) { $failures += "Log Level… opened no classic card" } else {
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "log-level-card" $card
        [AgtermWin32]::PostMessageW($card, 0x0111, [IntPtr]2, [IntPtr]::Zero) | Out-Null  # WM_COMMAND IDCANCEL
        if (-not (Wait-Until { -not ([AgtermWin32]::Visible($Shell.Process.Id, "#32770")) } 5)) { return $failures + "Cancel left the card up" }
        if ((Current-Level) -ne "warn") { $failures += "Cancel changed the level to $(Current-Level)" }
    }

    # the rest in the dialogs drawn over the terminal
    Invoke-Ctl $state @("dialog", "style", "terminal") | Out-Null
    $script:InFront = Bring-Front $window
    $failures += @(Pick-Level "warn" "debug" "log-level")
    Invoke-Ctl $state @("session", "new", "--name", "logged") | Out-Null
    if (-not (Wait-Until { Log-Lines | ? { $_ -match " control: session\.new ok" } } 5)) { $failures += "debug wrote nothing about a new session" }
    $failures += @(Pick-Level "debug" "off")
    $count = @(Log-Lines).Count
    Invoke-Ctl $state @("session", "select", "--target", "nosuch") | Out-Null
    if (@(Log-Lines).Count -ne $count) { $failures += "off still wrote: $((Log-Lines)[-1])" }

    # agtermctl reads and sets the same level
    if ((Invoke-Ctl $state @("log")).result.text -ne "off") { $failures += "agtermctl log does not read off" }
    if ((Invoke-Ctl $state @("log", "warn")).result.text -ne "warn") { $failures += "agtermctl log warn did not answer warn" }
    Invoke-Ctl $state @("log", "trace") | Out-Null
    $saved = try { (Get-Content (Join-Path $state "native.json") -Raw | ConvertFrom-Json).general.logLevel } catch { $null }
    if ($saved) { $failures += "a changed level was saved as $saved" }
    @($failures | ? { $_ })
}
