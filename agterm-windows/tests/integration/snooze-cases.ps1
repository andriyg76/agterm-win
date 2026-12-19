# Snooze (#771, phase 1): session snooze hides a local session from the drawn sidebar and holds its notification,
# unsnooze brings it back in place without taking the selection, and session select wakes a snoozed one. Each step is
# read back from the tree's snooze fields and the drawn sidebar's UI Automation rows.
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
    $failures
}
