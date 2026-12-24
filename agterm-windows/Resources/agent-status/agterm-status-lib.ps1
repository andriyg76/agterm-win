# Shared by agterm-win's agent-status adapters, the Windows twins of agterm's macOS hook scripts. Windows
# PowerShell 5.1 compatible and ASCII only, since 5.1 reads a BOM-less script in the ANSI code page.
#
# Auto-loading a cmdlet scans every PSModulePath folder, over 20 s per hook where many modules are installed (Az on
# GitHub's windows-11-arm), so the adapters import what they use from $PSHOME and never auto-load.
$PSModuleAutoLoadingPreference = 'None'
Import-Module "$PSHOME\Modules\Microsoft.PowerShell.Management\Microsoft.PowerShell.Management.psd1"
Import-Module "$PSHOME\Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1"

# agtermctl resolution, as agterm-agent-status.sh does it: $env:AGTERMCTL, else the path agterm-win wrote below
# at install, else agtermctl on PATH once that path is gone (an uninstalled or moved build).
$AgtermCtl = 'agtermctl' # agterm-win installs its agtermctl path here
if ($env:AGTERMCTL) { $AgtermCtl = $env:AGTERMCTL }
elseif (-not (Test-Path -LiteralPath $AgtermCtl -PathType Leaf)) { $AgtermCtl = 'agtermctl' }

# AgtermTarget is the session, socket and pane a call addresses, from the variables agterm gives each pane.
function Get-AgtermTarget {
    $target = @('--target', $env:AGTERM_SESSION_ID)
    if ($env:AGTERM_SOCKET) { $target += @('--socket', $env:AGTERM_SOCKET) }
    if ($env:AGTERM_PANE) { $target += @('--pane', $env:AGTERM_PANE) }
    return , $target
}

# Send-AgtermStatus runs `agtermctl session status STATE [FLAGS]` for this pane; output and failures are dropped,
# since a hook's stdout reaches the agent and a failure must never block it.
function Send-AgtermStatus([string[]] $StatusArgs, [string[]] $Target = (Get-AgtermTarget)) {
    try { & $AgtermCtl session status @StatusArgs @Target *> $null } catch { }
}

# Get-AgtermScreen is the pane's visible text, or what `session text` $Extra asks for, $null once the session or the app
# is gone.
function Get-AgtermScreen([string[]] $Target = (Get-AgtermTarget), [string[]] $Extra = @()) {
    try {
        $text = & $AgtermCtl session text @Extra @Target 2> $null
        if ($LASTEXITCODE -ne 0) { return $null }
        return (@($text) -join "`n")
    } catch { return $null }
}

# Read-HookPayload is the hook's JSON on stdin, read only when stdin is not a console and for at most two seconds,
# so an inherited open pipe never holds the agent; $null when absent or unparseable. Read as UTF-8, which the agents
# write: Windows PowerShell's [Console]::In decodes a pipe in the OEM code page and garbles a non-ASCII prompt.
function Read-HookPayload {
    try {
        if (-not [Console]::IsInputRedirected) { return $null }
        $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding($false)))
        $read = $reader.ReadToEndAsync()
        if (-not $read.Wait(2000) -or -not $read.Result) { return $null }
        return ConvertFrom-Json $read.Result
    } catch { return $null }
}

# Get-AgtermSession is this session's node from `tree --json`, the frontmost window's first and then each window's,
# $null when the app does not answer or lists no such id.
function Get-AgtermSession {
    $socket = if ($env:AGTERM_SOCKET) { @('--socket', $env:AGTERM_SOCKET) } else { @() }
    function Read-Ctl([string[]] $Arguments) {
        try {
            $text = & $AgtermCtl @Arguments --json @socket 2> $null
            if ($LASTEXITCODE -eq 0) { return ConvertFrom-Json (@($text) -join "`n") }
        } catch { }
        return $null
    }
    function Find-Node($Root) {
        $pending = New-Object Collections.Stack
        if ($null -ne $Root) { $pending.Push($Root) }
        while ($pending.Count -gt 0) {
            $node = $pending.Pop()
            if ($node -is [Array]) { foreach ($item in $node) { $pending.Push($item) }; continue }
            if ($node -isnot [Management.Automation.PSCustomObject]) { continue }
            if ($node.id -eq $env:AGTERM_SESSION_ID -and (Test-HookField $node 'name')) { return $node }
            foreach ($property in $node.PSObject.Properties) { if ($null -ne $property.Value) { $pending.Push($property.Value) } }
        }
        return $null
    }
    $node = Find-Node (Read-Ctl @('tree'))
    if ($node) { return $node }
    $list = Read-Ctl @('window', 'list')
    foreach ($window in @(if ($list) { $list.result.windows })) {
        $node = Find-Node (Read-Ctl @('tree', '--window', [string] $window.id))
        if ($node) { return $node }
    }
    return $null
}

