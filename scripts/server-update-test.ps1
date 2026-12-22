# server-update-test.ps1 checks `agterm-server update` (#609) on Windows end to end, in a test home that leaves the
# user's own install alone:
#   1. build agterm-server from this checkout stamped as -From (unless -Server names one already built);
#   2. install the released -From server into the test home and start a live session, typing a marker into it;
#   3. swap the stamped build in for the installed agterm-server.exe and start it again (the zmx daemons stay);
#   4. `update --check` reports the newer release; `update` run from another folder refuses;
#   5. `update` installs the latest release; the server answers with it, the session's zmx keeps its pid and the marker.
# Every step's output and the installer's state\agterm-server-update.log go to -Results. Exit 0 when every check passes.
#   pwsh -File scripts\server-update-test.ps1 -Results C:\temp\update-test
param(
    [Parameter(Mandatory)][string]$Results,
    [string]$From = "0.47.1",
    [string]$Server = "",
    [string]$TestHome = "$env:USERPROFILE\agterm-server-update-test"
)
$ErrorActionPreference = "Continue"
$repo = Split-Path $PSScriptRoot -Parent
New-Item -ItemType Directory -Force $Results | Out-Null
Start-Transcript -Path (Join-Path $Results "server-update-test.log") -Force | Out-Null
$failures = 0
function Check([bool]$ok, [string]$what) {
    if ($ok) { "PASS $what" } else { "FAIL $what"; $script:failures++ }
}
function StopTestProcesses {
    Get-CimInstance Win32_Process | ? { $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$TestHome\", [StringComparison]::OrdinalIgnoreCase) } |
        % { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
function TestZmx { @(Get-Process zmx -ErrorAction SilentlyContinue | ? { $_.Path -like "$TestHome\*" } | % Id | Sort-Object) }

"== 1. stamped build ($From-agw)"
if (-not $Server) {
    $version = "$repo\agtermCore\Sources\AgtermServerKit\ServerVersion.swift"
    $original = Get-Content $version -Raw
    try {
        Set-Content $version ($original -replace 'current = "0\.0\.0"', "current = `"$From-agw`"") -NoNewline
        Push-Location "$repo\agtermCore"
        swift build --product agterm-server 2>&1 | Select-String "error:|Build complete" | Select-Object -Last 5 | Out-Host
        Pop-Location
    } finally {
        Set-Content $version $original -NoNewline
    }
    $Server = Join-Path $Results "agterm-server-stamped.exe"
    Copy-Item "$repo\agtermCore\.build\debug\agterm-server.exe" $Server -Force
}
$stamped = (& $Server --version 2>&1 | Out-String).Trim()
Check ($stamped -eq "$From-agw") "the stamped build reports $From-agw (got $stamped)"

"== 2. install $From into $TestHome"
StopTestProcesses
if (Test-Path $TestHome) { Remove-Item $TestHome -Recurse -Force }
$new = "$TestHome\.local\lib\agterm-server.new"
New-Item -ItemType Directory -Force $new | Out-Null
$zip = Join-Path $Results "agterm-server-$From.zip"
curl.exe -fsSL -o $zip "https://github.com/andriyg76/agterm-win/releases/download/v$From/agterm-server-$From-agw-windows-x86_64.zip"
Expand-Archive -LiteralPath $zip -DestinationPath $new -Force
$env:AGTERM_SERVER_HOME = $TestHome
& "$new\agterm-server.exe" install 2>&1 | Select-Object -Last 3 | Out-Host
Check ($LASTEXITCODE -eq 0) "agterm-server $From installs into the test home"
$lib = "$TestHome\.local\lib\agterm-server"
$state = "$TestHome\.local\state\agterm-win"
$ctl = "$lib\agtermctl.exe"
$env:AGTERM_STATE_DIR = $state
$session = (& $ctl session new --name update-test --json 2>&1 | ConvertFrom-Json).result.id
function HasMarker { foreach ($i in 1..30) { if ((& $ctl session text --target $session 2>&1 | Out-String) -match "(?m)^before-update") { return $true }; Start-Sleep -Milliseconds 500 }; $false }
Start-Sleep 3
& $ctl session type --target $session "echo before-update`r" 2>&1 | Out-Null
Check (HasMarker) "the session shows the marker it was typed"
$zmxBefore = TestZmx
"session $session, zmx $($zmxBefore -join ',')"
Check ($zmxBefore.Count -gt 0) "the live session runs under zmx"

"== 3. stamped build in place of the installed server"
Get-CimInstance Win32_Process | ? { $_.ExecutablePath -eq "$lib\agterm-server.exe" } | % { Stop-Process -Id $_.ProcessId -Force }
Start-Sleep 2
Copy-Item $Server "$lib\agterm-server.exe" -Force
# started as the installer starts it (ServerWindowsInstall.serveArguments), detached
Start-Process -FilePath "$lib\agterm-server.exe" -ArgumentList "serve", "--state-dir", "`"$state`"" -WindowStyle Hidden
foreach ($i in 1..30) { if ((& $ctl version 2>&1 | Out-String) -match "server: ") { break }; Start-Sleep -Milliseconds 500 }
$answer = (& $ctl version 2>&1 | Out-String)
$answer
Check ($answer -match "server: $([regex]::Escape("$From-agw"))") "the stamped server runs and answers $From-agw"

"== 4. check, and a run from another folder"
$check = (& "$lib\agterm-server.exe" update --check 2>&1 | Out-String).Trim(); $checkExit = $LASTEXITCODE
$check
Check ($checkExit -eq 0 -and $check -match "is available") "update --check reports a newer release"
$elsewhere = (& $Server update 2>&1 | Out-String).Trim(); $elsewhereExit = $LASTEXITCODE
$elsewhere
Check ($elsewhereExit -eq 1 -and $elsewhere -match "update the installed copy") "update run from another folder refuses"

"== 5. update"
& "$lib\agterm-server.exe" update 2>&1 | Out-Host
Check ($LASTEXITCODE -eq 0) "update starts the install"
$deadline = (Get-Date).AddSeconds(120)
do { Start-Sleep 3; $installed = (& "$lib\agterm-server.exe" --version 2>&1 | Out-String).Trim() } while ($installed -eq "$From-agw" -and (Get-Date) -lt $deadline)
Check ($installed -ne "$From-agw" -and $installed -match '^\d+\.\d+\.\d+-agw$') "the installed server is now $installed"
Start-Sleep 5
$answer = (& $ctl version 2>&1 | Out-String)
$answer
Check ($answer -match [regex]::Escape($installed)) "the running server answers $installed"
$zmxAfter = TestZmx
"zmx after: $($zmxAfter -join ',')"
Check (($zmxBefore -join ',') -eq ($zmxAfter -join ',')) "the session's zmx keeps its pid"
Check (HasMarker) "the session keeps its text"
"== leftovers in lib"; Get-ChildItem "$TestHome\.local\lib" | % Name

Copy-Item "$state\agterm-server-update.log" $Results -ErrorAction SilentlyContinue
Check (Test-Path (Join-Path $Results "agterm-server-update.log")) "the installer's log is kept as agterm-server-update.log"
"== agterm-server-update.log"; Get-Content "$state\agterm-server-update.log" -ErrorAction SilentlyContinue | Out-Host
StopTestProcesses
"== $failures failed"
Stop-Transcript | Out-Null
exit ([int]($failures -gt 0))
