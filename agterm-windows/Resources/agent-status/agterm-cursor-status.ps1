# Cursor (Grok Build's Agents Window) status adapter agterm-win installs in ~/.cursor/hooks.json. The argument is the
# hook's action: prompt (a submitted prompt), work (a finished tool), thought (a finished thinking block), stop (the agent
# loop ended, with its status) or end (the session ended). Cursor has no permission-prompt event, so a row never turns
# blocked from here. Grok Build's terminal UI also runs this file; its camelCase payload is the Grok adapter's, so this
# one stays silent on it.
try {
    $action = [string] $args[0]
    . "$PSScriptRoot\agterm-status-lib.ps1"
    $payload = Read-HookPayload
    if (-not $env:AGTERM_SESSION_ID) { exit 0 }
    if (Test-HookField $payload 'hookEventName') { exit 0 }
    if (Test-SpawnedByAgent) { exit 0 }

    $session = @('--target', $env:AGTERM_SESSION_ID)
    if ($env:AGTERM_SOCKET) { $session += @('--socket', $env:AGTERM_SOCKET) }
    $prefix = 'Cursor: '
    switch ($action) {
        'prompt' {
            Send-AgtermStatus -StatusArgs @('active', '--blink')
            $prompt = if ($payload) { Get-OneLine ([string] $payload.prompt) 48 } else { '' }
            $node = if ($prompt) { Get-AgtermSession } else { $null }
            if (-not $node) { exit 0 }
            # a name the user gave is theirs: only an automatic name or one this adapter set follows the prompt
            $leaf = { param($path) $part = ([string] $path).TrimEnd('\', '/') -split '[\\/]' | Select-Object -Last 1; if ($part) { $part } else { '/' } }
            $automatic = @([string] $node.title, $(if ($node.cwd) { & $leaf $node.cwd } else { '~' }), $(if ($node.splitCwd) { & $leaf $node.splitCwd })) |
                Where-Object { $_ } | ForEach-Object { $_.Trim() }
            $name = [string] $node.name
            if ($name.StartsWith($prefix, [StringComparison]::Ordinal) -or $automatic -contains $name) {
                $text = Get-TextArguments ($prefix + $prompt)
                try { & $AgtermCtl session rename @session @text *> $null } catch { }
            }
        }
        'thought' {
            $text = if ($payload) { Get-OneLine ([string] $payload.text) 120 } else { '' }
            if ($text) { $text = Get-TextArguments $text; try { & $AgtermCtl session info --hide-after 120 @session @text *> $null } catch { } }
        }
        'work' { Send-AgtermStatus -StatusArgs @('active', '--blink') }
        { $_ -in 'stop', 'end' } {
            # an aborted or failed loop ends the turn without a result to look at
            $status = if ($action -eq 'end') { @('idle') }
                elseif (-not $payload -or $payload.status -eq 'completed') { @('completed', '--auto-reset') } else { @('idle') }
            Send-AgtermStatus -StatusArgs $status
            # the thought line describes a turn that is over
            try { & $AgtermCtl session info --clear @session *> $null } catch { }
        }
        default { exit 0 }
    }
} catch { }
exit 0
