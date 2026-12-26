# Dot-sourced from $PROFILE, not run: Windows PowerShell 5.1 port of claude-resume.zsh. See README.md.

# Claude Code: per-agterm-tab session resume.
# Binds each tab's Claude Code session id to the tab's own uuid (AGTERM_SESSION_ID),
# so restoring the terminal resumes that tab's own conversation instead of starting fresh.

# agterm-win replays a captured argv as `& '<full exe path>' ...`, which no function catches, so the
# pane's restore line is pinned to the bare command while it runs and cleared when it returns.
function Invoke-AgtermClaudeResumePin {
    param([string[]]$Restore)
    $agtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
    $where = @('--target', $env:AGTERM_SESSION_ID)
    if ($env:AGTERM_PANE_ID) { $where += @('--pane-id', $env:AGTERM_PANE_ID) }
    if ($env:AGTERM_SOCKET) { $where += @('--socket', $env:AGTERM_SOCKET) }
    # a caller's Stop would turn agterm's stderr into a terminating error before the refusal is read
    $ErrorActionPreference = 'Continue'
    try {
        $reply = @(& $agtermCtl session restore @Restore @where 2>&1 | ForEach-Object -Process { "$_" })
        # agterm refuses a pin for a shell it cannot restore; said once, since every launch there is refused alike
        if ($LASTEXITCODE -ne 0 -and -not (Get-Variable -Name AgtermClaudeResumePinWarned -Scope Global -ValueOnly -ErrorAction SilentlyContinue)) {
            Set-Variable -Name AgtermClaudeResumePinWarned -Scope Global -Value $true
            Write-Warning -Message "claude-resume: agterm did not pin this pane's restore line, so a restart will not resume it: $($reply -join ' ')"
        }
    } catch {
        Write-Verbose -Message "claude-resume: session restore failed: $_"
    }
}

# $true for a transcript holding only bridge-session metadata for $Candidate: not resumable, and
# its id cannot be reused.
function Test-AgtermClaudeBridgeOnly {
    param([string]$Path, [string]$Candidate)
    $found = $false
    $reader = New-Object -TypeName System.IO.StreamReader -ArgumentList $Path
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.Length -eq 0) { continue }
            $found = $true
            $bridge = $line.StartsWith('{"type":"bridge-session"', [System.StringComparison]::Ordinal)
            $own = $line.Contains('"sessionId":"' + $Candidate + '"')
            $closed = $line.EndsWith('}', [System.StringComparison]::Ordinal)
            $ids = ($line -cmatch '"bridgeSessionId":"[^"]+"') -and ($line -cmatch '"lastSequenceNum":[0-9]+')
            if (-not ($bridge -and $own -and $closed -and $ids)) { return $false }
        }
    } finally {
        $reader.Dispose()
    }
    return $found
}

