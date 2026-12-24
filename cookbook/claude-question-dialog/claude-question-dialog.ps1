# claude-question-dialog: Claude Code's AskUserQuestion as an agterm question dialog (Windows PowerShell 5.1).
#
# A PreToolUse hook (matcher AskUserQuestion), claude-question-dialog.sh's Windows twin. It asks each question in an
# `agtermctl ask` dialog over Claude's pane and prints the hook decision that answers the call. Anything else (Esc,
# Cancel, an error, no agterm, a subagent, `claude -p`, a worker started by another agent, a question a paired phone
# holds) prints nothing and exits 0, so Claude asks the question itself in the terminal.
$ErrorActionPreference = 'Stop'
try {
    if (-not $env:AGTERM_SESSION_ID -or -not $env:AGTERM_PANE_ID) { exit 0 }
    # Claude Code sets cli only for the agent at a terminal; claude -p runs as sdk-cli
    if ($env:CLAUDE_CODE_ENTRYPOINT -and $env:CLAUDE_CODE_ENTRYPOINT -ne 'cli') { exit 0 }
    $ctl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
    $tool = (Get-Command $ctl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $tool) { exit 0 }

    # the nearest agent above this hook is Claude itself; another one further up means a worker some agent started, and
    # a Claude started with -p/--print has nobody at its terminal
    $agents = @('claude', 'codex', 'agy', 'copilot', 'kimi', 'opencode', 'pi', 'gemini', 'cursor-agent', 'aider', 'crush', 'goose', 'grok')
    $table = @{}
    foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine) { $table[[int]$p.ProcessId] = $p }
    $id = [int]$table[$PID].ParentProcessId; $runs = 0; $prev = ''; $hops = 0; $claude = 0
    while ($table.ContainsKey($id) -and $hops -lt 64) {
        $p = $table[$id]; $hops++
        $name = [IO.Path]::GetFileNameWithoutExtension([string]$p.Name).ToLowerInvariant()
        if ($name -eq 'node' -and $p.CommandLine -match '[\\/]@anthropic-ai[\\/]claude-code[\\/]') { $name = 'claude' }
        if ($agents -contains $name -and $name -ne $prev) {
            $runs++
            if ($runs -gt 1) { exit 0 }
            $claude = $id
            if (" $($p.CommandLine) " -match '\s(-p|--print)\s') { exit 0 }
        }
        $prev = $name; $id = [int]$p.ParentProcessId
    }

    # agterm's own `agtermctl agent-question` hook runs beside this one. It holds the question for a paired phone only
    # while nobody is at the computer, and then keeps running until the phone answers; otherwise it is refused at once and
    # exits. One under the same Claude that has run for two seconds means the phone has the question: a dialog left open
    # would keep Claude waiting on this hook after the phone answered, so the dialog closes and the hook steps aside.
    $keys = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    $phone = $claude -and (Test-Path -LiteralPath $keys -PathType Leaf) -and ([IO.File]::ReadAllText($keys)).Contains('agterm-phone:')
    function HeldForPhone {
        $now = Get-Date; $table = @{}
        foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, CommandLine, CreationDate) { $table[[int]$p.ProcessId] = $p }
        foreach ($p in $table.Values) {
            if ($p.CommandLine -notmatch 'agtermctl[^ ]*\s+agent-question' -or ($now - $p.CreationDate).TotalSeconds -lt 2) { continue }
            $up = [int]$p.ParentProcessId; $hops = 0
            while ($table.ContainsKey($up) -and $hops -lt 64) {
                if ($up -eq $claude) { return $true }
                $up = [int]$table[$up].ParentProcessId; $hops++
            }
        }
        $false
    }

    # the payload's bytes as Claude wrote them: $input would re-encode a non-ASCII question
    $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))
    $call = $reader.ReadToEnd() | ConvertFrom-Json
    if ($call.hook_event_name -ne 'PreToolUse' -or $call.tool_name -ne 'AskUserQuestion' -or $call.agent_id) { exit 0 }
    $questions = @($call.tool_input.questions)
    if ($questions.Count -lt 1 -or $questions.Count -gt 4) { exit 0 }

    # Win32 argv: each argument quoted, inner quotes and the backslashes before them doubled
    function Quote([string]$s) { '"' + ($s -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }
    function Run([string[]]$arguments) {
        $info = New-Object Diagnostics.ProcessStartInfo $tool
        $info.Arguments = ($arguments | ForEach-Object { Quote $_ }) -join ' '
        $info.UseShellExecute = $false; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = New-Object Text.UTF8Encoding $false
        $process = [Diagnostics.Process]::Start($info)
        $null = $process.StandardError.ReadToEndAsync()
        $out = $process.StandardOutput.ReadToEnd(); $process.WaitForExit()
        if (-not $out.Trim()) { return $null }
        try { $out | ConvertFrom-Json } catch { $null }
    }
    $socket = @(); if ($env:AGTERM_SOCKET) { $socket = @('--socket', $env:AGTERM_SOCKET) }
    # with a paired phone the dialog opens without blocking and is polled, so it can close when the phone takes the question
    function Ask([string[]]$arguments) {
        if (-not $phone) { return Run $arguments }
        $id = (Run ($arguments + '--no-block')).id
        if (-not $id) { return $null }
        while ($true) {
            $reply = Run (@('ask', 'result', $id, '--json') + $socket)
            # pending exits 1 with a result; no result at all means the socket is gone
            if (-not $reply -or -not $reply.result) { return $null }
            if ($reply.result -ne 'pending') { return $reply }
            if (HeldForPhone) { $null = Run (@('ask', 'cancel', $id) + $socket); return $null }
            Start-Sleep -Seconds 1
        }
    }

    $dot = [char]0x00B7 # the file stays ASCII: PowerShell 5.1 reads a BOM-less script as ANSI
    # Claude reports itself working while its hooks run, so a dialog waiting in a session nobody looks at would go unseen
    function Status([string]$state) {
        $a = @('session', 'status', $state, '--target', $env:AGTERM_SESSION_ID, '--pane-id', $env:AGTERM_PANE_ID)
        if ($env:AGTERM_SOCKET) { $a += @('--socket', $env:AGTERM_SOCKET) }
        & $tool @a | Out-Null
    }
    $answers = [ordered]@{}
    Status 'blocked'
    for ($i = 0; $i -lt $questions.Count; $i++) {
        $q = $questions[$i]; $options = @($q.options)
        if (-not $q.question -or $options.Count -lt 1 -or $options.Count -gt 50) { exit 0 }
        $message = 'Claude Code'
        if ($questions.Count -gt 1) { $message += " $dot $($i + 1) of $($questions.Count)" }
        if ($q.header) { $message += " $dot $($q.header)" }
        $button = if ($i + 1 -lt $questions.Count) { 'send=Next' } else { 'send=Send' }
        $arguments = @('ask', $q.question, '--message', $message, '--target', $env:AGTERM_SESSION_ID, '--pane-id', $env:AGTERM_PANE_ID,
            '--button', $button, '--button', 'cancel=Cancel', '--cancel', 'cancel', '--other', 'Other', '--json')
        if ($env:AGTERM_SOCKET) { $arguments += @('--socket', $env:AGTERM_SOCKET) }
        if ($q.multiSelect) { $arguments += '--multiple' }
        for ($o = 0; $o -lt $options.Count; $o++) {
            if (-not $options[$o].label) { exit 0 }
            $arguments += @('--choice', "$o=$($options[$o].label)")
            if ($options[$o].description) { $arguments += @('--choice-subtitle', "$o=$($options[$o].description)") }
        }
        $answer = ''
        foreach ($attempt in 1, 2) {
            $reply = Ask $arguments
            if (-not $reply -or $reply.result -ne 'answered' -or $reply.id -ne 'send') { exit 0 }
            $values = @(@($reply.selected) | Where-Object { $_ -ne $null } | ForEach-Object { $options[[int]$_].label })
            if ($reply.text) { $values += $reply.text }
            $answer = $values -join ', '
            if ($answer) { break }
            # Claude takes an empty answer as none; a checkbox list sent with nothing ticked is asked once more
            $arguments[3] = "$message $dot pick one or type an answer"
        }
        if (-not $answer) { exit 0 }
        $answers[[string]$q.question] = $answer
    }

    Status 'active'
    $updated = [ordered]@{}
    foreach ($property in $call.tool_input.PSObject.Properties) { $updated[$property.Name] = $property.Value }
    $updated['answers'] = $answers
    $decision = @{ hookSpecificOutput = [ordered]@{ hookEventName = 'PreToolUse'; permissionDecision = 'allow'; updatedInput = $updated } }
    $bytes = (New-Object Text.UTF8Encoding $false).GetBytes(($decision | ConvertTo-Json -Depth 12 -Compress))
    $stdout = [Console]::OpenStandardOutput(); $stdout.Write($bytes, 0, $bytes.Length); $stdout.Flush()
} catch {
    # any failure leaves the question to Claude, which asks it in the terminal
    exit 0
}
exit 0
