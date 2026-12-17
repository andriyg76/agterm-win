# box-up.ps1 (agterm for Windows): bring up a Windows container with agterm-server for Windows, name it in remotes.conf
# as a cmd record through its agterm-sh.exe, and open its remote window with a session.
# native commands are checked by exit code: under Stop, Windows PowerShell turns their redirected stderr into an error

$here = $PSScriptRoot
$box = if ($env:AGT_WINBOX) { $env:AGT_WINBOX } else { 'agterm-winbox' }
$work = if ($env:AGT_WINBOX_WORK) { $env:AGT_WINBOX_WORK } else { Join-Path $here 'work' }
$version = if ($env:AGT_WINBOX_VERSION) { $env:AGT_WINBOX_VERSION } else { '0.47.1' }
$agtermctl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
# what docker exec runs as in Server Core, and so whose profile holds the server
$sh = 'C:\Users\ContainerAdministrator\.local\lib\agterm-server\agterm-sh.exe'

New-Item -ItemType Directory -Force $work -ErrorAction Stop | Out-Null
$state = docker inspect -f '{{.State.Running}}' $box 2>$null
if ($LASTEXITCODE) {
    docker build -t $box --build-arg VERSION=$version $here
    if ($LASTEXITCODE) { throw "docker build exited $LASTEXITCODE" }
    docker run -d --name $box --hostname $box --restart unless-stopped -v "${work}:C:\work" $box | Out-Null
    if ($LASTEXITCODE) { throw "docker run exited $LASTEXITCODE" }
} elseif ($state -ne 'true') {
    docker start $box | Out-Null
    if ($LASTEXITCODE) { throw "docker start exited $LASTEXITCODE" }
}

# the first run installs the unpacked server; a restarted container has it installed but not running
docker exec $box cmd /c "if exist %USERPROFILE%\.local\lib\agterm-server\agterm-server.exe (exit 0) else (exit 1)"
if ($LASTEXITCODE) {
    # 0 installed, 3 installed with incomplete agent hooks
    # docker exec into a Windows container finds no program by a relative path, whatever -w says
    docker exec $box C:\Users\ContainerAdministrator\.local\lib\agterm-server.new\agterm-server.exe install
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 3) { throw "agterm-server install exited $LASTEXITCODE" }
} else {
    docker exec $box C:\Users\ContainerAdministrator\.local\lib\agterm-server\agterm-server.exe start
    if ($LASTEXITCODE) { throw "agterm-server start exited $LASTEXITCODE" }
}

$config = if ($env:AGTERM_STATE_DIR) { Join-Path $env:AGTERM_STATE_DIR 'config' } else { Join-Path $HOME '.config\agterm' }
$file = Join-Path $config 'remotes.conf'
$line = "`n[remote.$box]`ncmd = 'docker exec -i {tty} $box `"$sh`" -c {cmd}'"
$lines = @(if (Test-Path $file) { Get-Content $file })
if (-not ($lines | Where-Object { $_ -match "^\s*\[\s*remote\.['`"]?$([regex]::Escape($box))['`"]?\s*\]" })) {
    New-Item -ItemType Directory -Force $config -ErrorAction Stop | Out-Null
    Add-Content $file $line -Encoding ascii -ErrorAction Stop
}

$window = & $agtermctl window remote open $box
if ($LASTEXITCODE) { throw "agtermctl window remote open exited $LASTEXITCODE" }
$tries = 0
while ($true) {
    $json = & $agtermctl tree --window $window --json 2>$null | Out-String
    if ($LASTEXITCODE -eq 0) { break }
    if (++$tries -ge 30) { throw "the $box window did not connect in 30 s" }
    Start-Sleep 1
}
$tree = ($json | ConvertFrom-Json).result.tree
if (-not @($tree.workspaces | ForEach-Object { $_.sessions }).Count) {
    $tries = 0
    while ($true) {
        & $agtermctl session new --window $window --name $box --cwd 'C:\work' 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { break }
        if (++$tries -ge 15) { throw "could not create a session in the $box window" }
        Start-Sleep 1
    }
}
$window
