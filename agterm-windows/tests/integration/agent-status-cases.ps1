# What agents report: status, context and info read back through the tree and the title bar, cleared by typing; and the
# bundled PowerShell adapters run as Claude Code and Codex run their hooks, with the hook's JSON on stdin. Dot-sourced
# by shell-cases.ps1 after title-bar-cases.ps1, whose AgtermWin32 helpers it uses.

# Invoke-Adapter runs a staged adapter as an agent's hook does, inside session `$Id`, with `$Payload` on stdin.
function Invoke-Adapter([string]$State, [string]$Id, [string]$Script, [string[]]$Arguments, [string]$Payload, [string]$Pane = "left") {
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    $env:AGTERM_SESSION_ID = $Id
    $env:AGTERM_PANE = $Pane
    $env:AGTERMCTL = $ctl
    try {
        $path = Join-Path (Split-Path $exe) "agent-status\$Script"
        $argv = @("-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", $path) + $Arguments
        if ($Payload) { $out = $Payload | & powershell.exe @argv 2>&1 } else { $out = & powershell.exe @argv 2>&1 }
        "$out"
    } finally {
        Remove-Item Env:AGTERM_STATE_DIR, Env:AGTERM_SESSION_ID, Env:AGTERM_PANE, Env:AGTERMCTL
    }
}

