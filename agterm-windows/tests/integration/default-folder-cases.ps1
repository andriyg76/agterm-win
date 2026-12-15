# Default folder (#480): a workspace's folder, and the root's for top-level sessions, is where a new session starts unless
# it names its own. The local case runs on any runner; the server one runs against a local agterm-server in hosted CI
# and its docker- twin in the gate. Dot-sourced by shell-cases.ps1 after server-twin-cases.ps1, whose helpers it uses.

function Get-WorkspaceNode([string]$State, [string]$Id, [string]$Window = "") {
    $arguments = @("tree") + $(if ($Window) { @("--window", $Window) } else { @() })
    (Invoke-Ctl $State $arguments).result.tree.workspaces | ? { $_.id -eq $Id -or ($Id -eq "root" -and $_.root) } | Select-Object -First 1
}

$shellCases["default-folder"] = {
    param($Shell)
    $state = $Shell.State
    $folder = Join-Path $state "df-workspace"
    $top = Join-Path $state "df-root"
    $own = Join-Path $state "df-own"
    $folder, $top, $own | % { New-Item -ItemType Directory -Force -Path $_ | Out-Null }
    $workspace = (Invoke-Ctl $state @("workspace", "new", "df")).result.id
    if (-not $workspace) { return @("workspace new made no workspace") }
    $failures = @()

    Note "refusals"
    $relative = Invoke-Ctl $state @("workspace", "default-dir", "df-workspace", "--target", $workspace)
    if ($relative.ok -or $relative.error -notmatch "absolute") { $failures += "a relative folder replied $($relative | ConvertTo-Json -Compress)" }
    $missing = Invoke-Ctl $state @("workspace", "default-dir", (Join-Path $state "df-missing"), "--target", $workspace)
    if ($missing.ok -or $missing.error -notmatch "does not exist") { $failures += "a missing folder replied $($missing | ConvertTo-Json -Compress)" }
    if ((Get-WorkspaceNode $state $workspace).defaultDir) { $failures += "a refused folder was kept" }

    Note "workspace folder"
    $set = Invoke-Ctl $state @("workspace", "default-dir", $folder, "--target", $workspace)
    if (-not $set.ok) { return $failures + "workspace default-dir replied $($set | ConvertTo-Json -Compress)" }
    if ((Get-WorkspaceNode $state $workspace).defaultDir -ne (ConvertTo-WirePath $folder)) { $failures += "tree reads defaultDir '$((Get-WorkspaceNode $state $workspace).defaultDir)'" }
    $inside = New-PowerShellSession $state @("--workspace", $workspace)
    if ((Wait-Prompt $state $inside) -ne (ConvertTo-WirePath $folder)) { $failures += "a session in the workspace started in '$((Get-Node $state $inside).cwd)', not $folder" }
    $named = New-PowerShellSession $state @("--workspace", $workspace, "--cwd", $own)
    if ((Wait-Prompt $state $named) -ne (ConvertTo-WirePath $own)) { $failures += "--cwd lost to the workspace folder: '$((Get-Node $state $named).cwd)'" }

    Note "window folder"
    $root = Invoke-Ctl $state @("workspace", "default-dir", $top, "--target", "root")
    if (-not $root.ok) { $failures += "workspace default-dir --target root replied $($root | ConvertTo-Json -Compress)" }
    elseif ((Get-WorkspaceNode $state "root").defaultDir -ne (ConvertTo-WirePath $top)) { $failures += "the root reads defaultDir '$((Get-WorkspaceNode $state "root").defaultDir)'" }
    else {
        $topLevel = New-PowerShellSession $state @("--workspace", "root")
        if ((Wait-Prompt $state $topLevel) -ne (ConvertTo-WirePath $top)) { $failures += "a top-level session started in '$((Get-Node $state $topLevel).cwd)', not $top" }
    }

    Note "clear"
    $cleared = Invoke-Ctl $state @("workspace", "default-dir", "--clear", "--target", $workspace)
    if (-not $cleared.ok) { $failures += "workspace default-dir --clear replied $($cleared | ConvertTo-Json -Compress)" }
    if ((Get-WorkspaceNode $state $workspace).defaultDir) { $failures += "the cleared workspace still reads defaultDir" }
    $after = New-PowerShellSession $state @("--workspace", $workspace)
    $cwd = Wait-Prompt $state $after
    if (-not $cwd) { $failures += "the session after clear never reported its folder" }
    elseif ($cwd -eq (ConvertTo-WirePath $folder)) { $failures += "a session still started in the cleared folder" }
    Save-Snapshot $Shell "default-folder" (Get-ShellWindow $Shell)
    $failures
}

