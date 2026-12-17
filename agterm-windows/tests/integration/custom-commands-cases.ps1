# keymap.conf commands (#74): a chord, keymap.run and the Custom Commands palette start one with the session's context, and
# a failing --error-hud command shows its panel. Dot-sourced by shell-cases.ps1 after palette-cases.ps1, whose helpers it uses.

$shellPreparations["custom-commands"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    $note = Join-Path $state "note.txt"
    Set-Content (Join-Path $config "keymap.conf") @(
        "command `"note`" ctrl+alt+k echo %AGT_SESSION_ID% %AGT_PANE% {AGT_WINDOW_NAME}>`"$note`""
        "map ctrl+shift+u custom_command_palette"
        "command `"fail`" --error-hud --error-position bottom-right echo boom 1>&2 & exit /b 3"
    )
}

$shellCases["custom-commands"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no shell window") }
    $failures = @()
    $note = Join-Path $state "note.txt"
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $read = { if (Test-Path $note) { (Get-Content $note -Raw).Trim() } else { "" } }

    $listed = @((Invoke-Ctl $state @("keymap", "list")).result.keymap.commands | % { $_.name })
    if (($listed -join ",") -ne "note,fail") { $failures += "keymap list names commands '$($listed -join ",")'" }

    Note "a chord runs the command from the focused pane"
    if ($script:InFront -and -not (Bring-Front $window)) { $script:InFront = $false }
    Send-Chord $window ([byte]0x4B) $false $true
    if (-not (Wait-Until { (& $read) -like "$id left *" } 10)) { $failures += "Ctrl+Alt+K wrote '$(& $read)'" }

    Note "keymap run starts it in the addressed session"
    Remove-Item $note -ErrorAction SilentlyContinue
    $ran = Invoke-Ctl $state @("keymap", "run", "note", "--target", $id)
    if (-not $ran.ok -or $ran.result.id -ne $id) { $failures += "keymap run replied $($ran | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (& $read) -like "$id left *" } 10)) { $failures += "keymap run wrote '$(& $read)'" }
    $missing = Invoke-Ctl $state @("keymap", "run", "nope")
    if ($missing.ok -or $missing.error -ne "no custom command named nope") { $failures += "an unknown name replied $($missing | ConvertTo-Json -Compress)" }

    Note "the Custom Commands palette lists and runs them"
    Remove-Item $note -ErrorAction SilentlyContinue
    if ($script:InFront -and -not (Bring-Front $window)) { $script:InFront = $false }
    Send-Chord $window ([byte]0x55) $true
    $palette = Wait-Until { Get-Palette $window } 5
    if (-not $palette) { return $failures + @("a mapped Ctrl+Shift+U opened no palette") }
    Wait-Until { @(Get-Rows $palette).Count -ge 2 } 5 | Out-Null
    $rows = Get-Rows $palette
    if (-not ($rows[0] -like "note*") -or -not ($rows[1] -like "fail*")) { $failures += "the palette lists '$($rows -join "|")'" }
    Save-Snapshot $Shell "custom-commands-palette"
    [AgtermInput]::SetText($palette.Edit, "note")
    Wait-Until { @(Get-Rows $palette).Count -eq 1 } 5 | Out-Null
    Send-Key $palette.Edit 0x0D
    if (-not (Wait-Until { (& $read) -like "$id left *" } 10)) { $failures += "the palette row wrote '$(& $read)'" }

    Note "a failing --error-hud command shows its panel"
    Invoke-Ctl $state @("keymap", "run", "fail", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).hud.message -match "fail" } 10)) {
        $failures += "no failure panel: $((Get-Node $state $id).hud | ConvertTo-Json -Compress)"
    } else {
        $hud = (Get-Node $state $id).hud
        if ($hud.detail -ne "boom" -or $hud.position -ne "bottom-right") { $failures += "the failure panel reads $($hud | ConvertTo-Json -Compress)" }
        Save-Snapshot $Shell "custom-commands-failure" $window
    }
    $failures
}
