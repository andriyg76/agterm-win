# Antigravity CLI (agy) SessionStart hook for Windows PowerShell 5.1, agy-pin-resume.sh's twin: pin this agterm pane's
# restore line to `agy --conversation <conversationId>` so restarting agterm reopens the pane's own conversation.

# agy parses the hook's stdout as JSON, so the reply goes out before anything can exit.
[Console]::Out.WriteLine('{}')

# Is the agy that fired this hook a headless run? Its nearest non-shell ancestors are read from Win32_Process, whose
# CommandLine keeps quoting, so a path with spaces still ends in agy.exe after a whitespace split.
function Test-HeadlessAgy {
    $shells = @('cmd.exe', 'powershell.exe', 'pwsh.exe', 'bash.exe', 'sh.exe', 'conhost.exe')
    $id = $PID
    for ($i = 0; $i -lt 6; $i++) {
        $self = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$id" -ErrorAction SilentlyContinue
        if (-not $self -or $self.ParentProcessId -le 0) { return $false }
        $id = $self.ParentProcessId
        $parent = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$id" -ErrorAction SilentlyContinue
        if (-not $parent) { return $false }
        if ($shells -contains $parent.Name -or -not $parent.CommandLine) { continue }
        $foundAgy = $false
        foreach ($token in ($parent.CommandLine -split '\s+')) {
            if (-not $foundAgy) {
                $name = $token.Trim('"')
                if ($name -eq 'agy' -or $name -eq 'agy.exe' -or $name -like '*\agy.exe' -or $name -like '*/agy.exe' -or
                    $name -like '*\agy' -or $name -like '*/agy') {
                    $foundAgy = $true
                }
            } elseif (@('-p', '--print', '--prompt') -ccontains $token -or $token -clike '--print=*' -or $token -clike '--prompt=*') {
                return $true
            }
        }
        if ($foundAgy) { return $false }
    }
    return $false
}

try {
    $payload = $null
    if ([Console]::IsInputRedirected) {
        $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding($false)))
        $read = $reader.ReadToEndAsync()
        if ($read.Wait(2000) -and $read.Result) { $payload = ConvertFrom-Json $read.Result }
    }
    if (-not ($env:AGTERM_SESSION_ID -and $env:AGTERM_PANE_ID -and $env:AGTERM_SOCKET)) { exit 0 }
    # An agy worker spawned inside a Claude Code session shares the pane with its parent, whose pin this is.
    if ($env:CLAUDECODE -or $env:CLAUDE_CODE_SESSION_ID) { exit 0 }
    if (Test-HeadlessAgy) { exit 0 }
    if (-not $payload) { exit 0 }

    # The id lands in shell code (the pinned restore line), so anything outside a strict character set is rejected.
    $conversationId = [string] $payload.conversationId
    if ($conversationId -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_-]*$') { exit 0 }

    $AgtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
    $ErrorActionPreference = 'Continue'
    $reply = @(& $AgtermCtl session restore "agy --conversation $conversationId" --target $env:AGTERM_SESSION_ID `
        --pane-id $env:AGTERM_PANE_ID --socket $env:AGTERM_SOCKET 2>&1 | ForEach-Object -Process { "$_" })
    if ($LASTEXITCODE -ne 0) {
        [Console]::Error.WriteLine("agy-pin-resume: agterm did not pin this pane's restore line, so a restart will not resume it: $($reply -join ' ')")
    }
} catch { $null = $_ }
exit 0
