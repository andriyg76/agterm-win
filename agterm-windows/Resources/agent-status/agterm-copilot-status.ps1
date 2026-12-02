# GitHub Copilot CLI status adapter agterm-win installs, agterm-copilot-status.sh's Windows twin. The argument is the
# hook's action: work (a prompt or a finished tool), ask (a permission prompt), stop (the agent's turn ended) or end
# (the session ended). Copilot parses a hook's stdout as JSON, so this prints nothing.
try {
    $action = [string] $args[0]
    . "$PSScriptRoot\agterm-status-lib.ps1"
    # drained on every action, so Copilot never writes into a closed pipe
    $payload = Read-HookPayload
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    if (Test-SpawnedByAgent) { exit 0 }

    # a subagent's hooks carry its agentId: its tool must not clear the main agent's permission prompt, and its own
    # agentStop fires while the main turn goes on
    $subagent = [bool] ($payload -and $payload.agentId)
    switch ($action) {
        'work' {
            $status = @('active', '--blink')
            if ($subagent) { $status += '--if-idle' }
        }
        'ask' { $status = @('blocked') }
        'stop' {
            if ($subagent) { exit 0 }
            $status = @('completed', '--auto-reset')
        }
        'end' {
            # a `copilot -p` run ends with reason "complete" right after its agentStop; idle would erase it
            if ($subagent -or ($payload -and $payload.reason -eq 'complete')) { exit 0 }
            $status = @('idle')
        }
        default { exit 0 }
    }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
