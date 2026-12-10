#!/usr/bin/env pwsh
# box-up.ps1 (agterm for Windows): bring the container up, name it in remotes.conf as a docker exec remote,
# install agterm-server in it, and open its remote window with a session.
# native commands are checked by exit code: under Stop, Windows PowerShell turns their redirected stderr into an error

$here = $PSScriptRoot
$box = if ($env:AGT_BOX) { $env:AGT_BOX } else { 'agterm-box' }
$port = if ($env:AGT_BOX_SSH_PORT) { $env:AGT_BOX_SSH_PORT } else { '2222' }
$work = if ($env:AGT_BOX_WORK) { $env:AGT_BOX_WORK } else { Join-Path $here 'work' }
$agtermctl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }

New-Item -ItemType Directory -Force $work -ErrorAction Stop | Out-Null
$env:AGT_BOX = $box; $env:AGT_BOX_SSH_PORT = $port; $env:AGT_BOX_WORK = $work
docker compose -f (Join-Path $here 'compose.yaml') -p $box up -d --build
if ($LASTEXITCODE) { throw "docker compose up exited $LASTEXITCODE" }

# agterm-server's installer needs the lingering user's systemd manager, which comes up a few seconds after the container
$tries = 0
while ($true) {
    docker exec $box test -S /run/user/2000/systemd/private 2>$null
    if ($LASTEXITCODE -eq 0) { break }
    if (++$tries -ge 60) { throw "$box's systemd user manager did not come up in 60 s" }
    Start-Sleep 1
}

# a pane's attach runs in a ConPTY and needs docker exec -t; every other remote call runs on pipes, where -t fails
$tty = Join-Path $here 'docker-tty.exe'
if (-not (Test-Path $tty)) {
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $csc /nologo "/out:$tty" (Join-Path $here 'docker-tty.cs')
    if ($LASTEXITCODE) { throw "csc docker-tty.cs exited $LASTEXITCODE" }
}

# docker exec starts no login session, so the line passes the XDG_RUNTIME_DIR that ssh gets from PAM
$config = if ($env:AGTERM_STATE_DIR) { Join-Path $env:AGTERM_STATE_DIR 'config' } else { Join-Path $HOME '.config\agterm' }
$file = Join-Path $config 'remotes.conf'
# a TOML literal string keeps the path's backslashes as written
$line = "`n[remote.$box]`ncmd = '`"$tty`" exec -i -u agterm -w /home/agterm -e XDG_RUNTIME_DIR=/run/user/2000 $box'"
$lines = @(if (Test-Path $file) { Get-Content $file })
if (-not ($lines | Where-Object { $_ -match "^\s*\[\s*remote\.['`"]?$([regex]::Escape($box))['`"]?\s*\]" })) {
    New-Item -ItemType Directory -Force $config -ErrorAction Stop | Out-Null
    Add-Content $file $line -Encoding ascii -ErrorAction Stop
}

# server install reinstalls even the same version, restarting the server under an open window: install only when none answers
docker exec -u agterm -e XDG_RUNTIME_DIR=/run/user/2000 $box /home/agterm/.local/bin/agtermctl version 2>$null | Out-Null
if ($LASTEXITCODE) {
    # 0 installed, 3 installed with incomplete agent hooks
    & $agtermctl server install $box --if-different replace
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 3) { throw "agtermctl server install exited $LASTEXITCODE" }
}

$window = & $agtermctl window remote open $box
if ($LASTEXITCODE) { throw "agtermctl window remote open exited $LASTEXITCODE" }
# the window answers tree once its server connects
$tries = 0
while ($true) {
    $json = & $agtermctl tree --window $window --json 2>$null | Out-String
    if ($LASTEXITCODE -eq 0) { break }
    if (++$tries -ge 30) { throw "the $box window did not connect in 30 s" }
    Start-Sleep 1
}
# a fresh server has an empty workspace: give it a session so the window opens on a shell
$tree = ($json | ConvertFrom-Json).result.tree
if (-not @($tree.workspaces | ForEach-Object { $_.sessions }).Count) {
    # a server that just started has no workspace yet for a moment
    $tries = 0
    while ($true) {
        & $agtermctl session new --window $window --name $box --cwd /home/agterm/work 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { break }
        if (++$tries -ge 15) { throw "could not create a session in the $box window" }
        Start-Sleep 1
    }
}
$window
