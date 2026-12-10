# claude-recap.ps1 - recap what the Claude Code session in an agterm session was working on.
#
# resolves the target session's cwd, finds the newest Claude Code transcript for that directory,
# condenses it to user prompts plus trimmed assistant replies, and asks a small model for a short
# newest-first list of what was done.
#
# usage: claude-recap.ps1 [agterm-session-id] [pane]
# meant to run inside an agterm overlay: the arguments are needed because a fresh overlay pty does
# not inherit $env:AGT_*. Kept ASCII so Windows PowerShell 5.1 reads it without a BOM.
param(
    [Parameter(Position = 0)][string]$SessionId = '',
    [Parameter(Position = 1)][string]$Pane = 'left'
)

$AgtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
$ClaudeBin = if ($env:CLAUDE_BIN) { $env:CLAUDE_BIN } else { 'claude' }
# full id, not the "haiku" alias: that is not a recognized alias and silently falls back to the
# session's default model, which is far slower and dearer for what is six one-line items
$RecapModel = if ($env:RECAP_MODEL) { $env:RECAP_MODEL } else { 'claude-haiku-4-5-20251001' }
# Claude Code config dirs to search for transcripts, space separated
$ClaudeDirs = if ($env:CLAUDE_DIRS) { $env:CLAUDE_DIRS } else { Join-Path $HOME '.claude' }
# where a status-line hook records the transcript path per pane; Git Bash's /tmp is %TEMP%
$PaneMapDir = if ($env:PANE_MAP_DIR) { $env:PANE_MAP_DIR } else { Join-Path $env:TEMP 'claude\panes' }
$MaxDigestBytes = 120000   # ~30k tokens of transcript fed to the model
$AssistantTrim = 400       # per-reply cut, enough to show the outcome without the reasoning

$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8

$esc = [char]27
$bold = "$esc[1m"; $dim = "$esc[2m"; $ageC = "$esc[38;5;108m"; $rst = "$esc[0m"
$frames = @(0x280B, 0x2819, 0x2839, 0x2838, 0x283C, 0x2834, 0x2826, 0x2827, 0x2807, 0x280F) | ForEach-Object { [string][char]$_ }
$rule = [string][char]0x2500
$dash = [string][char]0x2014

function Write-Out([string]$Text) { [Console]::Out.Write($Text) }

function Write-Phase([string]$Name, [int]$Frame = 0) {
    Write-Out ("`r$esc[2K  {0}{1}{2} {3}{4} ...{2}" -f $ageC, $frames[$Frame % $frames.Count], $rst, $dim, $Name)
}

function Clear-Phase { Write-Out "`r$esc[2K" }

function Wait-Key {
    Write-Out 'Press any key to close...'
    $null = [Console]::ReadKey($true)
}

function Exit-Recap([string]$Message) {
    Clear-Phase
    Write-Out "`n  $Message`n`n"
    Wait-Key
    Write-Out "$esc[?25h"
    exit 0
}

