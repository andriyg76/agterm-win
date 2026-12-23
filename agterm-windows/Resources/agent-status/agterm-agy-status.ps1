# Antigravity CLI (agy) status adapter agterm-win installs, agterm-agy-status.sh's Windows twin. agy parses every
# hook's stdout as one JSON object and needs a decision from PreToolUse and Stop, so the reply is printed before
# anything can exit. PreToolUse's "allow" leaves the tool to agy's own permission check; only the two prompt tools
# route here. agy draws the status line's stdout, so `statusline` prints nothing.
$action = [string] $args[0]
switch ($action) {
    'ask' { [Console]::Out.WriteLine('{"decision":"allow"}') }
    'stop' { [Console]::Out.WriteLine('{"decision":"stop"}') }
    'statusline' { }
    default { [Console]::Out.WriteLine('{}') }
}

# `resumed` outlives an approval because a denial still sends working before its idle, and no hook fires for it
function Get-ConfirmMarker {
    $pane = if ($env:AGTERM_PANE_ID) { $env:AGTERM_PANE_ID } elseif ($env:AGTERM_PANE) { $env:AGTERM_PANE } else { 'left' }
    $key = ("$($env:AGTERM_SESSION_ID)-$pane") -replace '[^A-Za-z0-9._-]', '_'
    Join-Path ([IO.Path]::GetTempPath()) "agterm-agy-confirm-$key"
}

function Read-Marker { try { [IO.File]::ReadAllText((Get-ConfirmMarker)).Trim() } catch { '' } }

# agy runs the status line on each state change, with tool_confirmation_pending set while an approval dialog is open:
# blocked once per dialog, active once it is approved, idle after a denial or Esc
function Send-Confirmation($Payload) {
    $state = Read-Marker
    if ($Payload -and $Payload.tool_confirmation_pending -eq $true) {
        if ($state -eq 'pending') { return }
        $next = 'pending'; $status = @('blocked')
    } elseif ($Payload -and $Payload.agent_state -in @('working', 'tool_use')) {
        if ($state -ne 'pending') { return }
        $next = 'resumed'; $status = @('active', '--blink')
    } else {
        if ($state -ne 'pending' -and -not ($state -eq 'resumed' -and $Payload -and $Payload.agent_state -eq 'idle')) { return }
        $next = ''; $status = @('idle')
    }
    if (Test-SpawnedByAgent) { return }
    $marker = Get-ConfirmMarker
    if ($next) {
        try { [IO.File]::WriteAllText($marker, $next) } catch { return }
    } else {
        Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
    }
    Send-AgtermStatus -StatusArgs $status
}

try {
    . "$PSScriptRoot\agterm-status-lib.ps1"
    if ($action -eq 'statusline') {
        $payload = Read-HookPayload
        if ($env:AGTERM_SESSION_ID) { Send-Confirmation $payload }
        exit 0
    }

    # drained on every action, so agy never writes into a closed pipe
    $payload = Read-HookPayload
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    if (Test-SpawnedByAgent) { exit 0 }

    # a subagent's hooks run in the root's process with no parent field; an empty lastUserInput is the one sign of a child
    $child = $payload -and $payload.PSObject.Properties['lastUserInput'] -and $payload.lastUserInput -eq ''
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
            # nothing refreshes an open dialog's block, so a subagent finishing under it would replace it for good
            if ($child -and (Read-Marker) -eq 'pending') { exit 0 }
        }
        default { exit 0 }
    }
    # the main agent moving on, or any Stop that posts, supersedes the dialog, so a later idle sample must not replace it
    if ((-not $child -or $action -eq 'stop') -and $action -ne 'ask') {
        Remove-Item -LiteralPath (Get-ConfirmMarker) -Force -ErrorAction SilentlyContinue
    }
    if ($status[0] -eq 'active' -and $child) { $status += '--if-idle' }
    Send-AgtermStatus -StatusArgs $status
} catch { }
exit 0
