# Codex lifecycle hook agterm-win installs, agterm-codex-status.sh's Windows twin. The argv is the action:
# session-start, user-prompt-submit, pre-tool-use, post-tool-use, permission-request or stop.
#
# Codex fires PermissionRequest before Auto Review decides whether a person must approve, so that event alone would
# flag automatically reviewed tools. One watcher per pane reads the visible footer for an approval dialog instead,
# while Stop checks the final assistant message for a question.
#
# AGTERM_CODEX_WATCH_FILE, AGTERM_CODEX_WATCH_MAX_CHECKS and AGTERM_CODEX_WATCH_INTERVAL tune the watcher as on a Mac.
# A worker Codex started by another agent stays silent (Test-SpawnedByAgent).
try {
    . "$PSScriptRoot\agterm-status-lib.ps1"

    function Test-Question([string] $Message) {
        $prose = New-Object System.Collections.Generic.List[string]
        # a block ends only at a bare fence of its own character, at least as long as the opening one, and
        # a line of inline ```code``` opens none
        $fence = ""
        foreach ($line in $Message -split "`n") {
            $m = [regex]::Match($line, '^\s*(`{3,}|~{3,})(.*)$')
            if ($m.Success) {
                $mark = $m.Groups[1].Value; $rest = $m.Groups[2].Value
                if (-not $fence) {
                    if ($mark[0] -eq '~' -or $rest -notmatch '`') { $fence = $mark; continue }
                } elseif ($mark.StartsWith($fence) -and $rest -notmatch '\S') { $fence = ""; continue }
            }
            if (-not $fence) { $prose.Add($line) }
        }
        $text = ($prose -join "`n") -replace '`[^`]*`', 'code'
        # a ? that opens quoted text ("? for shortcuts") ends no word; the openers include the curly quotes
        $open = '["''' + [char] 0x201C + [char] 0x2018 + '(\[*_]+'
        $close = '[\]"'')*_!' + [char] 0x2019 + [char] 0x201D + ']*'
        $text = [regex]::Replace($text, '(?m)(^|\s)(' + $open + ')\?', '$1$2')
        return [regex]::IsMatch($text, '[^\s]\?' + $close + '(\s|$)')
    }

    function Get-WatchFile([string] $Session, [string] $Pane) {
        if ($env:AGTERM_CODEX_WATCH_FILE) { return $env:AGTERM_CODEX_WATCH_FILE }
        $key = ("$Session-$Pane") -replace '[^A-Za-z0-9._-]', '_'
        return Join-Path ([IO.Path]::GetTempPath()) "agterm-codex-watch-$key"
    }

    # the watch file is missing when no main turn is recorded, empty when one has no watcher, and otherwise holds the
    # watcher's token: completed-* clears an answered prompt to completed, any other token to active
    function Get-Token([string] $File) {
        try { return [IO.File]::ReadAllText($File).Trim() } catch { return $null }
    }

    # Read-Footer is the last 12 lines of the pane in lower case, $null when they cannot be read
    function Read-Footer([string[]] $Target, [string[]] $Extra = @()) {
        $screen = Get-AgtermScreen -Target $Target -Extra $Extra
        if ($null -eq $screen) { return $null }
        return ((@($screen -split "`n") | Select-Object -Last 12) -join "`n").ToLowerInvariant()
    }

    function Test-Prompt([string] $Footer) {
        foreach ($phrase in 'press enter to confirm', 'enter to submit answer', 'enter to submit all', 'allow command?') {
            if ($Footer.Contains($phrase)) { return $true }
        }
        return $false
    }

    function Invoke-Watch([string] $Token, [string] $File, [int] $MaxChecks, [double] $Interval, [string] $ClearMode,
                          [string[]] $Target) {
        $visible = $false
        $check = 0
        while ($check -lt $MaxChecks) {
            if ((Get-Token $File) -ne $Token) { return }
            $footer = Read-Footer $Target
            if ($null -eq $footer) { break }
            # a newer event may have replaced the token during the read, and its status must not be overwritten
            if ((Get-Token $File) -ne $Token) { return }
            if (Test-Prompt $footer) {
                if (-not $visible) {
                    Send-AgtermStatus -StatusArgs @('blocked') -Target $Target
                    $visible = $true
                    # a prompt that opens near the end of the watch gets a full one, or it would stay blocked once answered
                    $check = 0
                }
            } elseif ($visible) {
                # a scrolled pane hides an open prompt, so confirm on the end of the buffer; only then, since that
                # read copies the whole scrollback, and a failed one is tried again on the next check
                $tail = Read-Footer $Target @('--lines', '12')
                if ($null -ne $tail) {
                    if ((Get-Token $File) -ne $Token) { return }
                    if (-not (Test-Prompt $tail)) {
                        # a denied request fires no later hook, so working again is this watcher's to say
                        if ($ClearMode -eq 'completed') { Send-AgtermStatus -StatusArgs @('completed', '--auto-reset') -Target $Target }
                        else { Send-AgtermStatus -StatusArgs @('active', '--blink') -Target $Target }
                        $visible = $false
                    }
                }
            }
            $check++
            if ($check -ge $MaxChecks) { break }
            if ($Interval -gt 0) { Start-Sleep -Milliseconds ([int] ($Interval * 1000)) }
        }
        if ((Get-Token $File) -eq $Token) {
            if ($ClearMode -eq 'completed') { Remove-Item -LiteralPath $File -ErrorAction SilentlyContinue }
            else { try { [IO.File]::WriteAllText($File, '') } catch { } }
        }
    }

    function Start-Watcher([string] $File, [string] $ClearMode = 'active') {
        $token = "$PID-$(Get-Random)"
        if ($ClearMode -eq 'completed') { $token = "completed-$token" }
        [IO.File]::WriteAllText($File, $token)
        $maxChecks = 5400
        if ($env:AGTERM_CODEX_WATCH_MAX_CHECKS -match '^\d+$') { $maxChecks = [int] $env:AGTERM_CODEX_WATCH_MAX_CHECKS }
        $interval = 2
        if ($env:AGTERM_CODEX_WATCH_INTERVAL -match '^\d+(\.\d+)?$') { $interval = $env:AGTERM_CODEX_WATCH_INTERVAL }
        # the watcher inherits no environment through WMI, so it gets the state folder agtermctl resolves the socket from
        $target = Get-AgtermTarget
        $argv = @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
                  '__watch-blocked', $token, $File, $maxChecks, $interval, $AgtermCtl, [string] $env:AGTERM_STATE_DIR, $ClearMode) + $target
        $line = 'powershell.exe ' + (($argv | ForEach-Object { '"' + ([string] $_ -replace '"', '\"') + '"' }) -join ' ')
        # created by WMI, outside any job the agent runs its hooks in and closes when the hook returns
        try {
            Import-Module "$PSHOME\Modules\CimCmdlets\CimCmdlets.psd1"
            $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16] 0 }
            $created = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -ErrorAction Stop `
                -Arguments @{ CommandLine = $line; ProcessStartupInformation = $startup }
            if ($created.ReturnValue -eq 0) { return }
        } catch { }
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ($line.Substring('powershell.exe '.Length))
    }

    $action = [string] $args[0]
    if ($action -eq '__watch-blocked') {
        if ($args.Count -ge 8) {
            $AgtermCtl = [string] $args[5]
            if ($args[6]) { $env:AGTERM_STATE_DIR = [string] $args[6] }
            Invoke-Watch -Token $args[1] -File $args[2] -MaxChecks $args[3] -Interval $args[4] -ClearMode $args[7] `
                -Target @($args | Select-Object -Skip 8)
        }
        exit 0
    }
    if (-not $env:AGTERM_SESSION_ID -or -not $action) { exit 0 }
    # a worker Codex (a reviewer another agent started) touches neither the watcher token nor the pane's status; the
    # blocked watcher above was started by a hook that already passed this check
    if (Test-SpawnedByAgent) { exit 0 }

    $file = Get-WatchFile $env:AGTERM_SESSION_ID $(if ($env:AGTERM_PANE) { $env:AGTERM_PANE } else { 'left' })
    $payload = Read-HookPayload
    # a subagent's events never set the pane's status, or one would overwrite a settled turn (upstream #1350); its
    # approval prompt is still watched for, cleared to completed when no main turn is recorded
    if ((Test-HookField $payload 'agent_id') -and [string] $payload.agent_id) {
        if ($action -eq 'permission-request') {
            $current = Get-Token $file
            if ($null -eq $current) { Start-Watcher $file 'completed' }
            elseif (-not $current) { Start-Watcher $file }
        }
        exit 0
    }
    # Codex's memory consolidation thread reaches the working hooks but never a user Stop, so its events would leave the
    # pane active and replace the foreground watcher; it is ephemeral, so its transcript_path is null
    if (@('session-start', 'user-prompt-submit', 'pre-tool-use', 'post-tool-use') -contains $action -and
        (Test-HookField $payload 'transcript_path') -and $null -eq $payload.transcript_path) { exit 0 }

    switch ($action) {
        'session-start' {
            # a compaction in the middle of a turn keeps its status and watcher
            if ((Test-HookField $payload 'source') -and $payload.source -eq 'compact') { exit 0 }
            Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue
            Send-AgtermStatus -StatusArgs @('idle')
        }
        'user-prompt-submit' {
            Start-Watcher $file
            Send-AgtermStatus -StatusArgs @('active', '--blink')
        }
        { $_ -eq 'pre-tool-use' -or $_ -eq 'post-tool-use' } {
            # a structured question fires no permission request, so a turn that lost its watcher gets one here
            $current = Get-Token $file
            if (-not $current -or $current.StartsWith('completed-')) { Start-Watcher $file }
            Send-AgtermStatus -StatusArgs @('active', '--blink')
        }
        # a candidate only: the watcher reports blocked if Codex then leaves an approval prompt on screen
        'permission-request' { Start-Watcher $file }
        'stop' {
            Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue
            if ($payload -and $payload.last_assistant_message -is [string] -and (Test-Question $payload.last_assistant_message)) {
                Send-AgtermStatus -StatusArgs @('blocked')
            } else {
                Send-AgtermStatus -StatusArgs @('completed', '--auto-reset')
            }
        }
    }
} catch { }
exit 0
