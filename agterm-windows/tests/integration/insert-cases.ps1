# insert (upstream #1302): types into the focused field of a question or a page in the front window, and nowhere else
$shellCases["insert"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $window = (Invoke-Ctl $state @("window", "list")).result.windows | ? { $_.active } | Select-Object -First 1
    if (-not $window) { $window = (Invoke-Ctl $state @("window", "list")).result.windows | Select-Object -First 1 }
    $windowID = $window.id
    $active = Invoke-Ctl $state @("insert", "--window", "active", "--ask", "x", "text")
    if ($active.ok -or $active.error -notmatch "not active") { $failures += "--window active replied $($active | ConvertTo-Json -Compress)" }

    Note "insert into a question's line field"
    $ask = Invoke-Ctl $state @("ask", "Name?", "--button", "ok=OK", "--input", "line", "--no-block", "--target", $id)
    if (-not (Wait-Until { Get-AskPanel (Get-ShellWindow $Shell) } 5)) { return $failures + @("the question showed no panel") }
    Start-Sleep -Milliseconds 500
    # insert types only into the window in front
    $front = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($front, [ref]$rect) | Out-Null
    if (-not [AgtermInput]::Front($front, $rect.Right - 700, $rect.Top + 12)) { return $failures + @("the window did not come to the front") }
    # a question shown while the window was behind takes the keyboard once the window comes to the front
    $askEdit = [AgtermInput]::Child((Get-AskPanel $front), "Edit")
    if (-not (Wait-Until { [AgtermInput]::FocusOf($front) -eq $askEdit } 3)) {
        $failures += "the question's field did not take the keyboard when the window came to the front (focus on $([AgtermSidebarKeys]::FocusClass($front)))"
    }
    $line = Invoke-Ctl $state @("insert", "--window", $windowID, "--ask", $ask.id, "two`nlines")
    if ($line.ok -or $line.error -ne "field takes one line") { $failures += "a line break into a line field replied $($line | ConvertTo-Json -Compress)" }
    $typed = Invoke-Ctl $state @("insert", "--window", $windowID, "--ask", $ask.id, "dictated name")
    if (-not $typed.ok) { $failures += "insert into the question replied $($typed | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "insert-ask"
    $edit = [AgtermInput]::Child((Get-AskPanel (Get-ShellWindow $Shell)), "Edit")
    if ($edit) { Send-Key $edit 0x0D }
    $outcome = Wait-Outcome $state "ask" $ask.id
    if ($outcome.text -ne "dictated name") { $failures += "the question answered $($outcome | ConvertTo-Json -Compress)" }
    $gone = Invoke-Ctl $state @("insert", "--window", $windowID, "--ask", $ask.id, "late")
    if ($gone.ok -or $gone.error -ne "ask is not pending in this window") { $failures += "insert into an answered question replied $($gone | ConvertTo-Json -Compress)" }

    Note "insert into a page's focused field"
    $page = Join-Path $Shell.Dir "insert-page.html"
    Set-Content $page @"
<!doctype html><title>insert</title><body style="font:16px sans-serif">
<textarea id="t" autofocus rows="3" cols="40"></textarea><input id="r" readonly value="fixed">
<p id="o">nothing typed</p><p id="k">no key</p>
<script>t.addEventListener('input', e => { o.textContent = (e.isTrusted ? 'typed: ' : 'scripted: ') + t.value; });
t.addEventListener('keydown', e => { if (e.key === 'Enter') k.textContent = (e.isTrusted ? 'return' : 'scripted return') + ' after ' + t.value; });</script>
"@ -Encoding UTF8
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--js", "--target", $id, "--follow")
    if (-not $open.ok) { return $failures + @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    $node = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n } } 45
    if (-not $node) { return $failures + @("the page never loaded") }
    $pageID = $node.htmlOverlays[0].id
    Start-Sleep 1
    [AgtermInput]::Front($front, $rect.Right - 700, $rect.Top + 12) | Out-Null
    $typed = Invoke-Ctl $state @("insert", "--window", $windowID, "--page", $pageID, "hello from dictation")
    if (-not $typed.ok) { $failures += "insert into the page replied $($typed | ConvertTo-Json -Compress)" }
    $text = (Invoke-Ctl $state @("session", "overlay", "page", "--text", "--target", $id)).result.document.text
    if ($text -notmatch "typed: hello from dictation") { $failures += "the page shows '$text'" }
    Save-Snapshot $Shell "insert-page"

    Note "insert --submit presses Return in the page's field after the text (upstream edb3af67e)"
    $submitted = Invoke-Ctl $state @("insert", "--window", $windowID, "--page", $pageID, "--submit", " and send")
    if (-not $submitted.ok) { $failures += "insert --submit replied $($submitted | ConvertTo-Json -Compress)" }
    $text = (Invoke-Ctl $state @("session", "overlay", "page", "--text", "--target", $id)).result.document.text
    if ($text -notmatch "return after hello from dictation and send") { $failures += "after --submit the page shows '$text'" }
    $askSubmit = Invoke-Ctl $state @("insert", "--window", $windowID, "--ask", "x", "--submit", "y")
    if ($askSubmit.ok) { $failures += "insert --submit into a question replied $($askSubmit | ConvertTo-Json -Compress)" }
    $wrong = Invoke-Ctl $state @("insert", "--window", $windowID, "--page", ([guid]::NewGuid().ToString()), "x")
    if ($wrong.ok -or $wrong.error -ne "page is not on top") { $failures += "insert into another page replied $($wrong | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}
