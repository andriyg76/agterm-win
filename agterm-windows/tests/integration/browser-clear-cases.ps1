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

# two --url pages of one site, open at once, each in a browser of its own: the second reads none of the first's cookie
# or localStorage, and each page's folder is gone after it closes
$shellCases["page-isolation"] = {
    param($Shell)
    $state = $Shell.State
    $first = New-PowerShellSession $state
    $second = New-PowerShellSession $state
    if (-not $first -or -not $second -or -not (Wait-Prompt $state $second)) { return @("the sessions never reached their prompts") }
    $html = "<!doctype html><title>-</title><script>if(location.search=='?set'){localStorage.setItem('k','A');document.cookie='c=A'}document.title='ls='+localStorage.getItem('k')+' '+document.cookie</script>"
    Note "sessions ready"
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $job = Start-Job -ArgumentList $port, $html -ScriptBlock {
        param($port, $html)
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port); $listener.Start()
        $body = [Text.Encoding]::UTF8.GetBytes($html)
        while ($true) {
            # Stop-Job cannot interrupt a blocked AcceptTcpClient or ReadLine: it waited 121 s on one, of the case's 180
            if (-not $listener.Pending()) { Start-Sleep -Milliseconds 50; continue }
            $client = $listener.AcceptTcpClient()
            $client.ReceiveTimeout = 2000
            try {
                $stream = $client.GetStream(); $reader = [IO.StreamReader]::new($stream)
                while ($reader.ReadLine()) { }
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
                $stream.Write($head, 0, $head.Length); $stream.Write($body, 0, $body.Length); $stream.Flush()
            } catch { } finally { $client.Close() }
        }
    }
    $failures = @()
    $titleOf = { param($id) (Get-Node $state $id).htmlOverlays[0].title }
    try {
        # the job's own process starts the listener, which can come up after the first page navigates
        if (-not (Wait-Until { try { [Net.WebClient]::new().DownloadString("http://127.0.0.1:$port/") | Out-Null; $true } catch { } } 30)) {
            return @("the test server never answered on port $port")
        }
        Note "test server answered"
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/?set", "--js", "--target", $first) | Out-Null
        if (-not (Wait-Until { if ((& $titleOf $first) -eq "ls=A c=A") { $true } } 45)) {
            return @("the first page never stored its data: title '$(& $titleOf $first)'")
        }
        Note "first page stored its data"
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/", "--js", "--follow", "--target", $second) | Out-Null
        $seen = Wait-Until { $t = & $titleOf $second; if ($t -like "ls=*") { $t } } 45
        Note "second page read '$seen'"
        if ("$seen".Trim() -ne "ls=null") { $failures += "the second page, open beside the first, reads '$seen'" }
        foreach ($id in $first, $second) { Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null }
        $pages = Join-Path $state "WebView2\pages"
        if (-not (Wait-Until { if (-not (Get-ChildItem $pages -Directory -ErrorAction SilentlyContinue)) { $true } } 30)) {
            $failures += "closed pages left their folders: $((Get-ChildItem $pages -Directory).Name -join ', ')"
        }
        Note "closed pages' folders checked"
    } finally {
        Stop-Job $job; Remove-Job $job -Force
    }
    $failures
}
