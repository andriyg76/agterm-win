# agterm-shell-integration.ps1 - shell/integration.sh's twin for Windows PowerShell 5.1 and PowerShell 7: the session's
# agent status is `active` while a coding agent runs as the command line, and `idle` at the next prompt. The profile
# block agterm-win's installer adds dot-sources it; it does nothing outside agterm, without PSReadLine, or a second time.
# ASCII only, as agterm-status-lib.ps1.
#
# Which command lines count is a regex, as for bash, matched ignoring case; set it before this runs:
#   $env:AGTERM_AGENT_RE = '^(gemini|cursor-agent|my-agent)(\s|$)'
#
# The line is read by wrapping PSReadLine's PSConsoleHostReadLine: an AddToHistoryHandler never sees a repeat of the
# previous line, which HistoryNoDuplicates drops first.
if (-not $env:AGTERM_SESSION_ID -or $global:__agtermAgentStatus -or -not (Test-Path Function:\PSConsoleHostReadLine)) { return }

$__agtermPattern = '^(gemini|cursor-agent|aider|crush|goose)(\s|$)'
# bash's override reads the same here once its POSIX class is .NET's
if ($env:AGTERM_AGENT_RE) { $__agtermPattern = $env:AGTERM_AGENT_RE.Replace('[[:space:]]', '\s') }
$global:__agtermAgentStatus = @{
    Adapter = Join-Path $PSScriptRoot 'agterm-agent-status.ps1'
    Pattern = $__agtermPattern
    ReadLine = $function:PSConsoleHostReadLine
    Active = $false
}
Remove-Variable __agtermPattern

# synchronous, as integration.sh runs its adapter; the user's $LASTEXITCODE survives it
function global:__agtermShellStatus {
    $code = $global:LASTEXITCODE
    try {
        & powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $global:__agtermAgentStatus.Adapter @args > $null 2> $null
    } catch { }
    $global:LASTEXITCODE = $code
}

# runs once the prompt is drawn, so the idle lands at the next prompt whatever prompt function a theme set
function global:PSConsoleHostReadLine {
    $state = $global:__agtermAgentStatus
    if ($state.Active) {
        $state.Active = $false
        __agtermShellStatus 'idle'
    }
    $line = & $state.ReadLine
    $matched = $false
    try { $matched = "$line".TrimStart() -match $state.Pattern } catch { }
    if ($matched) {
        $state.Active = $true
        __agtermShellStatus 'active' '--blink'
    }
    $line
}