# Get-OneLine is `$Text` as one line agterm accepts: control characters and line breaks become spaces, runs of space
# collapse, and past `$Limit` characters it is cut, never inside a surrogate pair, and ends in an ellipsis.
function Get-OneLine([string] $Text, [int] $Limit) {
    $line = ($Text -replace '[\p{Cc}\u2028\u2029]', ' ' -replace '\s+', ' ').Trim()
    if ($line.Length -le $Limit) { return $line }
    $cut = if ([char]::IsHighSurrogate($line[$Limit - 1])) { $Limit - 1 } else { $Limit }
    return $line.Substring(0, $cut).TrimEnd() + [char] 0x2026
}

# Get-TextArguments ends agtermctl's options and passes `$Text` as one argument. Windows PowerShell hands a native
# program its arguments unescaped, so a quote inside the text would split it: escaped here as CommandLineToArgvW reads it,
# together with the backslashes before it or before the quote PowerShell adds around text with a space.
function Get-TextArguments([string] $Text) {
    $legacy = -not (Get-Variable PSNativeCommandArgumentPassing -ValueOnly -ErrorAction SilentlyContinue) -or
        $PSNativeCommandArgumentPassing -eq 'Legacy'
    if ($legacy) {
        $Text = $Text -replace '(\\*)"', '$1$1\"'
        if ($Text -match '\s') { $Text = $Text -replace '(\\+)$', '$1$1' }
    }
    return , @('--', $Text)
}

# Test-HookField is whether the payload has the field at all, null included.
function Test-HookField($Payload, [string] $Name) {
    return $null -ne $Payload -and ($Payload.PSObject.Properties.Name -contains $Name)
}

# Test-SpawnedByAgent is whether a second agent sits above this hook's own. A worker started from inside a session
# (`claude -p` from a tool call, a Codex reviewer) inherits the spawner's AGTERM_* variables, so its hooks would repaint
# the spawner's row. As on a Mac the answer comes from process ancestry, walked up to agterm.exe: one agent means the
# pane's own, a second means a worker, which stays silent. A consecutive run of one name counts once. An unreadable
# ancestry answers no, since a false silence has no symptom.
function Test-SpawnedByAgent {
    # the agents the macOS adapters count, the same list as the shell integration's AGTERM_AGENT_RE
    $agents = @('claude', 'codex', 'agy', 'copilot', 'kimi', 'opencode', 'pi', 'gemini', 'cursor-agent', 'aider', 'crush', 'goose', 'grok')
    function Get-AgentName($Process) {
        $name = [IO.Path]::GetFileNameWithoutExtension([string] $Process.Name).ToLowerInvariant()
        if ($agents -contains $name) { return $name }
        # node- and bun-hosted CLIs: npm's shim runs `node ...\@anthropic-ai\claude-code\cli.js`, so the package folder
        # names the agent where a Mac's argv[1] would
        if (@('node', 'bun', 'deno', 'python', 'python3') -contains $name -and $Process.CommandLine) {
            if ($Process.CommandLine -match '[\\/]@anthropic-ai[\\/]claude-code[\\/]') { return 'claude' }
            if ($Process.CommandLine -match '[\\/]@openai[\\/]codex[\\/]') { return 'codex' }
            if ($Process.CommandLine -match '[\\/]@github[\\/]copilot[\\/]') { return 'copilot' }
            if ($Process.CommandLine -match '^("[^"]*"|\S+)\s+"?([^"\s]+)') {
                $hosted = [IO.Path]::GetFileNameWithoutExtension($Matches[2]).ToLowerInvariant()
                if ($agents -contains $hosted) { return $hosted }
            }
        }
        return $null
    }
    try {
        Import-Module "$PSHOME\Modules\CimCmdlets\CimCmdlets.psd1"
        $table = @{}
        foreach ($process in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine -ErrorAction Stop) {
            $table[[int] $process.ProcessId] = $process
        }
        $count = 0
        $previous = $null
        $id = [int] $table[[int] $PID].ParentProcessId
        for ($step = 0; $step -lt 12 -and $table.ContainsKey($id); $step++) {
            $process = $table[$id]
            $name = Get-AgentName $process
            if ($name) {
                if ($name -ne $previous) { $count++ }
                $previous = $name
            } else { $previous = $null }
            if ($count -gt 1) { return $true }
            if ([IO.Path]::GetFileNameWithoutExtension([string] $process.Name) -eq 'agterm') { break }
            $id = [int] $process.ParentProcessId
        }
    } catch { }
    return $false
}