# Invoke-AdapterUnder runs the adapter as Invoke-Adapter does, but as the last of a chain of processes named `$Chain`:
# copies of cmd.exe that each run the next through `cmd /s /c`, so the adapter sees that ancestry. The first, named
# agterm, ends the adapter's walk, so the run's own ancestry (an agent the gate was started from) never counts.
function Invoke-AdapterUnder([string]$State, [string]$Id, [string[]]$Chain, [string]$Script, [string[]]$Arguments, [string]$Payload) {
    $bin = Join-Path $State "fake-agents"
    New-Item -ItemType Directory -Force $bin | Out-Null
    $path = Join-Path (Split-Path $exe) "agent-status\$Script"
    # Windows PowerShell, as the agents run the adapters and Invoke-Adapter does; $PSHOME is PowerShell 7's under the gate
    $line = "`"$((Get-Command powershell.exe).Source)`" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$path`" " + ($Arguments -join " ")
    $inward = @($Chain)
    [array]::Reverse($inward)
    foreach ($name in $inward) {
        $fake = Join-Path $bin "$name.exe"
        if (-not (Test-Path $fake)) { Copy-Item "$env:SystemRoot\System32\cmd.exe" $fake }
        $line = "`"$fake`" /s /c `"$line`""
    }
    $env:AGTERM_STATE_DIR = $State; $env:AGTERM_SESSION_ID = $Id; $env:AGTERM_PANE = "left"; $env:AGTERMCTL = $ctl
    try {
        # cmd /s /c drops only the outermost quotes, so each level hands the next its command line unchanged
        $start = New-Object System.Diagnostics.ProcessStartInfo "$env:SystemRoot\System32\cmd.exe", "/s /c `"$line`""
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $process = [System.Diagnostics.Process]::Start($start)
        if ($Payload) { $process.StandardInput.Write($Payload) }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(60000)) { $process.Kill(); return "the adapter chain did not finish in 60 s" }
        # the adapters always exit 0, so anything else is the chain failing to start one, which a silent case would hide
        if ($process.ExitCode -ne 0) { return "the adapter chain $($Chain -join ' > ') exited $($process.ExitCode)" }
    } finally {
        Remove-Item Env:AGTERM_STATE_DIR, Env:AGTERM_SESSION_ID, Env:AGTERM_PANE, Env:AGTERMCTL
    }
}

# status sets per pane: a split's block holds while the main pane finishes, typing into that pane clears it; context
# shows in the title bar and info under the row's name, and both clear
$shellCases["agent-status"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    Invoke-Ctl $state @("session", "status", "active", "--blink", "--target", $id) | Out-Null
    $node = Get-Node $state $id
    if ($node.status -ne "active" -or -not $node.statusBlink -or "$($node.activePanes)" -ne "left") {
        $failures += "after active: $($node | Select-Object status, statusBlink, activePanes | ConvertTo-Json -Compress)"
    }
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "right") -match ">" } 30)) { $failures += "the split never reached its prompt" }
    Invoke-Ctl $state @("session", "status", "blocked", "--pane", "right", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "status", "completed", "--target", $id) | Out-Null
    $node = Get-Node $state $id
    if ($node.status -ne "blocked" -or $node.statusPane -ne "right") { $failures += "the left pane's completed replaced the right pane's block: $($node.status)/$($node.statusPane)" }
    $refusal = Invoke-Ctl $state @("session", "status", "busy", "--target", $id)
    if ($refusal.ok -or $refusal.error -ne "invalid status") { $failures += "busy replied $($refusal | ConvertTo-Json -Compress)" }

    Invoke-Ctl $state @("session", "context", "PR 12", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "info", "**3** tests", "--markdown", "--target", $id) | Out-Null
    $node = Get-Node $state $id
    if ($node.context -ne "PR 12") { $failures += "context is '$($node.context)'" }
    if ("$($node.info)" -notmatch "tests") { $failures += "info is '$($node.info)'" }
    $window = Get-ShellWindow $Shell
    if ($window -and ([AgtermWin32]::TextOf($window)) -notlike "*PR 12") { $failures += "the title is '$([AgtermWin32]::TextOf($window))'" }
    Save-Snapshot $Shell "status-context-info"

    Invoke-Ctl $state @("session", "type", "--target", $id, "--pane", "right", "y") | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).status -ne "blocked" } 5)) { $failures += "typing into the right pane left its block" }
    Invoke-Ctl $state @("session", "context", "--clear", "--target", $id) | Out-Null
    Invoke-Ctl $state @("session", "info", "--clear", "--target", $id) | Out-Null
    $node = Get-Node $state $id
    if ($node.context -or $node.info) { $failures += "clear left context '$($node.context)', info '$($node.info)'" }
    $failures
}

# the Claude Code adapter: a Stop with a running background task stays working, a subagent's active never covers a
# finished turn; the Codex adapter: a Stop asking a question blocks, its watcher blocks on an approval prompt on screen
# and works again once it is gone, and the memory thread's events report nothing
$shellCases["agent-hooks"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $status = { (Get-Node $state $id).status }
    $out = Invoke-Adapter $state $id "agterm-claude-status.ps1" @("active", "--blink") '{"hook_event_name":"UserPromptSubmit"}'
    if ($out) { $failures += "the Claude adapter printed '$out'" }
    if ((& $status) -ne "active") { $failures += "UserPromptSubmit left '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("completed", "--auto-reset") `
        '{"hook_event_name":"Stop","background_tasks":[{"type":"shell","status":"running"}]}' | Out-Null
    if ((& $status) -ne "active") { $failures += "Stop with a running shell left '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("completed", "--auto-reset") '{"hook_event_name":"Stop"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "Stop left '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("active", "--blink") '{"hook_event_name":"PostToolUse","agent_id":"a1"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "a subagent's PostToolUse replaced completed with '$(& $status)'" }
    # an interrupted turn runs no Stop; Claude Code 2.1.101's Interrupt event idles the row (#410)
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("active", "--blink") '{"hook_event_name":"UserPromptSubmit"}' | Out-Null
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("idle") '{"hook_event_name":"Interrupt"}' | Out-Null
    if (& $status) { $failures += "Interrupt left '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("completed", "--auto-reset") '{"hook_event_name":"Stop"}' | Out-Null

    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("user-prompt-submit") '{"transcript_path":null}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "the memory thread's prompt reported '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("stop") '{"last_assistant_message":"Should I push the branch?"}' | Out-Null
    if ((& $status) -ne "blocked") { $failures += "a Stop asking a question left '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("stop") '{"last_assistant_message":"Done. Press `?` for help."}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "a Stop with a ? in code left '$(& $status)'" }
    # upstream #1320: only a bare fence of the opening's character, at least as long, closes a block
    foreach ($fenced in @(
            @('Done.\n````md\n```\nContinue?\n```\n````\nAll set.', "completed"),
            @('Done.\n~~~\nContinue?\n~~~\nAll set.', "completed"),
            @('Done.\n````md\n```\nx\n```\n````\nContinue?', "blocked"),
            @('Pick:\n```make a```\n```make b```\nWhich one?', "blocked"))) {
        Invoke-Adapter $state $id "agterm-codex-status.ps1" @("stop") ('{"last_assistant_message":"' + $fenced[0] + '"}') | Out-Null
        if ((& $status) -ne $fenced[1]) { $failures += "a Stop with '$($fenced[0])' left '$(& $status)', not $($fenced[1])" }
    }

    $env:AGTERM_CODEX_WATCH_INTERVAL = "0.5"
    $env:AGTERM_CODEX_WATCH_MAX_CHECKS = "60"
    try {
        Invoke-Adapter $state $id "agterm-codex-status.ps1" @("user-prompt-submit") '{"transcript_path":"t.jsonl"}' | Out-Null
    } finally { Remove-Item Env:AGTERM_CODEX_WATCH_INTERVAL, Env:AGTERM_CODEX_WATCH_MAX_CHECKS }
    if ((& $status) -ne "active") { $failures += "user-prompt-submit left '$(& $status)'" }
    Invoke-Ctl $state @("session", "type", "--target", $id, "Write-Host 'Allow command? Press enter to confirm'`r") | Out-Null
    if (-not (Wait-Until { (& $status) -eq "blocked" } 15)) { $failures += "the watcher never blocked on the prompt: '$(& $status)'" }
    Save-Snapshot $Shell "codex-prompt"
    Invoke-Ctl $state @("session", "type", "--target", $id, "Clear-Host`r") | Out-Null
    if (-not (Wait-Until { (& $status) -eq "active" } 15)) { $failures += "the watcher never reported work after the prompt went: '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("stop") '{"last_assistant_message":"Done."}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "the last Stop left '$(& $status)'" }
    # upstream #1350: a subagent's events leave a settled turn alone, and a compaction keeps a working one working
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("post-tool-use") '{"transcript_path":"t.jsonl","agent_id":"sub-1"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "a subagent's post-tool-use replaced completed with '$(& $status)'" }
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("pre-tool-use") '{"transcript_path":"t.jsonl"}' | Out-Null
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("session-start") '{"transcript_path":"t.jsonl","source":"compact"}' | Out-Null
    if ((& $status) -ne "active") { $failures += "a compaction's session-start left '$(& $status)', not active" }
    Invoke-Adapter $state $id "agterm-codex-status.ps1" @("stop") '{"last_assistant_message":"Done."}' | Out-Null
    $failures
}

# upstream 0.45's adapters: AGTERM_CLAUDE_IGNORE_SHELLS lets a background shell end a Claude turn; the Copilot CLI
# adapter maps its four actions, leaves a subagent's stop and a `copilot -p` run's end alone and prints nothing; the agy
# adapter prints the decision agy needs and keeps a turn with background work active unless AGTERM_AGY_IGNORE_BACKGROUND;
# the Grok Build and Cursor adapters (#395) map their actions and stay silent on each other's payloads; Cursor's also names the
# session from a prompt and shows a thought on the info line (#448)
$shellCases["agent-hooks-agents"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $status = { (Get-Node $state $id).status }
    $shellStop = '{"hook_event_name":"Stop","background_tasks":[{"type":"shell","status":"running"}]}'
    $env:AGTERM_CLAUDE_IGNORE_SHELLS = "1"
    try { Invoke-Adapter $state $id "agterm-claude-status.ps1" @("completed", "--auto-reset") $shellStop | Out-Null }
    finally { Remove-Item Env:AGTERM_CLAUDE_IGNORE_SHELLS }
    if ((& $status) -ne "completed") { $failures += "AGTERM_CLAUDE_IGNORE_SHELLS=1 left '$(& $status)' after a Stop with a running shell" }

    $copilot = { param($action, $payload) Invoke-Adapter $state $id "agterm-copilot-status.ps1" @($action) $payload }
    $out = & $copilot "work" '{"prompt":"go"}'
    if ($out) { $failures += "the Copilot adapter printed '$out'" }
    if ((& $status) -ne "active") { $failures += "Copilot work left '$(& $status)'" }
    & $copilot "ask" '{"notificationType":"permission_prompt"}' | Out-Null
    if ((& $status) -ne "blocked") { $failures += "Copilot ask left '$(& $status)'" }
    & $copilot "stop" '{"agentId":"sub1"}' | Out-Null
    if ((& $status) -ne "blocked") { $failures += "a Copilot subagent's stop replaced blocked with '$(& $status)'" }
    & $copilot "stop" '{}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "Copilot stop left '$(& $status)'" }
    & $copilot "end" '{"reason":"complete"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "a copilot -p run's end replaced completed with '$(& $status)'" }
    & $copilot "end" '{"reason":"user_exit"}' | Out-Null
    if (& $status) { $failures += "Copilot end left '$(& $status)'" }

    $agy = { param($action, $payload) Invoke-Adapter $state $id "agterm-agy-status.ps1" @($action) $payload }
    $out = & $agy "invocation" '{}'
    if ($out -ne "{}") { $failures += "agy invocation printed '$out'" }
    if ((& $status) -ne "active") { $failures += "agy invocation left '$(& $status)'" }
    $out = & $agy "ask" '{"toolName":"ask_question"}'
    if ($out -ne '{"decision":"allow"}') { $failures += "agy ask printed '$out'" }
    if ((& $status) -ne "blocked") { $failures += "agy ask left '$(& $status)'" }
    $out = & $agy "stop" '{"fullyIdle":false}'
    if ($out -ne '{"decision":"stop"}') { $failures += "agy stop printed '$out'" }
    if ((& $status) -ne "active") { $failures += "agy stop with background work left '$(& $status)'" }
    $env:AGTERM_AGY_IGNORE_BACKGROUND = "1"
    try { & $agy "stop" '{"fullyIdle":false}' | Out-Null } finally { Remove-Item Env:AGTERM_AGY_IGNORE_BACKGROUND }
    if ((& $status) -ne "completed") { $failures += "AGTERM_AGY_IGNORE_BACKGROUND=1 left '$(& $status)'" }
    # a subagent (empty lastUserInput) reports active only on an idle session (#411)
    & $agy "invocation" '{"lastUserInput":""}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "an agy subagent's invocation replaced completed with '$(& $status)'" }
    & $agy "ask" '{"toolName":"ask_question"}' | Out-Null
    & $agy "stop" '{"fullyIdle":false,"lastUserInput":""}' | Out-Null
    if ((& $status) -ne "blocked") { $failures += "an agy subagent's background-held stop replaced blocked with '$(& $status)'" }
    & $agy "invocation" '{"lastUserInput":"go on"}' | Out-Null
    if ((& $status) -ne "active") { $failures += "an agy root invocation after a question left '$(& $status)'" }
    # upstream #1321: agy's status line samples show an approval dialog as blocked, its approval as work, a denial as idle
    $out = & $agy "statusline" '{"agent_state":"tool_use","tool_confirmation_pending":true}'
    if ($out) { $failures += "agy statusline printed '$out'" }
    if ((& $status) -ne "blocked") { $failures += "an agy approval dialog left '$(& $status)'" }
    & $agy "statusline" '{"agent_state":"working"}' | Out-Null
    if ((& $status) -ne "active") { $failures += "an approved agy dialog left '$(& $status)'" }
    & $agy "statusline" '{"agent_state":"idle"}' | Out-Null
    if (& $status) { $failures += "a denied agy dialog left '$(& $status)'" }
    & $agy "statusline" '{"agent_state":"tool_use","tool_confirmation_pending":true}' | Out-Null
    & $agy "statusline" '{"agent_state":"working"}' | Out-Null
    & $agy "stop" '{}' | Out-Null
    & $agy "statusline" '{"agent_state":"idle"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "an idle sample after an approved turn's Stop replaced completed with '$(& $status)'" }

    # Grok Build's terminal UI also runs Claude Code's and Cursor's hook files: each adapter answers only its own payload
    $grok = { param($action, $payload) Invoke-Adapter $state $id "agterm-grok-status.ps1" @($action) $payload }
    $cursor = { param($action, $payload) Invoke-Adapter $state $id "agterm-cursor-status.ps1" @($action) $payload }
    $out = & $grok "work" '{"hookEventName":"UserPromptSubmit","sessionId":"g1"}'
    if ($out) { $failures += "the Grok adapter printed '$out'" }
    if ((& $status) -ne "active") { $failures += "Grok work left '$(& $status)'" }
    & $grok "notify" '{"hookEventName":"Notification","message":"Grok is idle"}' | Out-Null
    if ((& $status) -ne "active") { $failures += "a Grok notification that is no permission prompt left '$(& $status)'" }
    & $grok "notify" '{"hookEventName":"Notification","notificationType":"permission_prompt"}' | Out-Null
    if ((& $status) -ne "blocked") { $failures += "a Grok permission notification left '$(& $status)'" }
    & $cursor "stop" '{"hookEventName":"Stop","sessionId":"g1"}' | Out-Null
    Invoke-Adapter $state $id "agterm-claude-status.ps1" @("completed", "--auto-reset") '{"hookEventName":"Stop","sessionId":"g1"}' | Out-Null
    if ((& $status) -ne "blocked") { $failures += "the Cursor or Claude adapter answered Grok's payload: '$(& $status)'" }
    & $grok "stop" '{"hookEventName":"Stop","sessionId":"g1"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "Grok stop left '$(& $status)'" }
    & $grok "end" '{"hook_event_name":"sessionEnd","conversation_id":"c1"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "the Grok adapter answered Cursor's payload: '$(& $status)'" }
    & $grok "end" '{"hookEventName":"SessionEnd","sessionId":"g1"}' | Out-Null
    if (& $status) { $failures += "Grok end left '$(& $status)'" }

    $out = & $cursor "work" '{"hook_event_name":"beforeSubmitPrompt","conversation_id":"c1"}'
    if ($out) { $failures += "the Cursor adapter printed '$out'" }
    if ((& $status) -ne "active") { $failures += "Cursor work left '$(& $status)'" }
    & $cursor "stop" '{"hook_event_name":"stop","status":"completed"}' | Out-Null
    if ((& $status) -ne "completed") { $failures += "Cursor stop left '$(& $status)'" }
    & $cursor "work" '{"hook_event_name":"beforeSubmitPrompt"}' | Out-Null
    & $cursor "stop" '{"hook_event_name":"stop","status":"aborted"}' | Out-Null
    if (& $status) { $failures += "an aborted Cursor loop left '$(& $status)'" }

    # a prompt names an automatically named session, and a thought fills the info line until the turn ends (#448)
    $hello = -join [char[]] @(0x41F, 0x440, 0x438, 0x432, 0x456, 0x442)
    & $cursor "prompt" ('{"hook_event_name":"beforeSubmitPrompt","prompt":"' + $hello + ', fix the flaky\ntest"}') | Out-Null
    $name = (Get-Node $state $id).name
    # the adapter runs in this console, whatever its code page: a name that holds is one it never garbled
    if ($name -cne "Cursor: $hello, fix the flaky test") {
        $failures += "a Cursor prompt named the session '$name' (console code page $([Console]::OutputEncoding.CodePage))"
    }
    & $cursor "thought" '{"hook_event_name":"afterAgentThought","text":"Reading\tthe log","duration_ms":12}' | Out-Null
    $info = (Get-Node $state $id).info
    if ($info -ne "Reading the log") { $failures += "a Cursor thought left the info line '$info'" }
    & $cursor "stop" '{"hook_event_name":"stop","status":"completed"}' | Out-Null
    if ((Get-Node $state $id).info) { $failures += "a finished Cursor turn left the info line '$((Get-Node $state $id).info)'" }
    Invoke-Ctl $state @("session", "rename", "Mine", "--target", $id) | Out-Null
    & $cursor "prompt" '{"hook_event_name":"beforeSubmitPrompt","prompt":"other"}' | Out-Null
    $name = (Get-Node $state $id).name
    if ($name -ne "Mine") { $failures += "a Cursor prompt replaced the session's own name with '$name'" }
    $failures
}

# a worker agent another agent started inherits its session, and its hooks leave that session's status alone; the same
# adapter directly under one agent still reports (#221)
$shellCases["agent-hooks-worker"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $status = { (Get-Node $state $id).status }
    Invoke-Ctl $state @("session", "status", "active", "--blink", "--target", $id) | Out-Null

    $out = Invoke-AdapterUnder $state $id @("agterm", "claude", "codex") "agterm-codex-status.ps1" @("stop") '{"last_assistant_message":"Done."}'
    if ($out) { $failures += $out }
    if ((& $status) -ne "active") { $failures += "a worker Codex's Stop replaced the spawner's active with '$(& $status)'" }
    $out = Invoke-AdapterUnder $state $id @("agterm", "codex", "claude") "agterm-claude-status.ps1" @("completed", "--auto-reset") '{"hook_event_name":"Stop"}'
    if ($out) { $failures += $out }
    if ((& $status) -ne "active") { $failures += "a worker Claude's Stop replaced the spawner's active with '$(& $status)'" }

    $out = Invoke-AdapterUnder $state $id @("agterm", "codex") "agterm-codex-status.ps1" @("stop") '{"last_assistant_message":"Done."}'
    if ($out) { $failures += $out }
    if ((& $status) -ne "completed") { $failures += "a Codex in its own pane left '$(& $status)' after Stop" }
    $failures
}

# agterm-shell-integration.ps1, which the profile block dot-sources: a command line naming an agent sets active, the next
# prompt idle, and a repeat of the same line, which PSReadLine keeps out of its history, does it again
$shellCases["agent-shell-integration"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    $status = { (Get-Node $state $id).status }
    $script = Join-Path (Split-Path $exe) "agent-status\agterm-shell-integration.ps1"
    $setup = "`$env:AGTERMCTL = '$ctl'; function goose { Start-Sleep 4 }; . '$script'; 'hooked=' + [bool]`$global:__agtermAgentStatus`r"
    Invoke-Ctl $state @("session", "type", "--target", $id, $setup) | Out-Null
    $hooked = Wait-Until { $text = Get-PaneText $state $id "left"; if ($text -match "hooked=(True|False)") { $Matches[1] } } 15
    if ($hooked -ne "True") { return @("the integration did not hook the session's PSReadLine: '$hooked'") }
    foreach ($run in 1, 2) {
        Invoke-Ctl $state @("session", "type", "--target", $id, "goose`r") | Out-Null
        if (-not (Wait-Until { (& $status) -eq "active" } 15)) { $failures += "goose run $run left '$(& $status)'" }
        elseif (-not (Wait-Until { -not (& $status) } 30)) { $failures += "the prompt after goose run $run left '$(& $status)'" }
    }
    $failures
}

# events.read: a `session wait` started in another process returns once the status lands, and a running
# `agtermctl events` prints it
$shellCases["events-wait"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id) { return @("the session did not start") }
    $failures = @()
    $out = Join-Path $Shell.Dir "events.jsonl"
    $env:AGTERM_STATE_DIR = $state
    try {
        $wait = Start-Process -FilePath $ctl -ArgumentList @("session", "wait", "--until", "completed", "--timeout", "10", "--target", $id) `
            -NoNewWindow -PassThru
        $stream = Start-Process -FilePath $ctl -ArgumentList @("events", "--kind", "status", "--json") -NoNewWindow -PassThru `
            -RedirectStandardOutput $out
    } finally { Remove-Item Env:AGTERM_STATE_DIR }
    # a PassThru process reports no ExitCode unless its handle was taken before it exited
    $wait.Handle | Out-Null
    Start-Sleep -Seconds 2
    Invoke-Ctl $state @("session", "status", "completed", "--target", $id) | Out-Null
    if (-not $wait.WaitForExit(15000)) {
        $failures += "session wait never returned"
        Stop-Process -Id $wait.Id -Force -ErrorAction SilentlyContinue
    } elseif ($wait.ExitCode -ne 0) { $failures += "session wait exited $($wait.ExitCode)" }
    $printed = Wait-Until { if (Test-Path $out) { $text = Get-Content $out -Raw; if ($text -match '"completed"') { $text } } } 10
    if (-not $printed) { $failures += "agtermctl events printed '$(if (Test-Path $out) { Get-Content $out -Raw })'" }
    Stop-Process -Id $stream.Id -Force -ErrorAction SilentlyContinue
    $failures
}
