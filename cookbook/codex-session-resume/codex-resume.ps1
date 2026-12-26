# Dot-sourced from $PROFILE, not run: Windows PowerShell 5.1 port of codex-resume.zsh. See README.md.
# The mapping it reads is written by the codex-resume-hook SessionStart hook.

# Codex CLI: per-agterm-tab session resume.
# Maps the tab's own uuid (AGTERM_SESSION_ID) to a codex session id under ~/.codex/agterm/,
# so restoring the terminal resumes that tab's own conversation instead of starting fresh.

# agterm-win replays a captured argv as `& '<full exe path>' ...`, which no function catches, so the
# pane's restore line is pinned to the bare command while it runs and cleared when it returns.
function Invoke-AgtermCodexResumePin {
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
        if ($LASTEXITCODE -ne 0 -and -not (Get-Variable -Name AgtermCodexResumePinWarned -Scope Global -ValueOnly -ErrorAction SilentlyContinue)) {
            Set-Variable -Name AgtermCodexResumePinWarned -Scope Global -Value $true
            Write-Warning -Message "codex-resume: agterm did not pin this pane's restore line, so a restart will not resume it: $($reply -join ' ')"
        }
    } catch {
        Write-Verbose -Message "codex-resume: session restore failed: $_"
    }
}

# The conversation a rollout resumes: payload.session_id of its first-line session_meta, which a
# multi-agent child sets to its root, else the UUID at the end of the filename.
function Get-AgtermCodexRootId {
    param([string]$Path)
    $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $id = if ($name.Length -gt 36) { $name.Substring($name.Length - 36) } else { $name }
    $line = $null
    try {
        $reader = New-Object -TypeName System.IO.StreamReader -ArgumentList $Path
        try { $line = $reader.ReadLine() } finally { $reader.Dispose() }
    } catch {
        Write-Verbose -Message "codex-resume: cannot read $Path"
    }
    $marker = '"session_id":"'
    if ($null -ne $line -and $line.Contains('"type":"session_meta"') -and $line.Contains($marker)) {
        $candidate = $line.Substring($line.IndexOf($marker) + $marker.Length).Split('"')[0]
        if ($candidate -match '^.{8}-.{4}-.{4}-.{4}-.{12}$') { $id = $candidate }
    }
    if ($id -match '^.{8}-.{4}-.{4}-.{4}-.{12}$') { return $id }
    return $null
}

# Rollouts under ~/.codex/sessions named rollout-*-<id><suffix>, in path order like zsh's glob.
function Get-AgtermCodexRollout {
    param([string]$Id, [string]$Suffix)
    $sessions = [System.IO.Path]::Combine($HOME, '.codex', 'sessions')
    if (-not [System.IO.Directory]::Exists($sessions)) { return @() }
    $pattern = "rollout-*-$Id$Suffix"
    return @(Get-ChildItem -LiteralPath $sessions -Recurse -File -Filter $pattern -ErrorAction SilentlyContinue |
        Where-Object -FilterScript { $_.Name -like $pattern } |
        Sort-Object -Property FullName |
        ForEach-Object -Process { $_.FullName })
}

