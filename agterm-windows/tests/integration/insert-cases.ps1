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
    if (-not $node) { return $failures + @("the page never loaded$(Get-PageFault $state $id)") }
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

# insert --submit when the page moves focus to another field after the text is checked and before Return arrives: each
# step waits on the page, so its scripts can run in between; Return must not reach the other field
$shellCases["insert-submit-moved"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $windowID = ((Invoke-Ctl $state @("window", "list")).result.windows | Select-Object -First 1).id
    $page = Join-Path $Shell.Dir "insert-moved.html"
    # the field's value getter moves the keyboard to the other field once it holds the text: the insert's own check
    # reads it last, so focus moves right after that check, before the host presses Return
    Set-Content $page @"
<!doctype html><title>insert moved</title><body style="font:16px sans-serif">
<textarea id="t" autofocus rows="3" cols="40"></textarea><input id="b" value="">
<p id="k">no key</p>
<script>const native = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value');
let moved = false;
Object.defineProperty(t, 'value', {configurable: true, set(v) { native.set.call(this, v); }, get() {
  const v = native.get.call(this);
  if (!moved && v.includes('move it')) { moved = true; setTimeout(() => b.focus(), 0); }
  return v;
}});
t.addEventListener('keydown', e => { if (e.key === 'Enter') k.textContent = 'return in the field that took the text'; });
b.addEventListener('keydown', e => { if (e.key === 'Enter') k.textContent = 'return in the other field'; });</script>
"@ -Encoding UTF8
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--js", "--target", $id, "--follow")
    if (-not $open.ok) { return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    $node = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n } } 45
    if (-not $node) { return @("the page never loaded$(Get-PageFault $state $id)") }
    $pageID = $node.htmlOverlays[0].id
    Start-Sleep 1
    $front = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($front, [ref]$rect) | Out-Null
    if (-not [AgtermInput]::Front($front, $rect.Right - 700, $rect.Top + 12)) { return @("the window did not come to the front") }
    Start-Sleep -Milliseconds 500
    Note "insert --submit into the field, which hands the keyboard to the other field right after the check"
    $submitted = Invoke-Ctl $state @("insert", "--window", $windowID, "--page", $pageID, "--submit", "move it")
    Note "insert replied $($submitted | ConvertTo-Json -Compress)"
    if ($submitted.ok -or $submitted.result.insert -ne "unsubmitted" -or $submitted.error -notmatch "^text inserted, Return not pressed") {
        $failures += "insert --submit with focus moved replied $($submitted | ConvertTo-Json -Compress)"
    }
    $text = (Invoke-Ctl $state @("session", "overlay", "page", "--text", "--target", $id)).result.document.text
    if ($text -notmatch "no key") { $failures += "Return reached a field: the page shows '$text'" }
    Save-Snapshot $Shell "insert-submit-moved"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}

# insert --submit into a form's field whose Return submits the form: the page reloads on it, taking the Return guard
# with it, and insert still answers that Return was pressed (the guard's mark in the tab's session storage tells)
$shellCases["insert-submit-form"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $windowID = ((Invoke-Ctl $state @("window", "list")).result.windows | Select-Object -First 1).id
    $page = Join-Path $Shell.Dir "insert-form.html"
    Set-Content $page @"
<!doctype html><title>insert form</title><body style="font:16px sans-serif">
<form method="get" action=""><input id="q" name="q" autofocus size="40"></form>
<p id="s">not sent</p>
<script>const sent = new URLSearchParams(location.search).get('q'); if (sent !== null) s.textContent = 'sent: ' + sent;</script>
"@ -Encoding UTF8
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--js", "--target", $id, "--follow")
    if (-not $open.ok) { return @("overlay open replied $($open | ConvertTo-Json -Compress)") }
    $node = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n } } 45
    if (-not $node) { return @("the page never loaded$(Get-PageFault $state $id)") }
    $pageID = $node.htmlOverlays[0].id
    Start-Sleep 1
    $front = Get-ShellWindow $Shell
    $rect = New-Object AgtermWin32+Rect
    [AgtermWin32]::GetWindowRect($front, [ref]$rect) | Out-Null
    if (-not [AgtermInput]::Front($front, $rect.Right - 700, $rect.Top + 12)) { return @("the window did not come to the front") }
    Start-Sleep -Milliseconds 500
    $failures = @()
    $submitted = Invoke-Ctl $state @("insert", "--window", $windowID, "--page", $pageID, "--submit", "hello form")
    Note "insert replied $($submitted | ConvertTo-Json -Compress)"
    if (-not $submitted.ok) { $failures += "insert --submit into a form that reloads on Return replied $($submitted | ConvertTo-Json -Compress)" }
    $pageText = { (Invoke-Ctl $state @("session", "overlay", "page", "--text", "--target", $id)).result.document.text }
    Wait-Until { (& $pageText) -match "sent: hello form" } 10 | Out-Null
    $text = & $pageText
    if ($text -notmatch "sent: hello form") { $failures += "the form was not sent: the page shows '$text'" }
    Save-Snapshot $Shell "insert-submit-form"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    $failures
}
