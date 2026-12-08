# Antigravity CLI (agy) status adapter agterm-win installs, agterm-agy-status.sh's Windows twin. agy parses every
# hook's stdout as one JSON object and needs a decision from PreToolUse and Stop, so the reply is printed before
# anything can exit. PreToolUse's "allow" leaves the tool to agy's own permission check; only the two prompt tools
# route here.
$action = [string] $args[0]
switch ($action) {
    'ask' { [Console]::Out.WriteLine('{"decision":"allow"}') }
    'stop' { [Console]::Out.WriteLine('{"decision":"stop"}') }
    default { [Console]::Out.WriteLine('{}') }
}
try {
    . "$PSScriptRoot\agterm-status-lib.ps1"
    # drained on every action, so agy never writes into a closed pipe
    $payload = Read-HookPayload
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    if (Test-SpawnedByAgent) { exit 0 }

    switch ($action) {
        'invocation' { $status = @('active', '--blink') }
        'ask' { $status = @('blocked') }
        'stop' {
            # fullyIdle is false while a background command, subagent or timer still runs. A subagent's own Stop is often
            # the last event agy sends, so it completes even when the root is still mid-turn.
            # AGTERM_AGY_IGNORE_BACKGROUND=1 completes the turn anyway
            if ($payload -and $payload.fullyIdle -eq $false -and $env:AGTERM_AGY_IGNORE_BACKGROUND -ne '1') {
                $status = @('active', '--blink')
            } else {
                $status = @('completed', '--auto-reset')
            }
        }
        default { exit 0 }
    }
    # a subagent's hooks run in the root's process with no parent field; an empty lastUserInput is the one sign of a child
    if ($status[0] -eq 'active' -and $payload -and $payload.PSObject.Properties['lastUserInput'] -and $payload.lastUserInput -eq '') {
        $status += '--if-idle'
    }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
