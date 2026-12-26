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
        # what a build with a browser per page left: the first isolated page of a run removes it
        $old = Join-Path $state "WebView2\pages\999999-1"
        New-Item -ItemType Directory -Force $old | Out-Null
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/?set", "--js", "--target", $first) | Out-Null
        if (-not (Wait-Until { if ((& $titleOf $first) -eq "ls=A c=A") { $true } } 45)) {
            return @("the first page never stored its data: title '$(& $titleOf $first)'")
        }
        Note "first page stored its data"
        if (Test-Path (Join-Path $state "WebView2\pages")) { $failures += "an earlier build's page folders are still there" }
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/", "--js", "--follow", "--target", $second) | Out-Null
        $seen = Wait-Until { $t = & $titleOf $second; if ($t -like "ls=*") { $t } } 45
        Note "second page read '$seen'"
        if ("$seen".Trim() -ne "ls=null") { $failures += "the second page, open beside the first, reads '$seen'" }
        # the page that stored its data closes while the second keeps their browser running; a page opened right then
        # gets a profile no closed page had
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $first) | Out-Null
        Wait-Until { -not (Get-Node $state $first).htmlOverlays } 15 | Out-Null
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/", "--js", "--target", $first) | Out-Null
        $after = Wait-Until { $t = & $titleOf $first; if ($t -like "ls=*") { $t } } 45
        Note "a page opened after the first closed read '$after'"
        if ("$after".Trim() -ne "ls=null") { $failures += "a page opened right after the first closed reads '$after'" }
        foreach ($id in $first, $second) { Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null }
        $profiles = { @(Get-ChildItem (Join-Path $state "WebView2\EBWebView") -Directory -Filter "WV2Profile_p*" -ErrorAction SilentlyContinue) }
        if (-not (Wait-Until { if (-not (& $profiles)) { $true } } 30)) {
            $failures += "closed pages left their profiles' folders: $((& $profiles).Name -join ', ')"
        }
        Note "closed pages' folders checked"
    } finally {
        Stop-Job $job; Remove-Job $job -Force
    }
    $failures
}

