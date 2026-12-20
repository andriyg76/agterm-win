# pick and ask cases: agtermctl opens them with --no-block, keys are posted to the palette field or the ask panel, a
# field's text is set as a user would type it, and every outcome is read back through `pick result` and `ask result`.
# Dot-sourced by shell-cases.ps1 after palette-cases.ps1, whose AgtermInput helpers and Get-Palette it uses.

function Open-Pick([string]$State, [string[]]$Lines, [string[]]$Arguments) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    try { $out = (($Lines -join "`n") | & $ctl pick @Arguments --no-block --json 2>&1 | Out-String).Trim() }
    finally { Remove-Item Env:AGTERM_STATE_DIR }
    try { $out | ConvertFrom-Json } catch { [pscustomobject]@{ ok = $false; error = $out } }
}

function Get-AskPanel([IntPtr]$Window) { [AgtermWin32]::VisibleChildren($Window, "agterm-ask") | Select-Object -First 1 }

function Get-Outcome([string]$State, [string]$Kind, [string]$Id) {
    # `pick result` and `ask result` print the bare result object, not the server's reply
    Invoke-Ctl $State @($Kind, "result", $Id)
}

function Wait-Outcome([string]$State, [string]$Kind, [string]$Id) {
    Wait-Until { $o = Get-Outcome $State $Kind $Id; if ($o -and $o.result -ne "pending") { $o } } 5
}

