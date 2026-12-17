# Surface I/O over the socket (#124): select-all read back with copy, paste from the clipboard and from stdin read back
# with session text, scrollback search with its counter, and the cursor column after a paste.
# Dot-sourced by shell-cases.ps1 after clipboard-cases.ps1, whose helpers it shares.

# Invoke-CtlStdin is Invoke-Ctl with `$Text` on agtermctl's stdin.
function Invoke-CtlStdin([string]$State, [string[]]$Arguments, [string]$Text) {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    try { $out = ($Text | & $ctl @Arguments --json 2>&1 | Out-String).Trim() } finally { Remove-Item Env:AGTERM_STATE_DIR }
    try { $out | ConvertFrom-Json } catch { [pscustomobject]@{ ok = $false; error = $out } }
}

$shellCases["clipboard-search"] = {
    param($Shell)
    $state = $Shell.State
    if (-not (Get-ShellWindow $Shell)) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $failures = @()
    $screen = { (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text }

    Note "select-all, then copy, reads the buffer back without touching the clipboard"
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo marker-124-one; echo marker-124-two`r") | Out-Null
    if (-not (Wait-Until { (& $screen) -match '(?m)^marker-124-two' } 15)) { return @("the echo never showed: $(& $screen)") }
    $none = Invoke-Ctl $state @("session", "copy", "--target", $id)
    if ($none.ok -or $none.error -ne "no selection") { $failures += "copy with no selection replied $($none | ConvertTo-Json -Compress)" }
    Set-Clipboard -Value "clip-124"
    if (-not (Invoke-Ctl $state @("session", "select-all", "--target", $id)).ok) { $failures += "select-all failed" }
    $copied = Invoke-Ctl $state @("session", "copy", "--target", $id)
    if (-not $copied.ok -or $copied.result.text -notmatch 'marker-124-one' -or $copied.result.text -notmatch 'marker-124-two') {
        $failures += "copy after select-all replied $($copied | ConvertTo-Json -Compress)"
    }
    if ((Read-Clipboard) -ne "clip-124") { $failures += "copy changed the clipboard to '$(Read-Clipboard)'" }
    # #737: a line the terminal wrapped copies as one line
    $long = "w737-" * 80
    Invoke-Ctl $state @("session", "type", "--target", $id, "echo ('w737-' * 80)`r") | Out-Null
    if (-not (Wait-Until { ((& $screen) -replace '\s', '') -match [regex]::Escape($long) } 15)) { $failures += "the long echo never showed: $(& $screen)" }
    Invoke-Ctl $state @("session", "select-all", "--target", $id) | Out-Null
    $wrapped = Invoke-Ctl $state @("session", "copy", "--target", $id)
    if (-not $wrapped.ok -or $wrapped.result.text -notmatch [regex]::Escape($long)) { $failures += "a wrapped line copied as $($wrapped | ConvertTo-Json -Compress)" }

    Note "search counts the matches from the newest and steps older"
    $found = Invoke-Ctl $state @("session", "search", "marker-124", "--target", $id)
    if (-not $found.ok -or $found.result.count -lt 2 -or $found.result.text -notmatch '^1 of \d+$') { $failures += "search replied $($found | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "search"
    $next = Invoke-Ctl $state @("session", "search", "--next", "--target", $id)
    if ($next.result.text -notmatch '^2 of \d+$') { $failures += "search --next replied $($next | ConvertTo-Json -Compress)" }
    $missing = Invoke-Ctl $state @("session", "search", "absent-124", "--target", $id)
    if ($missing.result.text -ne "no matches" -or $missing.result.count -ne 0) { $failures += "a search with no match replied $($missing | ConvertTo-Json -Compress)" }
    if (-not (Invoke-Ctl $state @("session", "search", "--close", "--target", $id)).ok) { $failures += "search --close failed" }

    Note "paste puts the clipboard at the prompt; paste --stdin pastes its own text"
    if (-not (Invoke-Ctl $state @("session", "paste", "--target", $id)).ok) { $failures += "paste failed" }
    if (-not (Wait-Until { (& $screen) -match 'clip-124' } 10)) { $failures += "the pasted clipboard never showed: $(& $screen)" }
    # read before paste --stdin: PowerShell's pipe ends the stdin text with a newline, which moves the cursor to the next line
    $cursor = Invoke-Ctl $state @("surface", "cursor", "--target", "surface:$($id):left")
    $line = ((& $screen) -split "`n" | Where-Object { $_ -match 'clip-124\s*$' } | Select-Object -Last 1)
    $expected = if ($line) { $line.TrimEnd().Length } else { -1 }
    if (-not $cursor.ok -or $cursor.result.cursor.column -ne $expected) {
        $failures += "surface cursor replied $($cursor | ConvertTo-Json -Compress), the line '$line' ends at $expected"
    }
    $piped = Invoke-CtlStdin $state @("session", "paste", "--stdin", "--target", $id) " stdin-124"
    if (-not $piped.ok) { $failures += "paste --stdin replied $($piped | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (& $screen) -match 'clip-124 stdin-124' } 10)) { $failures += "the stdin paste never showed: $(& $screen)" }

    $failures
}