# browser.profile shared: a --url page opens on the saved store, so a later page of the site sees its data; separate
# again opens a page apart without removing that data, and the tree reads the mode and each page's store
$shellCases["page-profile-shared"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $html = "<!doctype html><title>-</title><script>if(location.search=='?set'){localStorage.setItem('k','A');document.cookie='c=A; max-age=3600'}document.title='ls='+localStorage.getItem('k')+' '+document.cookie</script>"
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $job = Start-Job -ArgumentList $port, $html -ScriptBlock {
        param($port, $html)
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port); $listener.Start()
        $body = [Text.Encoding]::UTF8.GetBytes($html)
        while ($true) {
            # as in page-isolation: polled, so Stop-Job ends it at once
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
    if (-not (Wait-Until { try { [Net.WebClient]::new().DownloadString("http://127.0.0.1:$port/") | Out-Null; $true } catch { } } 30)) {
        Stop-Job $job; Remove-Job $job -Force
        return @("the test server never answered on port $port")
    }
    $failures = @()
    $show = {
        param($query)
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/$query", "--js", "--target", $id) | Out-Null
        $page = Wait-Until { $p = (Get-Node $state $id).htmlOverlays[0]; if ("$($p.title)" -like "ls=*") { $p } } 45
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        $page
    }
    try {
        $set = Invoke-Ctl $state @("browser", "profile", "shared")
        if ($set.result.text -ne "shared" -or (Invoke-Ctl $state @("tree")).result.tree.webPageProfile -ne "shared") { return @("browser profile shared replied $($set | ConvertTo-Json -Compress)") }
        $first = & $show "?set"
        if (-not $first.persistent) { $failures += "a --url page in shared mode reads persistent '$($first.persistent)'" }
        # an open page keeps the data it opened with when the choice changes, a reload included; Clear Saved Data
        # refuses while a shared page is open
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/", "--js", "--target", $id) | Out-Null
        Wait-Until { "$((Get-Node $state $id).htmlOverlays[0].title)" -like "ls=*" } 45 | Out-Null
        $refused = Invoke-Ctl $state @("browser", "clear")
        Note "browser clear with a shared page open: $($refused | ConvertTo-Json -Compress)"
        if ($refused.ok -or "$($refused.error)" -notlike "*1 persistent page still open*") { $failures += "browser clear with a shared page open replied $($refused | ConvertTo-Json -Compress)" }
        Invoke-Ctl $state @("browser", "profile", "separate") | Out-Null
        Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id) | Out-Null
        Start-Sleep -Milliseconds 1500
        $stays = Wait-Until { $t = "$((Get-Node $state $id).htmlOverlays[0].title)"; if ($t -like "ls=*") { $t } } 45
        if ($stays -ne "ls=A c=A") { $failures += "a shared page reloaded after the choice turned separate reads '$stays'" }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        Invoke-Ctl $state @("session", "overlay", "open", "--url", "http://127.0.0.1:$port/", "--js", "--target", $id) | Out-Null
        Wait-Until { "$((Get-Node $state $id).htmlOverlays[0].title)" -like "ls=*" } 45 | Out-Null
        Invoke-Ctl $state @("browser", "profile", "shared") | Out-Null
        Invoke-Ctl $state @("session", "overlay", "reload", "--target", $id) | Out-Null
        Start-Sleep -Milliseconds 1500
        $apartStays = Wait-Until { $t = "$((Get-Node $state $id).htmlOverlays[0].title)"; if ($t -like "ls=*") { $t } } 45
        if ("$apartStays".Trim() -ne "ls=null") { $failures += "a separate page reloaded after the choice turned shared reads '$apartStays'" }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        $second = & $show ""
        if ($second.title -ne "ls=A c=A") { $failures += "a later shared page reads '$($second.title)'" }
        Invoke-Ctl $state @("browser", "profile", "separate") | Out-Null
        $apart = & $show ""
        if ("$($apart.title)".Trim() -ne "ls=null" -or $apart.persistent) { $failures += "a separate page reads '$($apart.title)', persistent '$($apart.persistent)'" }
        Invoke-Ctl $state @("browser", "profile", "shared") | Out-Null
        $kept = & $show ""
        if ($kept.title -ne "ls=A c=A") { $failures += "turning separate on and off again lost the saved data: '$($kept.title)'" }
        # shared puts --html pages on the saved profile, which holds the clear, but each keeps an origin of its own, so
        # one page never reads the local storage another wrote
        $folder = Join-Path ([IO.Path]::GetTempPath()) "profile-862-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory $folder | Out-Null
        $writer = Join-Path $folder "writer.html"; $reader = Join-Path $folder "reader.html"
        Set-Content -Encoding utf8 $writer "<!doctype html><title>-</title><script>localStorage.setItem('h','B');document.title='h='+localStorage.getItem('h')</script>"
        Set-Content -Encoding utf8 $reader "<!doctype html><title>-</title><script>document.title='h='+localStorage.getItem('h')</script>"
        $showHtml = {
            param($file)
            Invoke-Ctl $state @("session", "overlay", "open", "--html", $file, "--js", "--target", $id) | Out-Null
            $page = Wait-Until { $p = (Get-Node $state $id).htmlOverlays[0]; if ("$($p.title)" -like "h=*") { $p } } 45
            $script:htmlClear = Invoke-Ctl $state @("browser", "clear")
            Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
            Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
            $page
        }
        $wrote = & $showHtml $writer
        if ($wrote.title -ne "h=B") { $failures += "a shared --html page could not write local storage: '$($wrote.title)'" }
        if ($script:htmlClear.ok) { $failures += "browser clear went through beside a shared --html page" }
        $read = & $showHtml $reader
        if ($read.title -ne "h=null") { $failures += "a later shared --html page reads '$($read.title)', another page's local storage" }
        Invoke-Ctl $state @("browser", "profile", "separate") | Out-Null
        $alone = & $showHtml $reader
        if ($alone.title -ne "h=null") { $failures += "a separate --html page reads '$($alone.title)', another page's local storage" }
        if (-not $script:htmlClear.ok) { $failures += "a separate --html page held browser clear: $($script:htmlClear | ConvertTo-Json -Compress)" }
    } finally {
        Invoke-Ctl $state @("browser", "profile", "separate") | Out-Null
        Invoke-Ctl $state @("browser", "clear") | Out-Null
        Stop-Job $job; Remove-Job $job -Force
        if ($folder) { Remove-Item -Recurse -Force $folder -EA SilentlyContinue }
    }
    $failures
}
