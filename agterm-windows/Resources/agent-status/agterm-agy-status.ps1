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
            # fullyIdle is false while a background command, subagent or timer still runs; agy wakes the agent when it
            # finishes, and that turn's Stop completes. AGTERM_AGY_IGNORE_BACKGROUND=1 completes the turn anyway
            if ($payload -and $payload.fullyIdle -eq $false -and $env:AGTERM_AGY_IGNORE_BACKGROUND -ne '1') {
                $status = @('active', '--blink')
            } else {
                $status = @('completed', '--auto-reset')
            }
        }
        default { exit 0 }
    }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
