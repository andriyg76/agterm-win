# Snooze (#771, #796): session snooze hides a local session from the drawn sidebar and holds its notification,
# unsnooze brings it back in place without taking the selection, and session select wakes a snoozed one; the palette's
# Snooze for item, the Go to Snoozed… list, the all-snoozed notice and Settings' default wake mode act on the same
# snooze. Each step is read back from the tree's snooze fields and the drawn sidebar's UI Automation rows.
# Dot-sourced by shell-cases.ps1 after palette-cases.ps1 (Get-Active) and sidebar-own-cases.ps1 (Get-SidebarView,
# Get-SidebarEntries).

$shellCases["snooze"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $ids = @{}
    foreach ($name in @("snooze alpha", "snooze beta", "snooze gamma")) {
        $ids[$name] = (Invoke-Ctl $state @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")).result.id
    }
    if (@($ids.Values | ? { $_ }).Count -ne 3) { return @("session new failed: $($ids | ConvertTo-Json -Compress)") }
    Get-SessionNodes $state | ? { $ids.Values -notcontains $_.id } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    if (-not (Wait-Until { @(Get-SessionNodes $state).Count -eq 3 } 10)) { return @("the window did not settle on three sessions") }
    $alpha = $ids["snooze alpha"]
    $beta = $ids["snooze beta"]
    Invoke-Ctl $state @("session", "select", "--target", $alpha) | Out-Null
    $view = Wait-Until { Get-SidebarView $window } 10
    if (-not $view) { return @("no drawn sidebar") }
    # a drawn row's name may carry an unseen marker ahead of it, so rows are matched by the name they end with
    $shows = { param([string]$Name) [bool]@(Get-SidebarEntries $view | ? { $_.Name -like "*$Name*" }).Count }
    $failures = @()
    if (-not (Wait-Until { & $shows "snooze beta" } 10)) { return @("the drawn sidebar never showed snooze beta: $(@(Get-SidebarEntries $view | % Name) -join ', ')") }
    Save-Snapshot $Shell "snooze-01-seeded"

    Note "session snooze beta"
    $reply = Invoke-Ctl $state @("session", "snooze", "--for", "1h", "--wake", "never", "--target", $beta)
    if (-not $reply.ok) { return @("session snooze replied $($reply | ConvertTo-Json -Compress)") }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $node = Wait-Until { $n = Get-Node $state $beta; if ($n.snoozeEffectiveUntil) { $n } } 5
    if (-not $node) { $failures += "the tree does not read beta as snoozed: $(Get-Node $state $beta | ConvertTo-Json -Compress)" }
    else {
        if ($node.snoozeEffectiveUntil -lt $now + 3000 -or $node.snoozeEffectiveUntil -gt $now + 3700) {
            $failures += "snoozeEffectiveUntil $($node.snoozeEffectiveUntil) is not about an hour from $now"
        }
        if ($node.snoozedUntil -ne $node.snoozeEffectiveUntil) { $failures += "snoozedUntil $($node.snoozedUntil) differs from snoozeEffectiveUntil" }
        if ($node.snoozeWake -ne "never") { $failures += "snoozeWake is '$($node.snoozeWake)', not never" }
    }
    if (-not (Wait-Until { -not (& $shows "snooze beta") } 5)) { $failures += "the drawn sidebar still shows the snoozed beta" }
    if (-not (& $shows "snooze alpha") -or -not (& $shows "snooze gamma")) {
        $failures += "the snooze hid more than beta: $(@(Get-SidebarEntries $view | % Name) -join ', ')"
    }
    if ((Get-Active $state).id -ne $alpha) { $failures += "snoozing beta moved the selection to '$((Get-Active $state).name)'" }
    Save-Snapshot $Shell "snooze-02-hidden"

    Note "notify the snoozed beta"
    $note = Invoke-Ctl $state @("notify", "--target", $beta, "built while snoozed")
    # held: the reply says nothing was delivered, and no row, banner or mark shows for beta
    if (-not $note.ok -or "$($note.result.text)" -notmatch "snoozed") { $failures += "notify on the snoozed beta replied $($note | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 800
    if (& $shows "snooze beta") { $failures += "a held notification brought beta back into the drawn sidebar" }
    if (-not (Get-Node $state $beta).snoozeEffectiveUntil) { $failures += "a held notification ended beta's snooze" }
    Note "held notification: beta's unseen reads '$((Get-Node $state $beta).unseen)' (counted, not shown)"
    Save-ScreenSnapshot $Shell "snooze-03-held-notification-screen"
    Save-Snapshot $Shell "snooze-03-held-notification"

    Note "session unsnooze beta"
    $reply = Invoke-Ctl $state @("session", "unsnooze", "--target", $beta)
    if (-not $reply.ok) { $failures += "session unsnooze replied $($reply | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $beta).snoozeEffectiveUntil } 5)) {
        $failures += "the tree still reads beta as snoozed after unsnooze: $(Get-Node $state $beta | ConvertTo-Json -Compress)"
    }
    if (-not (Wait-Until { & $shows "snooze beta" } 5)) {
        $failures += "unsnooze did not bring beta back into the drawn sidebar: $(@(Get-SidebarEntries $view | % Name) -join ', ')"
    }
    if ((Get-Active $state).id -ne $alpha) { $failures += "unsnooze took the selection to '$((Get-Active $state).name)'" }
    Save-Snapshot $Shell "snooze-04-unsnoozed"

    Note "snooze beta again, then session select it"
    $reply = Invoke-Ctl $state @("session", "snooze", "--for", "1h", "--target", $beta)
    if (-not $reply.ok) { return $failures + "the second session snooze replied $($reply | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (Get-Node $state $beta).snoozeEffectiveUntil } 5)) { $failures += "the second snooze does not read back in the tree" }
    if (-not (Wait-Until { -not (& $shows "snooze beta") } 5)) { $failures += "the second snooze left beta in the drawn sidebar" }
    Save-Snapshot $Shell "snooze-05-snoozed-again"
    $reply = Invoke-Ctl $state @("session", "select", "--target", $beta)
    if (-not $reply.ok) { $failures += "session select of the snoozed beta replied $($reply | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $beta).snoozeEffectiveUntil } 5)) {
        $failures += "session select did not wake beta: $(Get-Node $state $beta | ConvertTo-Json -Compress)"
    }
    if (-not (Wait-Until { (Get-Active $state).id -eq $beta } 5)) { $failures += "session select left '$((Get-Active $state).name)' selected, not beta" }
    if (-not (Wait-Until { & $shows "snooze beta" } 5)) { $failures += "the woken beta is not back in the drawn sidebar" }
    Save-Snapshot $Shell "snooze-06-select-woke"

    Note "the palette's Snooze for 4 Hours on the selected beta"
    if (-not (Run-Command $window "snooze for 4" "Snooze for 4 Hours")) { return $failures + "the command palette has no Snooze for 4 Hours" }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $node = Wait-Until { $n = Get-Node $state $beta; if ($n.snoozeEffectiveUntil) { $n } } 5
    if (-not $node) { $failures += "Snooze for 4 Hours did not snooze beta" }
    elseif ($node.snoozeEffectiveUntil -lt $now + 4 * 3600 - 600 -or $node.snoozeEffectiveUntil -gt $now + 4 * 3600 + 100) {
        $failures += "Snooze for 4 Hours returns at $($node.snoozeEffectiveUntil), not about four hours from $now"
    }
    if (-not (Wait-Until { -not (& $shows "snooze beta") } 5)) { $failures += "Snooze for 4 Hours left beta in the drawn sidebar" }
    if ((Get-Active $state).id -eq $beta) { $failures += "the selection stayed on the snoozed beta" }
    Save-Snapshot $Shell "snooze-07-palette-snoozed"

    Note "Go to Snoozed… lists beta, and its Unsnooze brings it back"
    if (-not (Run-Command $window "go to snoozed" "Go to Snoozed…")) { return $failures + "the command palette has no Go to Snoozed…" }
    $list = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32768") | Select-Object -First 1 } 5
    if (-not $list) { return $failures + "Go to Snoozed… opened no list" }
    $titles = @([AgtermWin32]::MenuTitles($list))
    if ($titles -notcontains "snooze beta") { $failures += "the Snoozed list shows '$($titles -join ', ')', not snooze beta" }
    $row = Open-Submenu $Shell $list "snooze beta"
    if (-not $row) { Send-Escape $list; return $failures + "the Snoozed list's beta opened no actions" }
    $actions = @([AgtermWin32]::MenuTitles($row)) -join ","
    if ($actions -ne "Open,Unsnooze,Snooze for,Wake Mode") { $failures += "beta's actions are '$actions'" }
    Start-Sleep -Milliseconds 400  # the submenu fades in
    Save-ScreenSnapshot $Shell "snooze-08-snoozed-list"
    if (-not (Choose-MenuItem $Shell $row "Unsnooze")) { return $failures + "beta's actions have no Unsnooze" }
    if (-not (Wait-Until { -not (Get-Node $state $beta).snoozeEffectiveUntil } 5)) { $failures += "the list's Unsnooze left beta snoozed" }
    if (-not (Wait-Until { & $shows "snooze beta" } 5)) { $failures += "the list's Unsnooze did not bring beta back into the drawn sidebar" }

    Note "every session snoozed: the window says how many"
    foreach ($id in $ids.Values) { Invoke-Ctl $state @("session", "snooze", "--for", "1h", "--target", $id) | Out-Null }
    if (-not (Wait-Until { @(Get-SidebarEntries $view | ? { $_.Name -like "*snooze *" }).Count -eq 0 } 5)) {
        $failures += "snoozing every session left '$(@(Get-SidebarEntries $view | % Name) -join ', ')' in the drawn sidebar"
    }
    if (-not (Wait-Until { -not (Get-Active $state) } 5)) { $failures += "snoozing every session left '$((Get-Active $state).name)' selected" }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "snooze-09-all-snoozed"
    foreach ($id in $ids.Values) { Invoke-Ctl $state @("session", "unsnooze", "--target", $id) | Out-Null }
    if (-not (Wait-Until { & $shows "snooze gamma" } 5)) { $failures += "unsnoozing every session did not bring them back" }

    Note "Settings ▸ Notifications ▸ Snoozed sessions: Wake when blocked is what a new snooze takes"
    $settings = Open-Settings $Shell $window "notifications"
    if (-not $settings) { return $failures + "Settings did not open on Notifications" }
    Set-Row $settings "snoozeWakeMode" 2
    Save-Snapshot $Shell "snooze-10-settings-wake-mode" $settings
    if (-not (Close-Settings $settings $true)) { return $failures + "Settings did not close" }
    $gamma = $ids["snooze gamma"]
    Invoke-Ctl $state @("session", "snooze", "--for", "1h", "--target", $gamma) | Out-Null
    $wake = (Wait-Until { (Get-Node $state $gamma).snoozeWake } 5)
    if ($wake -ne "on-blocked") { $failures += "a snooze after Wake when blocked took '$wake'" }
    Invoke-Ctl $state @("session", "unsnooze", "--target", $gamma) | Out-Null
    $settings = Open-Settings $Shell $window "notifications"
    if ($settings) { Set-Row $settings "snoozeWakeMode" 0; Close-Settings $settings $true | Out-Null }
    $failures
}