# an iso timestamp to a relative age
function Format-Age([string]$Stamp) {
    if (-not $Stamp) { return '?' }
    try {
        $when = [DateTime]::Parse($Stamp, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    } catch {
        return '?'
    }
    $secs = ([DateTime]::UtcNow - $when).TotalSeconds
    if ($secs -lt 60) { return 'just now' }
    if ($secs -lt 3600) { return '{0}m ago' -f [math]::Floor($secs / 60) }
    if ($secs -lt 86400) { return '{0}h ago' -f [math]::Floor($secs / 3600) }
    return '{0}d ago' -f [math]::Floor($secs / 86400)
}

function Get-Stripped([string]$Text) {
    $Text = [regex]::Replace($Text, '(?s)<system-reminder>.*?</system-reminder>', '')
    $Text = [regex]::Replace($Text, '(?s)<local-command-caveat>.*?</local-command-caveat>', '')
    return $Text.Trim()
}

# MSVC argv quoting: .NET Framework's ProcessStartInfo takes one command-line string
function ConvertTo-ArgumentString([string[]]$Arguments) {
    $parts = foreach ($a in $Arguments) {
        if ($a -and $a -notmatch '[\s"]') { $a; continue }
        $quoted = [regex]::Replace($a, '(\\*)"', '$1$1\"')
        '"' + [regex]::Replace($quoted, '(\\+)$', '$1$1') + '"'
    }
    return ($parts -join ' ')
}

# age strings back to seconds, for a mechanical newest-first sort
function Get-AgeSecond([string]$Age) {
    if ($Age -match 'just now') { return 0 }
    if ($Age -match '([0-9]+) *m') { return [double]$Matches[1] * 60 }
    if ($Age -match '([0-9]+) *h') { return [double]$Matches[1] * 3600 }
    if ($Age -match '([0-9]+) *d') { return [double]$Matches[1] * 86400 }
    return 9999999999
}

function Format-Wrapped([string]$Text, [int]$Width) {
    $lines = New-Object System.Collections.Generic.List[string]
    $line = ''
    foreach ($word in ($Text -split '\s+' | Where-Object { $_ })) {
        if ($line -and ($line.Length + 1 + $word.Length) -gt $Width) {
            $lines.Add($line)
            $line = $word
        } elseif ($line) {
            $line += ' ' + $word
        } else {
            $line = $word
        }
    }
    if ($line) { $lines.Add($line) }
    return $lines
}

Write-Out "$esc[?25l"
Write-Out "`n  ${bold}claude recap$rst`n`n"
Write-Phase 'resolving session'

# session cwd: ask agterm for the session's directory, fall back to the overlay's own cwd
$cwd = ''
if ($SessionId -and (Get-Command $AgtermCtl -ErrorAction SilentlyContinue)) {
    try {
        $tree = & $AgtermCtl tree --json 2>$null | Out-String | ConvertFrom-Json
        foreach ($ws in $tree.result.tree.workspaces) {
            foreach ($s in $ws.sessions) {
                if ($s.id -eq $SessionId -and -not $cwd -and $s.cwd) { $cwd = [string]$s.cwd }
            }
        }
    } catch {
        $cwd = ''
    }
}
if (-not $cwd) { $cwd = $PWD.Path }

# the exact transcript, recorded per pane by a status-line hook. this is the only source that
# survives a worktree: claude moves its transcript to the worktree's project dir while the pane's
# shell stays put, and two panes on the same repo have identical cwds
$transcript = ''
$paneMap = Join-Path $PaneMapDir "$SessionId.$Pane"
if ($SessionId -and (Test-Path -LiteralPath $paneMap -PathType Leaf)) {
    $transcript = [string](Get-Content -LiteralPath $paneMap -TotalCount 1)
    $transcript = $transcript.Trim()
}
if (-not $transcript -or -not (Test-Path -LiteralPath $transcript -PathType Leaf)) { $transcript = '' }

# fallback with no pane map: newest transcript filed under the cwd, which Claude Code slugs by
# replacing every non-alphanumeric char with a dash
if (-not $transcript) {
    $slug = $cwd -replace '[^a-zA-Z0-9]', '-'
    $newest = $ClaudeDirs.Split(' ') | Where-Object { $_ } | ForEach-Object {
        $dir = Join-Path (Join-Path $_ 'projects') $slug
        if (Test-Path -LiteralPath $dir -PathType Container) { Get-ChildItem -LiteralPath $dir -Filter '*.jsonl' -File }
    } | Sort-Object -Property LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($null -ne $newest) { $transcript = $newest.FullName }
}
if (-not $transcript) { Exit-Recap "no claude code session found for $cwd" }

Write-Phase 'reading transcript'

# condense the transcript: human prompts in full, assistant replies trimmed, tool traffic dropped.
# prompts carry a relative-age tag so the model can date each item without doing the arithmetic.
# only user and assistant lines are parsed; tool output lines can be megabytes each
$digest = New-Object System.Text.StringBuilder
$lastTs = ''
$lastCwd = ''
# shared open: a live claude session may hold the transcript open for appending
$stream = New-Object System.IO.FileStream($transcript, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
$reader = New-Object System.IO.StreamReader($stream, $utf8)
while ($null -ne ($line = $reader.ReadLine())) {
    if ($line -notmatch '"type":\s*"(user|assistant)"') { continue }
    try { $entry = $line | ConvertFrom-Json } catch { continue }
    if ($entry.timestamp) { $lastTs = [string]$entry.timestamp }
    if ($entry.cwd) { $lastCwd = [string]$entry.cwd }
    $content = $entry.message.content
    if ($entry.type -eq 'user' -and $content -is [string]) {
        $t = Get-Stripped $content
        if ($t.Length -gt 0 -and -not $t.StartsWith('[Request interrupted')) {
            $null = $digest.Append("`n[" + (Format-Age ([string]$entry.timestamp)) + '] USER: ' + $t + "`n")
        }
    } elseif ($entry.type -eq 'assistant' -and $null -ne $content -and $content -isnot [string]) {
        $texts = @($content | Where-Object { $_.type -eq 'text' } | ForEach-Object { [string]$_.text })
        $t = Get-Stripped ($texts -join ' ')
        if ($t.Length -gt 0) {
            $null = $digest.Append('CLAUDE: ' + $t.Substring(0, [math]::Min($AssistantTrim, $t.Length)) + "`n")
        }
    }
}
$reader.Dispose()
# the cwd is claude's own, which is the worktree it moved into rather than the pane's shell directory
if ($lastCwd) { $cwd = $lastCwd }
# how stale the recap is: the header states it outright
$lastAge = Format-Age $lastTs

if ($digest.Length -eq 0) { Exit-Recap "transcript has no readable conversation: $transcript" }

# keep the tail: the recent work is what the user is coming back to
$digestBytes = $utf8.GetBytes($digest.ToString())
if ($digestBytes.Length -gt $MaxDigestBytes) {
    $digestText = $utf8.GetString($digestBytes, $digestBytes.Length - $MaxDigestBytes, $MaxDigestBytes)
} else {
    $digestText = $digest.ToString()
}

$prompt = 'Below is a condensed Claude Code session transcript (oldest first) from the directory ' + $cwd + @'
.
Summarize what was worked on so the user can pick the task back up.

Each user prompt is tagged with how long ago it was sent, e.g. "[3h ago] USER: ...".

Rules:
- split the session into distinct pieces of work, NEWEST FIRST, and cover ALL of it
- every distinct piece of work gets its own item - never merge unrelated work into one item, and
  never merge an investigation with the separate fix, review or merge that followed it
- 6 items maximum: if the session holds more, keep the 6 NEWEST and drop the older ones. produce
  fewer than 6 only when the session genuinely contains fewer distinct pieces of work
- "age" is the tag of the most recent prompt in that group, without its square brackets (e.g. "3h ago")
- "title" is at most 8 words
- "detail" is one sentence, at most 25 words, and never states the status
- "status" is judged from the WHOLE transcript, not from that group alone:
    done        the work reached a conclusion anywhere later in the transcript - committed,
                merged, pushed, verified, or a question answered. ALSO done when a later group
                continues it and that one concluded: an investigation whose fix was merged is done
    in progress no conclusion anywhere after it. normally only the newest group can be this
    blocked     it stopped on something unresolved and nothing after it resolved that
    abandoned   dropped with no conclusion and no later work on it
- when unsure between done and in progress, choose done - most work in a finished session concluded
- no markdown, no backticks, no quotes around names, lowercase prose throughout

Transcript:

'@

$schema = '{"type":"object","properties":{"items":{"type":"array","maxItems":6,"items":{"type":"object","properties":{' +
    '"age":{"type":"string"},"title":{"type":"string"},"detail":{"type":"string"},' +
    '"status":{"type":"string","enum":["done","in progress","blocked","abandoned"]}},' +
    '"required":["age","title","detail","status"]}}},"required":["items"]}'

# the claude call is the long wait, so run it as a process and animate the spinner while it works.
# MAX_THINKING_TOKENS=0 and --safe-mode keep it to seconds; see the README
$claudeCmd = Get-Command $ClaudeBin -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $claudeCmd) { Exit-Recap "claude not found: $ClaudeBin" }
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $claudeCmd.Source
$psi.Arguments = ConvertTo-ArgumentString @('-p', '--model', $RecapModel, '--safe-mode', '--no-session-persistence',
    '--tools', '', '--system-prompt',
    'You summarize development session transcripts. Be terse and concrete. Write in lowercase prose. Never exceed a stated length limit.',
    '--json-schema', $schema)
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.StandardOutputEncoding = $utf8
$psi.StandardErrorEncoding = $utf8
$psi.EnvironmentVariables['MAX_THINKING_TOKENS'] = '0'

$frame = 0
Write-Phase 'summarizing' $frame
try {
    $proc = [System.Diagnostics.Process]::Start($psi)
} catch {
    Exit-Recap "could not start claude: $($_.Exception.Message)"
}
$outTask = $proc.StandardOutput.ReadToEndAsync()
$errTask = $proc.StandardError.ReadToEndAsync()
$stdinBytes = $utf8.GetBytes($prompt + $digestText)
$proc.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length)
$proc.StandardInput.Close()
while (-not $outTask.IsCompleted -or -not $errTask.IsCompleted) {
    $frame++
    Write-Phase 'summarizing' $frame
    Start-Sleep -Milliseconds 80
}
$proc.WaitForExit()
$summary = ($outTask.Result + $errTask.Result).Trim()