$shellCases["pick-ask"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $first = Invoke-Ctl $state @("session", "new", "--name", "asked", "--command", "cmd.exe /d /k")
    $second = Invoke-Ctl $state @("session", "new", "--name", "closing", "--command", "cmd.exe /d /k")
    if (-not $first.ok -or -not $second.ok) { return @("could not create test sessions") }
    Invoke-Ctl $state @("session", "select", "--target", $first.result.id) | Out-Null
    $script:InFront = Bring-Front $window

    Note "pick: --prompt, --select, a query, Enter"
    $pick = Open-Pick $state @("one", "two", "three") @("--prompt", "Choose", "--select", "two")
    if (-not $pick.id) { return @("pick open replied $($pick | ConvertTo-Json -Compress)") }
    $palette = Wait-Until { Get-Palette $window } 5
    if (-not $palette) { return @("pick opened no palette") }
    Wait-Until { @(Get-Rows $palette).Count -eq 3 } 5 | Out-Null
    if (((Get-Rows $palette) -join "|") -ne "one|two|three") { $failures += "pick lists '$((Get-Rows $palette) -join "|")', not the caller's order" }
    if ([AgtermInput]::Highlight($palette.List) -ne 1) { $failures += "--select two highlighted row $([AgtermInput]::Highlight($palette.List))" }
    if ((Invoke-Ctl $state @("tree")).result.tree.pickPending -ne $pick.id) { $failures += "the tree's pickPending is not the open pick" }
    Save-Snapshot $Shell "pick"
    [AgtermInput]::SetText($palette.Edit, "thr")
    if (-not (Wait-Until { ((Get-Rows $palette) -join "|") -eq "three" } 5)) { $failures += "'thr' leaves '$((Get-Rows $palette) -join "|")'" }
    Send-Key $palette.Edit 0x0D
    $outcome = Wait-Outcome $state "pick" $pick.id
    if ($outcome.result -ne "picked" -or $outcome.id -ne "three") { $failures += "Enter on three gave $($outcome | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Palette $window) } 5)) { $failures += "an answered pick left the palette open" }

    Note "pick: hidden search text, label matches first"
    $items = '[{"id":"n","label":"notes","search":"build log of agterm"},{"id":"a","label":"agterm build"},{"id":"z","label":"zeta"}]'
    $pick = Open-Pick $state @($items) @()
    $palette = Wait-Until { Get-Palette $window } 5
    if ($palette) {
        Wait-Until { @(Get-Rows $palette).Count -eq 3 } 5 | Out-Null
        if (((Get-Rows $palette) -join "|") -ne "notes|agterm build|zeta") { $failures += "a search pick lists '$((Get-Rows $palette) -join "|")'" }
        [AgtermInput]::SetText($palette.Edit, "agterm")
        if (-not (Wait-Until { ((Get-Rows $palette) -join "|") -eq "agterm build|notes" } 5)) {
            $failures += "'agterm' over search text leaves '$((Get-Rows $palette) -join "|")', not the label match then the search match"
        }
        [AgtermInput]::SetText($palette.Edit, "log of")
        if (-not (Wait-Until { ((Get-Rows $palette) -join "|") -eq "notes" } 5)) { $failures += "'log of' leaves '$((Get-Rows $palette) -join "|")'" }
        Save-Snapshot $Shell "pick-search"
        Send-Key $palette.Edit 0x0D
        $outcome = Wait-Outcome $state "pick" $pick.id
        if ($outcome.result -ne "picked" -or $outcome.id -ne "n") { $failures += "Enter on a search match gave $($outcome | ConvertTo-Json -Compress)" }
    } else { $failures += "a pick with search text opened no palette" }

    Note "pick: --allow-custom"
    $pick = Open-Pick $state @("one") @("--allow-custom")
    $palette = Wait-Until { Get-Palette $window } 5
    if ($palette) {
        [AgtermInput]::SetText($palette.Edit, "elsewhere")
        if (-not (Wait-Until { ((Get-Rows $palette) -join "|") -eq 'Use "elsewhere"' } 5)) { $failures += "no custom row: '$((Get-Rows $palette) -join "|")'" }
        Send-Key $palette.Edit 0x0D
        $outcome = Wait-Outcome $state "pick" $pick.id
        if ($outcome.result -ne "custom" -or $outcome.query -ne "elsewhere") { $failures += "the custom row gave $($outcome | ConvertTo-Json -Compress)" }
    } else { $failures += "an --allow-custom pick opened no palette" }

    Note "pick: Esc and pick cancel"
    $pick = Open-Pick $state @("one") @()
    $palette = Wait-Until { Get-Palette $window } 5
    if ($palette) {
        Send-Key $palette.Edit 0x1B
        if ((Wait-Outcome $state "pick" $pick.id).result -ne "cancelled") { $failures += "Esc did not cancel the pick" }
    } else { $failures += "a pick for Esc opened no palette" }
    $pick = Open-Pick $state @("one") @()
    if (Wait-Until { Get-Palette $window } 5) {
        Invoke-Ctl $state @("pick", "cancel", $pick.id) | Out-Null
        if (-not (Wait-Until { -not (Get-Palette $window) } 5)) { $failures += "pick cancel left the palette open" }
    } else { $failures += "a pick for pick cancel opened no palette" }

    Note "ask: terminal, arrows and Enter"
    $ask = Invoke-Ctl $state @("ask", "Proceed?", "--message", "from the integration case", "--button", "yes=Yes", "--button", "no=No",
                               "--target", $first.result.id, "--no-block")
    if (-not $ask.id) { return $failures + @("ask open replied $($ask | ConvertTo-Json -Compress)") }
    $panel = Wait-Until { Get-AskPanel $window } 5
    if (-not $panel) { return $failures + @("a terminal ask showed no panel") }
    $node = Get-SessionNodes $state | ? { $_.id -eq $first.result.id }
    if ($node.ask.id -ne $ask.id) { $failures += "the session node's ask is $($node.ask | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "ask-terminal"
    Send-Key $panel 0x27
    Send-Key $panel 0x0D
    $outcome = Wait-Outcome $state "ask" $ask.id
    if ($outcome.result -ne "answered" -or $outcome.id -ne "no") { $failures += "Right then Enter gave $($outcome | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { $failures += "an answered ask left its panel" }

    Note "ask: hotkey"
    $ask = Invoke-Ctl $state @("ask", "Keep?", "--button", "keep=Keep", "--button", "drop=Drop", "--hotkey", "drop=d", "--no-block")
    $panel = Wait-Until { Get-AskPanel $window } 5
    if ($panel) {
        Send-Key $panel 0x44
        $outcome = Wait-Outcome $state "ask" $ask.id
        if ($outcome.id -ne "drop") { $failures += "the D hotkey gave $($outcome | ConvertTo-Json -Compress)" }
    } else { $failures += "a hotkey ask showed no panel" }

    Note "ask: --input line"
    $ask = Invoke-Ctl $state @("ask", "Name?", "--button", "ok=OK", "--input", "line", "--placeholder", "a name", "--no-block")
    $panel = Wait-Until { Get-AskPanel $window } 5
    $edit = if ($panel) { [AgtermInput]::Child($panel, "Edit") }
    if ($edit) {
        [AgtermInput]::SetText($edit, "agterm")
        Start-Sleep -Milliseconds 300
        Send-Key $edit 0x0D
        $outcome = Wait-Outcome $state "ask" $ask.id
        if ($outcome.result -ne "answered" -or $outcome.text -ne "agterm") { $failures += "the input ask gave $($outcome | ConvertTo-Json -Compress)" }
    } else { $failures += "an input ask showed no text field" }

    Note "ask: gui style, Esc"
    $ask = Invoke-Ctl $state @("ask", "Allow?", "--button", "ok=OK", "--style", "gui", "--target", $first.result.id, "--no-block")
    $panel = Wait-Until { Get-AskPanel $window } 5
    if ($panel) {
        if ((Invoke-Ctl $state @("tree")).result.tree.askPending -ne $ask.id) { $failures += "the tree's askPending is not the gui ask" }
        Save-Snapshot $Shell "ask-gui"
        Send-Key $panel 0x1B
        if ((Wait-Outcome $state "ask" $ask.id).result -ne "escaped") { $failures += "Esc did not escape the gui ask" }
    } else { $failures += "a gui ask showed no panel" }
    $hidden = Invoke-Ctl $state @("ask", "Allow?", "--button", "ok=OK", "--style", "gui", "--target", $second.result.id, "--no-block")
    if ($hidden.error -ne "session not visible") { $failures += "a gui ask on a session out of view replied $($hidden | ConvertTo-Json -Compress)" }

    Note "ask: cancel, and a closed session ends its ask"
    $ask = Invoke-Ctl $state @("ask", "Wait?", "--button", "ok=OK", "--no-block")
    if (Wait-Until { Get-AskPanel $window } 5) {
        Invoke-Ctl $state @("ask", "cancel", $ask.id) | Out-Null
        if ((Wait-Outcome $state "ask" $ask.id).result -ne "cancelled") { $failures += "ask cancel did not cancel" }
        if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { $failures += "ask cancel left its panel" }
    } else { $failures += "an ask for ask cancel showed no panel" }
    $ask = Invoke-Ctl $state @("ask", "Closing?", "--button", "ok=OK", "--target", $second.result.id, "--no-block")
    if (Get-AskPanel $window) { $failures += "an ask on a session out of view showed over the session in view" }
    Invoke-Ctl $state @("session", "close", "--target", $second.result.id) | Out-Null
    if ((Wait-Outcome $state "ask" $ask.id).result -ne "cancelled") { $failures += "closing its session did not cancel the ask" }
    $failures
}

# dialog-style: with Settings ▸ Interface ▸ Dialog style on Terminal (set and read back through `dialog style`), the quit
# question and Clear Flagged's confirmation are ask panels over the window, no card; Esc and Enter answer as on the card,
# Cancel the default; no client can cancel them; Classic brings the card back (#311)
$shellCases["dialog-style"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $session = Invoke-Ctl $state @("session", "new", "--name", "running", "--command", "cmd.exe /d /k")
    if (-not $session.ok) { return @("session new failed: $($session | ConvertTo-Json -Compress)") }
    Invoke-Ctl $state @("session", "select", "--target", $session.result.id) | Out-Null
    $script:InFront = Bring-Front $window

    Note "dialog style terminal, read back"
    $reply = Invoke-Ctl $state @("dialog", "style", "terminal")
    if ($reply.result.text -ne "terminal") { $failures += "dialog style terminal answered $($reply | ConvertTo-Json -Compress)" }
    if ((Invoke-Ctl $state @("tree")).result.tree.dialogStyle -ne "terminal") { $failures += "the tree does not read back the terminal style" }

    Note "closing the window asks in a panel; no client cancels it; Esc keeps the window"
    [AgtermWin32]::PostMessageW($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null   # WM_CLOSE
    $panel = Wait-Until { Get-AskPanel $window } 5
    if (-not $panel) { return $failures + @("closing the window showed no ask panel") }
    if ([AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -ne 0) { $failures += "the terminal style still opened a card" }
    $pending = (Invoke-Ctl $state @("tree")).result.tree.askPending
    if ($pending -notlike "app-*") { $failures += "the tree's askPending is '$pending', not an app- dialog" }
    $cancel = Invoke-Ctl $state @("ask", "cancel", $pending)
    if ($cancel.ok) { $failures += "ask cancel reached the quit question" }
    Save-Snapshot $Shell "quit-question"
    Send-Key $panel 0x1B
    if (-not (Wait-Until { -not (Get-AskPanel $window) } 5)) { $failures += "Esc left the quit question up" }
    Start-Sleep -Milliseconds 500
    if ($Shell.Process.HasExited -or -not (Get-ShellWindow $Shell)) { return $failures + @("Esc on the quit question closed the window") }
    if ((Invoke-Ctl $state @("tree")).result.tree.askPending) { $failures += "the quit question stayed in the ask slot" }

    Note "Clear Flagged: Enter takes Cancel, Left then Enter clears"
    Invoke-Ctl $state @("session", "flag", "on", "--target", $session.result.id) | Out-Null
    if (-not (Wait-Until { (Get-Flagged $state) -eq "running" } 5)) { return $failures + @("session flag on did not flag the session") }
    foreach ($keys in @(,@(0x0D)) + @(,@(0x25, 0x0D))) {
        if (-not (Run-Command $window "clear flagged" "View › Clear Flagged")) { return $failures + @("the command palette has no View › Clear Flagged") }
        $panel = Wait-Until { Get-AskPanel $window } 5
        if (-not $panel) { return $failures + @("Clear Flagged showed no ask panel") }
        if ($keys.Count -eq 2) { Save-Snapshot $Shell "clear-flagged" }
        foreach ($key in $keys) { Send-Key $panel $key }
        Wait-Until { -not (Get-AskPanel $window) } 5 | Out-Null
        $expected = if ($keys.Count -eq 1) { "running" } else { "" }
        if (-not (Wait-Until { (Get-Flagged $state) -eq $expected } 5)) { $failures += "keys $($keys -join ',') left '$(Get-Flagged $state)' flagged, not '$expected'" }
    }

    Note "dialog style classic brings the card back"
    $reply = Invoke-Ctl $state @("dialog", "style", "classic")
    if ($reply.result.text -ne "classic") { $failures += "dialog style classic answered $($reply | ConvertTo-Json -Compress)" }
    [AgtermWin32]::PostMessageW($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 5
    if (-not $card) { return $failures + @("the classic style showed no card") }
    if (Get-AskPanel $window) { $failures += "the classic style also drew an ask panel" }
    [AgtermWin32]::PostMessageW($card, 0x0111, [IntPtr]2, [IntPtr]::Zero) | Out-Null   # WM_COMMAND IDCANCEL, as Esc sends it
    if (-not (Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770").Count -eq 0 } 5)) { $failures += "Esc left the card open" }
    if ($Shell.Process.HasExited) { $failures += "Cancel on the card quit agterm" }
    $failures
}
