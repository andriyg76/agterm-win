# Recent Closed: a menu close is undone within its grace with the same shell, a hard close comes back from Open Recent
# and `recent open`, and `session close --undoable` answers the id `session undo` takes. Dot-sourced by shell-cases.ps1
# after palette-cases.ps1, whose Run-Command it uses.

function Test-Marker([string]$State, [string]$Id, [string]$Marker) {
    Wait-Until { if ("$((Invoke-Ctl $State @("session", "text", "--target", $Id)).result.text)" -match $Marker) { $true } } 15
}

$shellCases["recent-closed"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @()
    $keep = New-PowerShellSession $state
    $build = New-PowerShellSession $state @("--name", "build")
    if (-not ($keep -and $build)) { return @("session new failed") }
    Wait-Prompt $state $build | Out-Null
    Invoke-Ctl $state @("session", "type", "--target", $build, "echo recent-marker-1`r") | Out-Null
    if (-not (Test-Marker $state $build "recent-marker-1")) { return @("the build session never echoed its marker") }

    Invoke-Ctl $state @("session", "select", "--target", $build) | Out-Null
    if (-not (Run-Command $window "close session" "Close Session")) { return @("the command palette has no Close Session") }
    if (-not (Wait-Until { if (@(Get-SessionNodes $state | % { $_.id }) -notcontains $build) { $true } } 5)) { $failures += "Close Session left build open" }
    if (-not (Run-Command $window "reopen closed" "Reopen Closed Item")) { return $failures + @("the command palette has no Reopen Closed Item") }
    if (-not (Wait-Until { Get-SessionNodes $state | ? { $_.id -eq $build } } 5)) { $failures += "Reopen Closed Item did not bring build back" }
    elseif (-not (Test-Marker $state $build "recent-marker-1")) { $failures += "the undone session is a new shell, not the one closed" }

    Invoke-Ctl $state @("session", "close", "--target", $build) | Out-Null
    $listed = @((Invoke-Ctl $state @("recent", "list")).result.recent)
    if ($listed.Count -lt 1 -or @($listed[0].sessionIDs) -notcontains $build) { return $failures + @("recent list does not lead with the closed build") }
    if (-not (Run-Command $window "open recent build" "Open Recent › build")) { return $failures + @("the command palette has no Open Recent › build") }
    if (-not (Wait-Until { Get-SessionNodes $state | ? { $_.id -eq $build -and $_.name -eq "build" } } 10)) { $failures += "Open Recent did not reopen build" }

    Invoke-Ctl $state @("session", "close", "--target", $build) | Out-Null
    $open = Invoke-Ctl $state @("recent", "open")
    if (-not $open.ok -or -not $open.result.recentOpen.complete) { $failures += "recent open failed: $($open.error)" }
    if (-not (Wait-Until { Get-SessionNodes $state | ? { $_.id -eq $build } } 10)) { $failures += "recent open did not reopen build" }

    $soft = Invoke-Ctl $state @("session", "close", "--undoable", "--target", $build)
    if (-not $soft.result.undoable -or -not $soft.result.undoID) { $failures += "session close --undoable answered no undoID" }
    else {
        $undo = Invoke-Ctl $state @("session", "undo", "--target", $soft.result.undoID)
        if (-not $undo.ok) { $failures += "session undo failed: $($undo.error)" }
        if (-not (Wait-Until { Get-SessionNodes $state | ? { $_.id -eq $build } } 5)) { $failures += "session undo did not bring build back" }
        $late = Invoke-Ctl $state @("session", "undo", "--target", $soft.result.undoID)
        if ($late.ok) { $failures += "a second session undo of one close succeeded" }
    }

    if (-not (Invoke-Ctl $state @("recent", "clear")).ok) { $failures += "recent clear failed" }
    if (@((Invoke-Ctl $state @("recent", "list")).result.recent).Count -ne 0) { $failures += "recent clear left entries" }
    $failures
}
