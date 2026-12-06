# Claude Code status adapter agterm-win installs, agterm-claude-status.sh's Windows twin: the argv is the status
# to set (`active --blink`, `completed --auto-reset`, `blocked`), rewritten by what the hook's JSON payload says.
# A worker started from inside a session stays silent (Test-SpawnedByAgent).
try {
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    . "$PSScriptRoot\agterm-status-lib.ps1"

    if (Test-SpawnedByAgent) { exit 0 }

    $status = @($args)
    $payload = Read-HookPayload
    # Grok Build's terminal UI runs Claude Code's hooks too, with its own camelCase payload; its adapter reports that
    if (Test-HookField $payload 'hookEventName') { exit 0 }
    if ($payload) {
        if ($payload.agent_id) {
            if ($status[0] -eq 'active') { $status += '--if-idle' }
        } elseif ($status[0] -eq 'completed' -and $payload.hook_event_name -eq 'Stop') {
            # a running subagent, workflow or shell keeps the row working; --auto-reset would idle it on the next visit.
            # AGTERM_CLAUDE_IGNORE_SHELLS=1 lets a long-running background shell end the turn
            $holding = @('subagent', 'workflow')
            if ($env:AGTERM_CLAUDE_IGNORE_SHELLS -ne '1') { $holding += 'shell' }
            foreach ($task in @($payload.background_tasks)) {
                if ($task -and $task.status -eq 'running' -and $holding -contains $task.type) {
                    $status = @('active', '--blink')
                    break
                }
            }
        }
    }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
