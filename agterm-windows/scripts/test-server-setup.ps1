# The agterm-server-win installer end to end (#610), on a machine whose own user may receive it: a CI runner, or a VM
# account made for the test. Never run it under someone's real account: it installs and removes agterm-server there.
# usage: scripts\test-server-setup.ps1 -Setup agterm-server-win-VERSION-ARCH-setup.exe [-Log DIR]
# Silent Just me install, then: agterm-server answers, the channel file says "installer", `update --check` refuses and names
# the installer, .local\bin is on the user's Path, Installed apps lists it. Silent uninstall, then: the program folder,
# the logon start and the Path entry are gone, the state folder stays. Exits 1 with every failed check listed.
param(
    [Parameter(Mandatory)][string]$Setup,
    [string]$Log = (Join-Path ([IO.Path]::GetTempPath()) "server-setup-test")
)
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force $Log | Out-Null
$profileDir = $env:USERPROFILE
$lib = Join-Path $profileDir ".local\lib\agterm-server"
$bin = Join-Path $profileDir ".local\bin"
$state = Join-Path $profileDir ".local\state\agterm-win"
$entry = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{250DBF7C-C2BF-4691-A139-E1F977051D06}_is1"
$failures = [Collections.Generic.List[string]]::new()
function Check([bool]$ok, [string]$what) { if ($ok) { "ok: $what" } else { "FAIL: $what"; $failures.Add($what) } }
function UserPath { [Environment]::GetEnvironmentVariable("Path", "User") -split ";" | Where-Object { $_ } | ForEach-Object { $_.TrimEnd("\") } }

if (Test-Path (Join-Path $lib "agterm-server.exe")) { throw "agterm-server is already installed in $lib; run this on a clean account" }

"installing $Setup"
# not Start-Process -Wait: PowerShell 7 waits there for every descendant too, and the setup leaves the server and its icon running
$p = Start-Process -FilePath $Setup -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/SP-", "/CURRENTUSER", "/LOG=`"$Log\install.log`"" -PassThru
$done = $p.WaitForExit(600000)
Check $done "the setup ends within 10 minutes"
Check ($done -and $p.ExitCode -eq 0) "the setup exits 0 (it exited $(if ($done) { $p.ExitCode } else { 'not yet' }))"
$output = Join-Path $env:LOCALAPPDATA "agterm-server-win\install.log"
if (Test-Path $output) { Copy-Item $output "$Log\agterm-server-install.txt"; Get-Content $output | ForEach-Object { "  | $_" } }
Check (Test-Path (Join-Path $lib "agterm-server.exe")) "agterm-server.exe is in $lib"
Check (-not (Test-Path "$lib.new")) "nothing is left in $lib.new ($((Get-ChildItem "$lib.new" -Recurse -Name -ErrorAction SilentlyContinue) -join ', '))"
$channel = Join-Path $lib "channel"
Check ((Test-Path $channel) -and (Get-Content $channel -Raw).Trim() -eq "installer") "the channel file says installer"
$ctl = Join-Path $bin "agtermctl.exe"
$answered = $false
$version = "no $ctl"
if (Test-Path $ctl) { $version = (& $ctl version 2>&1 | Out-String).Trim(); $answered = $LASTEXITCODE -eq 0 }
Check $answered "agterm-server answers agtermctl version ($version)"
$check = (& (Join-Path $lib "agterm-server.exe") update --check 2>&1 | Out-String).Trim()
Check ($check -match "installed with its installer; update it with the new release's installer") "update --check names the installer ($check)"
Check ((UserPath) -contains $bin) "$bin is on the user's Path"
Check (Test-Path $entry) "Installed apps lists agterm-server-win"

$uninstaller = if (Test-Path $entry) { (Get-ItemProperty $entry).UninstallString.Trim('"') }
if ($uninstaller -and (Test-Path $uninstaller)) {
    "uninstalling"
    $p = Start-Process -FilePath $uninstaller -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=`"$Log\uninstall.log`"" -PassThru
    $done = $p.WaitForExit(600000)
    Check ($done -and $p.ExitCode -eq 0) "the uninstaller exits 0 (it exited $(if ($done) { $p.ExitCode } else { 'not within 10 minutes' }))"
    # the uninstaller hands over to a copy of itself in %TEMP% and returns before that copy is done
    $deadline = (Get-Date).AddMinutes(2)
    while ((Test-Path $entry) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
    $removal = Join-Path $env:LOCALAPPDATA "agterm-server-win\uninstall.log"
    if (Test-Path $removal) { Copy-Item $removal "$Log\agterm-server-uninstall.txt" }
    Check (-not (Test-Path $entry)) "Installed apps no longer lists agterm-server-win"
    Check (-not (Test-Path (Join-Path $lib "agterm-server.exe"))) "$lib is removed"
    Check (-not (Test-Path $ctl)) "agtermctl.exe is gone from $bin"
    Check (-not ((UserPath) -contains $bin)) "$bin is off the user's Path again"
    Check ($null -eq (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "agterm-server" -ErrorAction SilentlyContinue)) "the Run value agterm-server is gone"
    $task = schtasks.exe /Query /TN "agterm-server-$env:USERNAME@$env:USERDOMAIN" 2>$null
    Check ($LASTEXITCODE -ne 0) "the logon task is gone"
    Check (Test-Path $state) "the state folder $state stays"
} else {
    Check $false "Installed apps names an uninstaller"
}

if ($failures.Count) { "`n$($failures.Count) check(s) failed:"; $failures | ForEach-Object { "  - $_" }; exit 1 }
"`nall checks passed"
# the step's shell returns the last native exit code, and the logon-task query above failed on purpose
exit 0
