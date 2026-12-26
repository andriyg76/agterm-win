# Dot-sourced from $PROFILE, not run: Windows PowerShell 5.1 port of opencode-resume.zsh. See README.md.

# opencode: per-agterm-tab session resume.
# Maps the tab's own uuid (AGTERM_SESSION_ID) to an opencode session id under
# ~/.local/state/opencode/agterm/, so restoring the terminal resumes that tab's own
# conversation instead of starting fresh.

# agterm-win replays a captured argv as `& '<full exe path>' ...`, which no function catches, so the
# pane's restore line is pinned to the bare command while it runs and cleared when it returns.
function Invoke-AgtermOpencodePin {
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
        if ($LASTEXITCODE -ne 0 -and -not (Get-Variable -Name AgtermOpencodePinWarned -Scope Global -ValueOnly -ErrorAction SilentlyContinue)) {
            Set-Variable -Name AgtermOpencodePinWarned -Scope Global -Value $true
            Write-Warning -Message "opencode-resume: agterm did not pin this pane's restore line, so a restart will not resume it: $($reply -join ' ')"
        }
    } catch {
        Write-Verbose -Message "opencode-resume: session restore failed: $_"
    }
}

# Session ids of the current project, most recently updated first.
# opencode keeps sessions in sqlite, so the CLI is the only supported way to ask. The list is
# scoped to the project while --session is not scoped at all, so anything listed is resumable.
function Get-AgtermOpencodeSession {
    param($Exe)
    $lines = @()
    try {
        $lines = @(& $Exe session list --format json 2> $null)
    } catch {
        Write-Verbose -Message 'opencode-resume: session list failed'
    }
    foreach ($line in $lines) {
        $text = ([string]$line).Trim()
        if (-not $text.StartsWith('"id": "ses_', [System.StringComparison]::Ordinal)) { continue }   # one field per line
        $text.Substring($text.IndexOf(': "') + 3).Split('"')[0]
    }
}

function opencode {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'keeps the exit code of opencode, not of the pin')]
    param()
    Set-StrictMode -Version 2
    $exe = Get-Command -Name 'opencode' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $exe) { Write-Error -Message 'opencode: no opencode executable on PATH'; return }
    $argv = @($args | ForEach-Object -Process { [string]$_ })

    $sid = ([string]$env:AGTERM_SESSION_ID).ToLowerInvariant()
    if (-not $sid) { & $exe @argv; return }                        # not in an agterm tab -> passthrough

    $stateHome = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { [System.IO.Path]::Combine($HOME, '.local', 'state') }
    $mapf = [System.IO.Path]::Combine($stateHome, 'opencode', 'agterm', $sid)
    $cid = ''
    if ([System.IO.File]::Exists($mapf)) { $cid = ([System.IO.File]::ReadAllText($mapf)).Trim() }

    if ($argv.Count -ge 2 -and ($argv[0] -ceq '-s' -or $argv[0] -ceq '--session') -and $cid -and $argv[1] -ceq $cid) {
        $argv = @($argv | Select-Object -Skip 2)                   # our own flag -> re-decide below
    } else {
        $passthrough = @('-s', '--session', '-c', '--continue', '--fork', '-h', '--help', '-v', '--version',
            'run', 'attach', 'serve', 'web', 'acp', 'mcp', 'models', 'stats', 'export', 'import', 'session', 'plugin', 'plug',
            'db', 'debug', 'agent', 'providers', 'auth', 'github', 'pr', 'upgrade', 'uninstall', 'completion')
        foreach ($a in $argv) {                                    # user steering a session/subcommand?
            if (($passthrough -ccontains $a) -or ($a -clike '--session=*')) { & $exe @argv; return }
        }
    }

    $quoted = @($argv | ForEach-Object -Process { "'" + ($_ -replace "'", "''") + "'" })
    Invoke-AgtermOpencodePin -Restore @(((@('opencode') + $quoted) -join ' '))
    $rc = 0
    try {
        $before = @(Get-AgtermOpencodeSession -Exe $exe)           # what existed before this run
        if ($cid -and ($before -ccontains $cid)) {
            & $exe --session $cid @argv                            # this tab's session is still there -> continue it
            $rc = $LASTEXITCODE
        } else {
            & $exe @argv                                           # nothing to resume -> plain run, then adopt what it made
            $rc = $LASTEXITCODE
            foreach ($id in @(Get-AgtermOpencodeSession -Exe $exe)) {
                if (-not $id -or ($before -ccontains $id)) { continue }   # was already there -> not this run's
                [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($mapf))
                [System.IO.File]::WriteAllText($mapf, $id + "`n")
                break
            }
        }
    } finally {
        Invoke-AgtermOpencodePin -Restore @('--clear')
        $global:LASTEXITCODE = $rc
    }
}
