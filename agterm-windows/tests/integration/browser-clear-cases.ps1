# browser.clear (#127): the saved WebView2 profile empties with no persistent page open, refuses while one is, and a page
# that keeps no login never counts. Dot-sourced by shell-cases.ps1.

$shellCases["browser-clear"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $clear = { Invoke-Ctl $state @("browser", "clear") }

    Note "a clear with no page"
    $reply = & $clear
    if (-not $reply.ok) { $failures += "browser clear replied $($reply | ConvertTo-Json -Compress)" }

    Note "a page without --persistent does not hold the clear"
    Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:9/plain", "--target", $id) | Out-Null
    $reply = & $clear
    if (-not $reply.ok) { $failures += "a clear beside a plain page replied $($reply | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null

    Note "a persistent page holds it until it closes"
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:9/saved", "--persistent", "--target", $id)
    if (-not $open.ok) { return $failures + "a persistent page replied $($open | ConvertTo-Json -Compress)" }
    $reply = & $clear
    if ($reply.error -ne "browser.clear: 1 persistent page still open") { $failures += "a clear beside a persistent page replied $($reply | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $reply = & $clear
    if (-not $reply.ok) { $failures += "a clear after the persistent page closed replied $($reply | ConvertTo-Json -Compress)" }
    $log = Join-Path $state "agterm-win.log"
    if ((Test-Path $log) -and -not (Get-Content $log -Encoding UTF8 | ? { $_ -match "browser.clear on .*, result 0$" })) {
        $failures += "the log has no successful profile clear"
    }
    $failures
}
