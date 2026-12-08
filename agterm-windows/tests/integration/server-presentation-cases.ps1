# server-presentation (#499): an ask or pick a server session raises shows over that session in agterm-win's server
# window, and the answer given there is the server's result. One body on two servers, as server-twin-cases.ps1:
# `server-presentation` against a local agterm-server-win in hosted CI, `docker-server-presentation` against the Linux
# agterm-server in the gate. The server's HUD is server-panes' step. Dot-sourced by shell-cases.ps1 after
# server-twin-cases.ps1 and pick-ask-cases.ps1, whose panel helpers it uses.

# Invoke-BackendPick pipes item lines into the server's own `agtermctl pick`, which reads them from stdin.
function Invoke-BackendPick($Backend, [string[]]$Lines, [string[]]$Arguments) {
    if ($Backend.Name -eq $localServerName) { return Invoke-LocalServerCtl (@("pick") + $Arguments) -Stdin ($Lines -join "`n") }
    $quote = { param($word) "'" + ($word -replace "'", "'\''") + "'" }
    Invoke-InContainer ("printf '%s\n' " + (@($Lines | % { & $quote $_ }) -join ' ') + ' | $HOME/.local/bin/agtermctl pick ' + (@($Arguments | % { & $quote $_ }) -join ' '))
}

# Open-BackendAsk and Open-BackendPick open from the server without blocking; the id, or nothing when it refused.
function Open-BackendAsk($Backend, [string[]]$Arguments) {
    $reply = & $Backend.Ctl (@("ask") + $Arguments + @("--no-block", "--json"))
    try { ($reply.Out | ConvertFrom-Json).id } catch { $null }
}

function Open-BackendPick($Backend, [string[]]$Lines, [string[]]$Arguments) {
    $reply = Invoke-BackendPick $Backend $Lines ($Arguments + @("--no-block", "--json"))
    try { ($reply.Out | ConvertFrom-Json).id } catch { $null }
}

# Wait-BackendOutcome waits for the server to record an answer for ask or pick `$Id`.
function Wait-BackendOutcome($Backend, [string]$Kind, [string]$Id) {
    Wait-Until {
        $reply = & $Backend.Ctl @($Kind, "result", $Id, "--json")
        $outcome = try { $reply.Out | ConvertFrom-Json } catch { $null }
        if ($outcome -and $outcome.result -ne "pending") { $outcome }
    } 15
}

