# Claude Code AskUserQuestion adapter agterm-win installs, agterm-claude-question.sh's Windows twin. It hands the hook
# payload to `agtermctl agent-question`, whose stdout is the hook's decision; no output leaves the question to Claude.
try {
    if (-not $env:AGTERM_SESSION_ID -or -not $env:AGTERM_PANE_ID) { exit 0 }
    # a question is held only for a paired phone, so without agterm's phone marker the hook does no other work;
    # agtermctl parses the file before it reads the transcript
    $keys = Join-Path $env:USERPROFILE ".ssh\authorized_keys"
    if (-not (Test-Path -LiteralPath $keys -PathType Leaf)) { exit 0 }
    if (-not ([IO.File]::ReadAllText($keys)).Contains('agterm-phone:')) { exit 0 }
    . "$PSScriptRoot\agterm-status-lib.ps1"
    if (Test-SpawnedByAgent) { exit 0 }

    $tool = (Get-Command $AgtermCtl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $tool) { exit 0 }
    $info = New-Object Diagnostics.ProcessStartInfo $tool
    $info.Arguments = 'agent-question'
    if ($env:AGTERM_SOCKET) { $info.Arguments += ' --socket "' + $env:AGTERM_SOCKET + '"' }
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    $errors = $process.StandardError.ReadToEndAsync()
    # the payload's bytes as Claude wrote them: a PowerShell pipe would re-encode a non-ASCII question
    if ([Console]::IsInputRedirected) { [Console]::OpenStandardInput().CopyTo($process.StandardInput.BaseStream) }
    $process.StandardInput.Close()
    $output = New-Object IO.MemoryStream
    $process.StandardOutput.BaseStream.CopyTo($output)
    $process.WaitForExit()
    $null = $errors.Result
    $stdout = [Console]::OpenStandardOutput()
    $output.WriteTo($stdout)
    $stdout.Flush()
} catch { }
exit 0
