# Named windows: the library in windows.json, each local window's own tree, and window.* driving them.

function Get-Windows([string]$State) { @((Invoke-Ctl $State @("window", "list")).result.windows | ? { -not $_.remote }) }

function Get-WindowSessions([string]$State, [string]$Window) {
    @((Invoke-Ctl $State @("tree", "--window", $Window)).result.tree.workspaces | % { $_.sessions } | % { $_.id })
}

function Get-LocalShellWindows($Shell) { @([AgtermWin32]::Visible($Shell.Process.Id, "agterm-shell")) }

$shellCases["windows"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $first = @(Get-Windows $state)
    if ($first.Count -ne 1 -or $first[0].name -ne "window 1" -or -not $first[0].open -or -not $first[0].active) {
        return @("a fresh state directory lists $($first | ConvertTo-Json -Compress)")
    }
    $one = $first[0].id
    $kept = New-PowerShellSession $state
    if (-not $kept) { return @("no session in the first window") }

    $made = Invoke-Ctl $state @("window", "new", "build")
    if (-not $made.ok) { return @("window new replied $($made | ConvertTo-Json -Compress)") }
    $build = $made.result.id
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 2 } 10)) { $failures += "window new put no second window on screen" }
    $listed = @(Get-Windows $state)
    if (($listed | % { $_.name }) -join "," -ne "window 1,build" -or @($listed | ? { $_.open }).Count -ne 2) {
        $failures += "window list after new reads $($listed | ConvertTo-Json -Compress)"
    }
    if (-not ($listed | ? { $_.id -eq $build }).active) { $failures += "the new window is not the active one" }

    $built = New-PowerShellSession $state @("--window", "build")
    if (-not $built) { return $failures + @("session new --window build made nothing") }
    if ((Get-WindowSessions $state $build) -notcontains $built) { $failures += "the build window's tree does not list its session" }
    if ((Get-WindowSessions $state $one) -contains $built) { $failures += "the first window's tree lists the build window's session" }
    # a request naming a session runs in the window holding it, whichever window is in front
    $selected = Invoke-Ctl $state @("session", "select", "--target", $kept)
    if (-not $selected.ok) { $failures += "selecting the first window's session from the build window replied $($selected | ConvertTo-Json -Compress)" }

    $renamed = Invoke-Ctl $state @("window", "rename", "build", "logs")
    if (-not $renamed.ok -or ((Get-Windows $state) | ? { $_.id -eq $build }).name -ne "logs") { $failures += "window rename replied $($renamed | ConvertTo-Json -Compress)" }
    if ((Invoke-Ctl $state @("window", "rename", $build, " ")).ok) { $failures += "a blank window name was taken" }
    $went = Invoke-Ctl $state @("window", "go", "--to", "next")
    if (-not $went.ok) { $failures += "window go next replied $($went | ConvertTo-Json -Compress)" }

    Note "close and reopen"
    $closed = Invoke-Ctl $state @("window", "close", $build)
    if (-not $closed.ok) { return $failures + @("window close replied $($closed | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 1 } 10)) { $failures += "the closed window is still on screen" }
    if (((Get-Windows $state) | ? { $_.id -eq $build }).open) { $failures += "window list still reads the closed window open" }
    if ((Invoke-Ctl $state @("tree", "--window", $build)).ok) { $failures += "a closed window answered tree" }
    $library = Get-Content (Join-Path $state "windows.json") -Raw | ConvertFrom-Json
    if (($library.windows | ? { $_.id -eq $build }).isOpen -ne $false) { $failures += "windows.json does not keep the window closed: $($library | ConvertTo-Json -Compress -Depth 4)" }
    $opened = Invoke-Ctl $state @("window", "select", "logs")
    if (-not $opened.ok) { return $failures + @("window select replied $($opened | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 2 } 10)) { $failures += "window select did not reopen the window" }
    if ((Get-WindowSessions $state $build) -notcontains $built) { $failures += "the reopened window lost its session" }

    Note "delete"
    $deleted = Invoke-Ctl $state @("window", "delete", $build)
    if (-not $deleted.ok) { return $failures + @("window delete replied $($deleted | ConvertTo-Json -Compress)") }
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 1 } 10)) { $failures += "the deleted window is still on screen" }
    if (@(Get-Windows $state).Count -ne 1) { $failures += "window list after delete reads $(Get-Windows $state | ConvertTo-Json -Compress)" }
    if (Test-Path (Join-Path $state "windows\$build.json")) { $failures += "the deleted window's tree file is still there" }
    if ((Invoke-Ctl $state @("window", "delete", $one)).ok) { $failures += "the last window was deleted" }
    if ((Get-WindowSessions $state $one) -notcontains $kept) { $failures += "the first window lost its session" }
    $failures
}

$shellCases["window-menu"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $window = Get-ShellWindow $Shell
    if (-not (Run-Command $window "new window" "New Window")) { return @("the command palette has no New Window") }
    $second = Wait-Until { Get-LocalShellWindows $Shell | ? { $_ -ne $window } | Select-Object -First 1 } 10
    if (-not $second) { return @("New Window put no window on screen") }
    if ((Get-Windows $state | % { $_.name }) -join "," -ne "window 1,window 2") { $failures += "the new window is not window 2: $(Get-Windows $state | ConvertTo-Json -Compress)" }

    Note "rename"
    if (-not (Run-Command $second "rename window" "Rename Window…")) { return $failures + @("the command palette has no Rename Window…") }
    # the dialog is modal: nothing but Win32 reaches the app until it closes
    $dialog = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 10
    if (-not $dialog) { return $failures + @("Rename Window… opened no dialog") }
    Save-Snapshot $Shell "rename-window" $dialog
    [AgtermInput]::SetText([AgtermSettings]::GetDlgItem($dialog, 0xFFFC), "notes")   # the card's text field
    [AgtermWin32]::PostMessageW([AgtermSettings]::GetDlgItem($dialog, 1), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    if (-not (Wait-Until { -not ([AgtermWin32]::Visible($Shell.Process.Id, "#32770")) } 10)) { return $failures + @("the rename dialog stayed open") }
    if (-not (Wait-Until { (Get-Windows $state | % { $_.name }) -join "," -eq "window 1,notes" } 10)) {
        $failures += "the rename did not take: $(Get-Windows $state | ConvertTo-Json -Compress)"
    }

    Note "open window and step"
    if (-not (Run-Command $second "window: window 1" "Window: window 1")) { $failures += "the command palette has no Window: window 1" }
    elseif (-not (Wait-Until { ((Get-Windows $state) | ? { $_.name -eq "window 1" }).active } 10)) { $failures += "Window: window 1 did not raise window 1" }
    if (-not (Run-Command $window "next window" "Next Window")) { $failures += "the command palette has no Next Window" }
    elseif (-not (Wait-Until { ((Get-Windows $state) | ? { $_.name -eq "notes" }).active } 10)) { $failures += "Next Window did not raise notes" }

    Note "close box"
    [AgtermWin32]::PostMessageW($second, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null   # WM_CLOSE
    if (-not (Wait-Until { @(Get-LocalShellWindows $Shell).Count -eq 1 } 10)) { return $failures + @("closing the second window left it on screen") }
    $notes = (Get-Windows $state) | ? { $_.name -eq "notes" }
    if (-not $notes -or $notes.open) { $failures += "a closed window should stay in the library, closed: $(Get-Windows $state | ConvertTo-Json -Compress)" }
    if ($Shell.Process.HasExited) { $failures += "closing one of two windows quit agterm" }
    $failures
}