function Invoke-ServerPresentation($Shell, $Backend) {
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $other = New-ServerSession $state $Backend
    if ($other.Failure) { return @($other.Failure) }
    $asked = New-ServerSession $state $Backend
    if ($asked.Failure) { return @($asked.Failure) }
    Invoke-Ctl $state @("session", "select", "--target", $asked.Id) | Out-Null
    $script:InFront = Bring-Front $window
    $failures = @()

    Note "server ask: terminal, arrows and Enter"
    $ask = Open-BackendAsk $Backend @("Proceed?", "--message", "from the server", "--button", "yes=Yes", "--button", "no=No", "--target", $asked.Id)
    if (-not $ask) { return @("the server refused the ask") }
    $panel = Wait-Until { Get-AskPanel $window } 15
    if (-not $panel) { return @("a server ask showed no panel in the server window") }
    Save-Snapshot $Shell "server-ask" $window
    Send-Key $panel 0x27
    Send-Key $panel 0x0D
    $outcome = Wait-BackendOutcome $Backend "ask" $ask
    if ($outcome.result -ne "answered" -or $outcome.id -ne "no") { $failures += "Right then Enter gave the server $($outcome | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-AskPanel $window) } 10)) { $failures += "an answered server ask left its panel" }

    Note "server ask: Esc"
    $ask = Open-BackendAsk $Backend @("Allow?", "--button", "ok=OK", "--target", $asked.Id)
    $panel = if ($ask) { Wait-Until { Get-AskPanel $window } 15 }
    if ($panel) {
        Send-Key $panel 0x1B
        if ((Wait-BackendOutcome $Backend "ask" $ask).result -ne "escaped") { $failures += "Esc did not escape the server ask" }
    } else { $failures += "a server ask for Esc showed no panel" }

    Note "server ask: --style gui"
    $ask = Open-BackendAsk $Backend @("Deploy?", "--button", "go=Go", "--button", "stop=Stop", "--style", "gui", "--target", $asked.Id)
    $panel = if ($ask) { Wait-Until { Get-AskPanel $window } 15 }
    if ($panel) {
        Save-Snapshot $Shell "server-ask-gui" $window
        Send-Key $panel 0x0D
        $outcome = Wait-BackendOutcome $Backend "ask" $ask
        if ($outcome.result -ne "answered" -or $outcome.id -ne "go") { $failures += "Enter on the gui ask gave the server $($outcome | ConvertTo-Json -Compress)" }
        if (-not (Wait-Until { -not (Get-AskPanel $window) } 10)) { $failures += "an answered gui server ask left its panel" }
    } else { $failures += "a gui server ask showed no panel" }

    Note "server ask on an unselected session waits for it"
    $ask = Open-BackendAsk $Backend @("Later?", "--button", "ok=OK", "--target", $other.Id)
    if ($ask) {
        Start-Sleep -Seconds 2
        if (Get-AskPanel $window) {
            Save-Snapshot $Shell "server-ask-unselected" $window
            $failures += "an ask on an unselected server session showed over the selected one"
        }
        Invoke-Ctl $state @("session", "select", "--target", $other.Id) | Out-Null
        $panel = Wait-Until { Get-AskPanel $window } 15
        if ($panel) {
            Send-Key $panel 0x0D
            if ((Wait-BackendOutcome $Backend "ask" $ask).id -ne "ok") { $failures += "the ask shown on selection did not answer the server" }
        } else { $failures += "selecting the server session did not show its pending ask" }
        Invoke-Ctl $state @("session", "select", "--target", $asked.Id) | Out-Null
    } else { $failures += "the server refused an ask on an unselected session" }

    Note "server pick: --select, a query, Enter"
    $pick = Open-BackendPick $Backend @("one", "two", "three") @("--session", $asked.Id, "--select", "two")
    if (-not $pick) { return $failures + @("the server refused the pick") }
    $palette = Wait-Until { Get-Palette $window } 15
    if (-not $palette) { return $failures + @("a server pick opened no palette in the server window") }
    Wait-Until { @(Get-Rows $palette).Count -eq 3 } 5 | Out-Null
    if (((Get-Rows $palette) -join "|") -ne "one|two|three") { $failures += "the server pick lists '$((Get-Rows $palette) -join "|")'" }
    if ([AgtermInput]::Highlight($palette.List) -ne 1) { $failures += "--select two highlighted row $([AgtermInput]::Highlight($palette.List))" }
    Save-Snapshot $Shell "server-pick" $window
    [AgtermInput]::SetText($palette.Edit, "thr")
    if (-not (Wait-Until { ((Get-Rows $palette) -join "|") -eq "three" } 5)) { $failures += "'thr' leaves '$((Get-Rows $palette) -join "|")'" }
    Send-Key $palette.Edit 0x0D
    $outcome = Wait-BackendOutcome $Backend "pick" $pick
    if ($outcome.result -ne "picked" -or $outcome.id -ne "three") { $failures += "Enter on three gave the server $($outcome | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Palette $window) } 10)) { $failures += "an answered server pick left the palette open" }

    Note "server pick: Esc"
    $pick = Open-BackendPick $Backend @("one") @("--session", $asked.Id)
    $palette = if ($pick) { Wait-Until { Get-Palette $window } 15 }
    if ($palette) {
        Send-Key $palette.Edit 0x1B
        if ((Wait-BackendOutcome $Backend "pick" $pick).result -ne "cancelled") { $failures += "Esc did not cancel the server pick" }
    } else { $failures += "a server pick for Esc opened no palette" }
    $failures
}

# no closures here: run.ps1 dot-sources the case files into its script scope, which a GetNewClosure module cannot see
$shellPreparations["server-presentation"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-presentation"] = $localServerLaunch
$shellCaseLimits["server-presentation"] = 420
$shellTeardowns["server-presentation"] = { param($Shell) Stop-LocalServer $Shell }
$shellPreparations["docker-server-presentation"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-server-presentation"] = 420
$shellTeardowns["docker-server-presentation"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["server-presentation"] = { param($Shell) if ($localServer.Failure) { return @($localServer.Failure) }; Invoke-ServerPresentation $Shell $localServerBackend }
$shellCases["docker-server-presentation"] = { param($Shell) if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }; Invoke-ServerPresentation $Shell $dockerServerBackend }
