# Cursor (Grok Build's Agents Window) status adapter agterm-win installs in ~/.cursor/hooks.json. The argument is the
# hook's action: work (a prompt or a finished tool), stop (the agent loop ended, with its status) or end (the session
# ended). Cursor has no permission-prompt event, so a row never turns blocked from here. Grok Build's terminal UI also
# runs this file; its camelCase payload is the Grok adapter's, so this one stays silent on it.
try {
    $action = [string] $args[0]
    . "$PSScriptRoot\agterm-status-lib.ps1"
    $payload = Read-HookPayload
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    if (Test-HookField $payload 'hookEventName') { exit 0 }
    if (Test-SpawnedByAgent) { exit 0 }

    switch ($action) {
        'work' { $status = @('active', '--blink') }
        # an aborted or failed loop ends the turn without a result to look at
        'stop' { $status = if (-not $payload -or $payload.status -eq 'completed') { @('completed', '--auto-reset') } else { @('idle') } }
        'end' { $status = @('idle') }
        default { exit 0 }
    }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