# Invoke-ServerDefaultFolder: a server window keeps the folder in its saved view state and a new session there starts in
# it, which the server's shell shows in its prompt
function Invoke-ServerDefaultFolder($Shell, $Backend, [string]$Folder, [string]$PromptPattern) {
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $remote = Get-RemoteWindow $state $Backend.Name
    $workspace = ((Invoke-Ctl $state @("tree", "--window", $remote.id)).result.tree.workspaces | ? { -not $_.root } | Select-Object -First 1).id
    if (-not $workspace) { return @("the server window has no workspace") }
    $failures = @()

    $set = Invoke-Ctl $state @("workspace", "default-dir", $Folder, "--target", $workspace, "--window", $remote.id)
    if (-not $set.ok) { return @("workspace default-dir on the server window replied $($set | ConvertTo-Json -Compress)") }
    if ((Get-WorkspaceNode $state $workspace $remote.id).defaultDir -ne (ConvertTo-WirePath $Folder)) { $failures += "the server window's tree reads defaultDir '$((Get-WorkspaceNode $state $workspace $remote.id).defaultDir)'" }
    $saved = Join-Path $state "windows\remote-$($remote.id)-view.json"
    # a [UUID: String] encodes as a flat key, value array
    $kept = { try { @((Get-Content $saved -Raw | ConvertFrom-Json).workspaceDirectories) -contains $Folder } catch { $false } }
    if (-not (Wait-Until $kept 10)) {
        $failures += "the window did not save the folder to $saved"
    }

    $created = Invoke-Ctl $state @("session", "new", "--window", $remote.id, "--workspace", $workspace)
    if (-not $created.ok) { return $failures + "session new on the server window replied $($created | ConvertTo-Json -Compress)" }
    $id = $created.result.id
    if (-not (Wait-Until { Get-Node $state $id } 30)) { return $failures + "session $id never showed in the server window" }
    if (-not (Wait-SessionText $state $id $PromptPattern)) {
        $failures += "the server session did not start in $Folder`: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)"
    }

    $cleared = Invoke-Ctl $state @("workspace", "default-dir", "--clear", "--target", $workspace, "--window", $remote.id)
    if (-not $cleared.ok -or (Get-WorkspaceNode $state $workspace $remote.id).defaultDir) { $failures += "clearing the server window's folder replied $($cleared | ConvertTo-Json -Compress)" }
    Save-Snapshot $Shell "server-default-folder" $open.Window
    $failures
}

$shellPreparations["server-default-folder"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-default-folder"] = $localServerLaunch
$shellCaseLimits["server-default-folder"] = 300
$shellTeardowns["server-default-folder"] = { param($Shell) Stop-LocalServer $Shell }
$shellPreparations["docker-server-default-folder"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-server-default-folder"] = 420
$shellTeardowns["docker-server-default-folder"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["server-default-folder"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    Invoke-ServerDefaultFolder $Shell $localServerBackend $env:SystemRoot ([regex]::Escape($env:SystemRoot) + ">")
}
$shellCases["docker-server-default-folder"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    Invoke-ServerDefaultFolder $Shell $dockerServerBackend "/tmp" 'agterm@agterm-remote:/tmp\$'
}