function codex {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'keeps the exit code of codex, not of the pin')]
    param()
    Set-StrictMode -Version 2
    $exe = Get-Command -Name 'codex' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $exe) { Write-Error -Message 'codex: no codex executable on PATH'; return }
    $argv = @($args | ForEach-Object -Process { [string]$_ })

    $sid = ([string]$env:AGTERM_SESSION_ID).ToLowerInvariant()
    if (-not $sid) { & $exe @argv; return }

    # Every codex this function launches past the passthrough list gets these. The hook records a
    # conversation only for a codex whose environment carries CODEX_AGTERM_TAB, and the -c blanks it
    # for that codex's own tool commands. --no-daemon keeps the hook in this codex process. The value
    # is TOML's '' rather than "": Windows PowerShell 5.1 strips unescaped double quotes from a native
    # argument.
    $own = @('--no-daemon', '-c', "shell_environment_policy.set.CODEX_AGTERM_TAB=''")

    # A replayed argv starts with `own` and maybe the `resume <id>` this function added: drop both so
    # the replay is decided again from the mapping rather than passed through as an explicit resume.
    if ($argv.Count -ge 3 -and $argv[0] -ceq $own[0] -and $argv[1] -ceq $own[1] -and $argv[2] -ceq $own[2]) {
        $argv = @($argv | Select-Object -Skip 3)
        if ($argv.Count -ge 2 -and $argv[0] -ceq 'resume' -and $argv[1] -match '^.{8}-.{4}-.{4}-.{4}-.{12}$') {
            $argv = @($argv | Select-Object -Skip 2)
        }
    }

    $passthrough = @('-h', '--help', '-V', '--version', '--remote',
        'agents', 'exec', 'e', 'review', 'login', 'logout', 'mcp', 'plugin', 'mcp-server', 'app-server', 'remote-control',
        'app', 'completion', 'update', 'doctor', 'sandbox', 'debug', 'apply', 'a', 'resume', 'queue', 'archive', 'delete',
        'migrate-rollouts', 'migrate-nfs-db', 'unarchive', 'fork', 'cloud', 'exec-server', 'features', 'help')
    foreach ($a in $argv) {
        if (($passthrough -ccontains $a) -or ($a -clike '--remote=*')) { & $exe @argv; return }
    }

    # `own` carries --no-daemon, and codex refuses the flag twice, so a typed one is dropped. Words
    # after a quoted '--' are prompt text and pass through as typed (PowerShell consumes a bare --).
    $kept = @()
    $prompt = $false
    foreach ($a in $argv) {
        if ($a -ceq '--') { $prompt = $true }
        if (-not $prompt -and $a -ceq '--no-daemon') { continue }
        $kept += $a
    }
    $argv = $kept

    $mapf = [System.IO.Path]::Combine($HOME, '.codex', 'agterm', $sid)
    $cid = ''
    if ([System.IO.File]::Exists($mapf)) { $cid = ([System.IO.File]::ReadAllText($mapf)).Trim() }
    $run = $null
    if ($cid -match '^[0-9a-fA-F-]{36}$') {
        $plain = @(Get-AgtermCodexRollout -Id $cid -Suffix '.jsonl')
        if ($plain.Count -gt 0) {
            $rid = Get-AgtermCodexRootId -Path $plain[0]
            $roots = @(Get-AgtermCodexRollout -Id $rid -Suffix '.jsonl') + @(Get-AgtermCodexRollout -Id $rid -Suffix '.jsonl.zst')
            if ($rid -and $roots.Count -gt 0) {
                if ($rid -ne $cid) { [System.IO.File]::WriteAllText($mapf, $rid + "`n") }
                $run = @('resume', $rid)
            }
        }
        # Codex can keep a rollout compressed, and its first line cannot be read without decompressing
        # it. When no plain rollout led to a root, a compressed one under the mapped id is resumed as
        # it is, without the child to root repair.
        if ($null -eq $run -and @(Get-AgtermCodexRollout -Id $cid -Suffix '.jsonl.zst').Count -gt 0) {
            $run = @('resume', $cid)
        }
    }
    if ($null -eq $run) { $run = @() }

    $quoted = @($argv | ForEach-Object -Process { "'" + ($_ -replace "'", "''") + "'" })
    Invoke-AgtermCodexResumePin -Restore @(((@('codex') + $quoted) -join ' '))
    $previousTab = $env:CODEX_AGTERM_TAB
    $rc = 0
    try {
        $env:CODEX_AGTERM_TAB = $sid
        & $exe @own @run @argv
        $rc = $LASTEXITCODE
    } finally {
        $env:CODEX_AGTERM_TAB = $previousTab
        Invoke-AgtermCodexResumePin -Restore @('--clear')
        $global:LASTEXITCODE = $rc
    }
}
