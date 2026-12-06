# Grok Build terminal UI status adapter agterm-win installs in ~/.grok/hooks. The argument is the hook's action: work (a
# prompt or a finished tool), notify (a notification, a permission prompt among them), stop (the turn ended) or end (the
# session ended). Grok also runs Claude Code's and Cursor's hook files, whose adapters stay silent on its camelCase
# payload, and this one stays silent on theirs. Grok ignores a passive hook's stdout, so this prints nothing.
try {
    $action = [string] $args[0]
    . "$PSScriptRoot\agterm-status-lib.ps1"
    $payload = Read-HookPayload
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    if ($payload -and -not (Test-HookField $payload 'hookEventName')) { exit 0 }
    if (Test-SpawnedByAgent) { exit 0 }

    switch ($action) {
        'work' { $status = @('active', '--blink') }
        'notify' {
            $kind = "$($payload.notificationType) $($payload.type) $($payload.message)"
            if ($kind -notmatch 'permission|approv') { exit 0 }
            $status = @('blocked')
        }
        'stop' { $status = @('completed', '--auto-reset') }
        'end' { $status = @('idle') }
        default { exit 0 }
    }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