function claude {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'keeps the exit code of claude, not of the pin')]
    param()
    Set-StrictMode -Version 2
    $exe = Get-Command -Name 'claude' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $exe) { Write-Error -Message 'claude: no claude executable on PATH'; return }
    $argv = @($args | ForEach-Object -Process { [string]$_ })

    $sid = ([string]$env:AGTERM_SESSION_ID).ToLowerInvariant()
    if (-not $sid) { & $exe @argv; return }                       # not in an agterm tab -> passthrough
    if ($sid -cnotmatch '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
        & $exe @argv; return                                      # malformed tab id -> do not use it in a path
    }

    $replayed = $false
    if ($argv.Count -ge 2 -and (@('--session-id', '-r', '--resume') -ccontains $argv[0])) {
        $replay = $argv[1].ToLowerInvariant()
        if ($replay.Length -eq 36 -and $replay.Substring(0, 28) -ceq $sid.Substring(0, 28)) {
            $replayed = $replay.Substring(28) -cmatch '^[0-9a-f]{8}$'
        }
    }
    if ($replayed) {
        $argv = @($argv | Select-Object -Skip 2)                  # our own flag -> re-decide below
    } else {
        $passthrough = @('-r', '--resume', '--session-id', '-c', '--continue', '-p', '--print', '--bg', '--background',
            '-v', '--version', '-h', '--help', 'agents', 'attach', 'auth', 'auto-mode', 'config', 'doctor', 'gateway',
            'import', 'install', 'logs', 'mcp', 'migrate-installer', 'plugin', 'plugins', 'purge', 'respawn', 'rm',
            'setup-token', 'stop', 'kill', 'ultrareview', 'update', 'upgrade')
        foreach ($a in $argv) {                                   # user steering a session/subcommand/headless?
            if (($passthrough -ccontains $a) -or ($a -clike '--resume=*') -or ($a -clike '--session-id=*') -or ($a -clike '-r=*')) {
                & $exe @argv; return                              # -> hand off untouched
            }
        }
    }

    # The account. CLAUDE_CONFIG_DIR names it for a launch the user typed, but a restored launch
    # arrives without it. The remembered directory is consulted only when the default account holds
    # nothing for this tab, so it never takes a working default-account resume away.
    $default = [System.IO.Path]::Combine($HOME, '.claude')
    $stateHome = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { [System.IO.Path]::Combine($HOME, '.local', 'state') }
    $memo = [System.IO.Path]::Combine($stateHome, 'agterm-claude-resume', $sid)
    $first = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { $default }
    $roots = @($first)
    if (-not $env:CLAUDE_CONFIG_DIR -and [System.IO.File]::Exists($memo)) {
        try {
            $remembered = ([System.IO.File]::ReadAllText($memo) -split "`r?`n")[0]
            if ($remembered -and $remembered -ne $first -and
                [System.IO.Directory]::Exists([System.IO.Path]::Combine($remembered, 'projects'))) {
                $roots += $remembered
            }
        } catch {
            Write-Verbose -Message "claude-resume: ignoring unreadable memo $memo"
        }
    }

    $base = [Convert]::ToInt64($sid.Substring(28), 16)
    $pickRoot = $null; $pickCandidate = $null; $pickAction = $null
    foreach ($root in $roots) {
        $projects = [System.IO.Path]::Combine($root, 'projects')
        $dirs = @()
        if ([System.IO.Directory]::Exists($projects)) {
            $dirs = @(Get-ChildItem -LiteralPath $projects -Directory -ErrorAction SilentlyContinue)
        }
        $candidate = $sid
        $action = $null
        for ($generation = 0; $generation -le 64; $generation++) {
            $candidate = $sid
            if ($generation -gt 0) {
                $tail = [long](($base + $generation) % 4294967296)
                $candidate = $sid.Substring(0, 28) + ('{0:x8}' -f $tail)
            }

            $transcripts = @()
            foreach ($dir in $dirs) {
                $file = [System.IO.Path]::Combine($dir.FullName, $candidate + '.jsonl')
                if ([System.IO.File]::Exists($file)) { $transcripts += $file }
            }
            if ($transcripts.Count -eq 0) { $action = '--session-id'; break }

            foreach ($transcript in $transcripts) {
                if (-not (Test-AgtermClaudeBridgeOnly -Path $transcript -Candidate $candidate)) { $action = '--resume'; break }
            }
            if ($action -eq '--resume') { break }
            # metadata-only transcript -> leave it intact and try the next generation
        }
        if (-not $action) { $action = '--session-id' }           # ran out of generations
        if (-not $pickAction) { $pickRoot = $root; $pickCandidate = $candidate; $pickAction = $action }
        if ($action -eq '--resume') { $pickRoot = $root; $pickCandidate = $candidate; $pickAction = $action; break }
    }

    if ($env:CLAUDE_CONFIG_DIR -and $env:CLAUDE_CONFIG_DIR -ne $default) {
        try {
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($memo))
            [System.IO.File]::WriteAllText($memo, $env:CLAUDE_CONFIG_DIR + "`n")
        } catch {
            Write-Verbose -Message "claude-resume: could not write $memo"
        }
    }

    # Claude Code reads a set CLAUDE_CONFIG_DIR as a separate account even when it names the default
    # directory, so a launch that did not carry one keeps it unset unless the memo's account was picked.
    $setConfig = (-not $env:CLAUDE_CONFIG_DIR) -and ($pickRoot -ne $default)
    $quoted = @($argv | ForEach-Object -Process { "'" + ($_ -replace "'", "''") + "'" })
    Invoke-AgtermClaudeResumePin -Restore @(((@('claude') + $quoted) -join ' '))
    $rc = 0
    try {
        if ($setConfig) { $env:CLAUDE_CONFIG_DIR = $pickRoot }
        & $exe $pickAction $pickCandidate @argv
        $rc = $LASTEXITCODE
    } finally {
        if ($setConfig) { Remove-Item -LiteralPath 'Env:CLAUDE_CONFIG_DIR' -ErrorAction SilentlyContinue }
        Invoke-AgtermClaudeResumePin -Restore @('--clear')
        $global:LASTEXITCODE = $rc
    }
}