Clear-Phase
if (-not $summary) { Exit-Recap 'summary failed (empty response from claude)' }
try {
    $parsed = $outTask.Result | ConvertFrom-Json
} catch {
    $parsed = $null
}
if ($null -eq $parsed -or $null -eq $parsed.items) { Exit-Recap "unexpected response: $summary" }

# render by hand rather than through a markdown pager: the two-line item shape (bold age + title,
# indented wrapped detail) is not something a markdown renderer keeps
$width = 100
try { $width = [Console]::WindowWidth } catch { $width = 100 }
if ($width -gt 110) { $width = 110 }
if ($width -lt 46) { $width = 46 }
$body = $width - 8

# right-align the staleness against the header, dropping to its own line when they collide
$stale = "last active $lastAge"
$headLeft = "claude recap  $cwd"
$gap = $width - 4 - $headLeft.Length - $stale.Length

Write-Out "$esc[H$esc[2J$esc[3J"
if ($gap -ge 2) {
    Write-Out ("`n  {0}claude recap{1}  {2}{3}{4}{5}{1}`n" -f $bold, $rst, $dim, $cwd, (' ' * $gap), $stale)
} else {
    Write-Out ("`n  {0}claude recap{1}  {2}{3}{1}`n  {2}{4}{1}`n" -f $bold, $rst, $dim, $cwd, $stale)
}
Write-Out ("  {0}{1}{2}`n`n" -f $dim, ($rule * ($width - 4)), $rst)

# sort here rather than trusting the model's "newest first": it emits oldest-first often enough
$items = @($parsed.items | ForEach-Object { $_.age = ([string]$_.age) -replace '[\[\]]', ''; $_ } |
    Sort-Object -Property @{ Expression = { Get-AgeSecond $_.age } })
foreach ($item in $items) {
    $st = [string]$item.status
    switch ($st) {
        'done' { $stC = "$esc[38;5;108m" }
        'in progress' { $stC = "$esc[38;5;179m" }
        'blocked' { $stC = "$esc[38;5;167m" }
        default { $stC = $dim }
    }
    Write-Out ("  {0}{1}{2} {3}{4}{2} {5}{6}{2}  {7}{8}{2}`n" -f $ageC, $item.age, $rst, $dim, $dash, $bold, $item.title, $stC, $st)
    foreach ($l in (Format-Wrapped ([string]$item.detail) $body)) { Write-Out "      $l`n" }
    Write-Out "`n"
}

Wait-Key
Write-Out "$esc[?25h"
