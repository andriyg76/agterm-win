# Antigravity CLI (agy) per-pane session resume for Windows PowerShell 5.1: dot-source from $PROFILE. Port of agy-resume.zsh.

# Runs the real agy unchanged, then clears the pane's sticky restore pin when an interactive run returns to the
# prompt, so a closed session is not relaunched on the next restart.
function agy {
    $real = Get-Command -Name agy -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $real) {
        Write-Error 'agy: no agy program on PATH'
        return
    }
    & $real.Source @args
    $rc = $LASTEXITCODE

    $inAgterm = $env:AGTERM_SESSION_ID -and $env:AGTERM_PANE_ID -and $env:AGTERM_SOCKET
    $underClaude = $env:CLAUDECODE -or $env:CLAUDE_CODE_SESSION_ID
    $interactive = $inAgterm -and -not $underClaude -and $rc -ne 129 -and $rc -ne 143
    if ($interactive) {
        $headless = @('-p', '--print', '--prompt', '-h', '--help', '--version', 'agent', 'agents', 'changelog', 'help',
            'install', 'mcp', 'mic-serve', 'models', 'plugin', 'plugins', 'remote-control', 'update')
        foreach ($arg in $args) {
            $text = [string] $arg
            if ($text -ceq '--') { break }
            if ($headless -ccontains $text -or $text -clike '--print=*' -or $text -clike '--prompt=*') {
                $interactive = $false
                break
            }
        }
    }
    if ($interactive) {
        $AgtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
        if (Get-Command -Name $AgtermCtl -ErrorAction SilentlyContinue) {
            try {
                & $AgtermCtl session restore --clear --target $env:AGTERM_SESSION_ID --pane-id $env:AGTERM_PANE_ID `
                    --socket $env:AGTERM_SOCKET *> $null
            } catch { $null = $_ }
        }
    }
    Set-Variable -Name LASTEXITCODE -Value $rc -Scope Global
}
