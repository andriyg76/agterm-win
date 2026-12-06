# session.lead (#128): a Live pane attaches with explicit leadership and leads; another client that claims its daemon
# covers it and refuses what acts on its terminal; session lead takes the lead back. Dot-sourced by shell-cases.ps1.

$shellPreparations["session-lead"] = {
    param($state)
    Set-Content (Join-Path $state "native.json") '{"general": {"restoreMode": "live"}}'
}

$shellCases["session-lead"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $Shell | Add-Member -Force -NotePropertyName ZmxEndpoint -NotePropertyValue (Invoke-Ctl $state @("zmx", "list")).result.zmx.endpoint
    $failures = @()
    $lead = { ((Get-Node $state $id).surfaces | ? { $_.kind -eq "left" }).lead }

    Note "a Live pane leads its daemon"
    if (-not (Wait-Until { (& $lead) -eq "leader" } 15)) { return @("the pane never reported the lead: $(Get-Node $state $id | ConvertTo-Json -Compress -Depth 4)") }

    Note "another client that claims the daemon covers the pane"
    # zmx tree names daemons portably for agterm-ssh.exe to map back; a local attach takes the local name
    $daemon = ((Invoke-Ctl $state @("zmx", "list")).result.zmx.entries | ? { $_.sessionID -eq $id -and $_.pane -eq "left" } | Select-Object -First 1).daemon
    if (-not $daemon) { return @("zmx list shows no daemon for the session's left pane") }
    $endpoint = $Shell.ZmxEndpoint
    $env:ZMX_DIR = $endpoint.socketDirectory
    $env:ZMX_MANAGED = "lead128" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $env:ZMX_MANAGED_CLAIM = "1"
    try {
        $otherErr = Join-Path $state "lead-client.err"
        $other = Start-Process $endpoint.executable -ArgumentList "attach", $daemon -WindowStyle Minimized -PassThru -RedirectStandardError $otherErr
    } finally { Remove-Item Env:ZMX_DIR, Env:ZMX_MANAGED, Env:ZMX_MANAGED_CLAIM }
    $Shell | Add-Member -Force -NotePropertyName LeadClient -NotePropertyValue $other
    if (-not (Wait-Until { (& $lead) -eq "follower" } 15)) {
        $client = if ($other.HasExited) { "exited $($other.ExitCode)" } else { "running" }
        $failures += "the pane reads lead '$(& $lead)' after another client claimed $daemon (client $client, stderr: $((Get-Content $otherErr -Raw -ErrorAction SilentlyContinue)))"
    }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "lead-cover"
    $typed = Invoke-Ctl $state @("session", "type", "dir", "--target", $id)
    if ($typed.error -ne "pane is covered while another host leads it; take the lead first (session lead)") {
        $failures += "typing into the covered pane replied $($typed | ConvertTo-Json -Compress)"
    }

    Note "session lead takes it back"
    $taken = Invoke-Ctl $state @("session", "lead", "--target", $id)
    if (-not $taken.ok) { $failures += "session lead replied $($taken | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { (& $lead) -eq "leader" } 15)) {
        $screen = (Invoke-Ctl $state @("session", "text", "--target", $id, "--pane", "left", "--lines", "8")).result.text
        $entry = (Invoke-Ctl $state @("zmx", "list")).result.zmx.entries | ? { $_.daemon -eq $daemon } | Select-Object -First 1
        $failures += "the pane reads lead '$(& $lead)' after session lead (daemon clients $($entry.clients); screen: $screen)"
    }
    $typed = Invoke-Ctl $state @("session", "type", "--target", $id, "echo lead-128`r")
    if (-not $typed.ok) { $failures += "typing after the lead came back replied $($typed | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "lead-taken"
    $split = Invoke-Ctl $state @("session", "lead", "--pane", "right", "--target", $id)
    if ($split.error -ne "session has no split pane") { $failures += "session lead --pane right replied $($split | ConvertTo-Json -Compress)" }
    $failures
}

# the daemons outlive the window in Live mode, so the case ends the client and the daemons it started
$shellTeardowns["session-lead"] = {
    param($Shell)
    if ($Shell.LeadClient -and -not $Shell.LeadClient.HasExited) { Stop-Process -Id $Shell.LeadClient.Id -Force -ErrorAction SilentlyContinue }
    $endpoint = $Shell.ZmxEndpoint
    if (-not $endpoint) { return }
    $ErrorActionPreference = "Continue"
    $env:ZMX_DIR = $endpoint.socketDirectory
    try {
        foreach ($line in @(& $endpoint.executable list 2>$null)) {
            if ($line -match '^name=([^\t]+)') { & $endpoint.executable kill $Matches[1] --force 2>&1 | Out-Null }
        }
    } finally { Remove-Item Env:ZMX_DIR }
}
