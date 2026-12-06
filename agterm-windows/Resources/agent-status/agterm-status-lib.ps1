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

# Get-AgtermScreen is the pane's visible text, $null once the session or the app is gone.
function Get-AgtermScreen([string[]] $Target = (Get-AgtermTarget)) {
    try {
        $text = & $AgtermCtl session text @Target 2> $null
        if ($LASTEXITCODE -ne 0) { return $null }
        return (@($text) -join "`n")
    } catch { return $null }
}

# Read-HookPayload is the hook's JSON on stdin, read only when stdin is not a console and for at most two seconds,
# so an inherited open pipe never holds the agent; $null when absent or unparseable.
function Read-HookPayload {
    try {
        if (-not [Console]::IsInputRedirected) { return $null }
        $read = [Console]::In.ReadToEndAsync()
        if (-not $read.Wait(2000) -or -not $read.Result) { return $null }
        return ConvertFrom-Json $read.Result
    } catch { return $null }
}

# Test-HookField is whether the payload has the field at all, null included.
function Test-HookField($Payload, [string] $Name) {
    return $null -ne $Payload -and ($Payload.PSObject.Properties.Name -contains $Name)
}

# Test-SpawnedByAgent is whether a second agent sits above this hook's own. A worker started from inside a session
# (`claude -p` from a tool call, a Codex reviewer) inherits the spawner's AGTERM_* variables, so its hooks would repaint
# the spawner's row. As on a Mac the answer comes from process ancestry, walked up to agterm-win: one agent means the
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
            if ([IO.Path]::GetFileNameWithoutExtension([string] $process.Name) -eq 'agterm-win') { break }
            $id = [int] $process.ParentProcessId
        }
    } catch { }
    return $false
}
