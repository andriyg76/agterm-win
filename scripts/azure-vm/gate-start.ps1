# Run Command (SYSTEM) side of `azure-vm.sh gate`: starts gate.ps1 as a scheduled task in the user's desktop session,
# since the cases need that desktop and the user's own Docker, WSL and gh, none of which SYSTEM sees.
param([string]$Build, [string]$Case = "", [string]$User, [string]$Checkout)
$ErrorActionPreference = "Stop"
if (-not $Build -or -not $User) { throw "Build and User are required" }
if (-not $Checkout) { $Checkout = "C:\Users\$User\src\agterm-win" }
$gate = Join-Path $Checkout "agterm-windows\tests\integration\gate.ps1"
if (-not (Test-Path $gate)) { throw "no $gate" }
# gate-wsl.ps1 -RemoveStale unregisters every agterm-gate-* distribution, so a second gate breaks the running one
$running = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'gate\.ps1' }
if ($running) { throw "a gate is already running (pid $($running.ProcessId -join ', '))" }
if (-not ((quser 2>$null | Out-String) -match "\b$User\b.*\bActive\b")) {
    throw "$User has no active desktop session; start the box so autologon signs in, or sign in over RDP"
}
$dir = "C:\Users\$User\AppData\Local\agterm-gate\remote"
New-Item -ItemType Directory -Force $dir | Out-Null
Remove-Item "$dir\exit.txt", "$dir\gate.log" -ErrorAction SilentlyContinue
$cases = if ($Case) { "-Case " + (($Case -split ',' | ForEach-Object { "'$($_.Trim())'" }) -join ',') } else { "" }
@"
`$ErrorActionPreference = 'Continue'
Set-Location '$Checkout'
"checkout `$(git rev-parse --short HEAD) `$(git branch --show-current); build $Build" | Out-File '$dir\gate.log' -Encoding utf8
`$code = 1
try {
    & '$gate' -Build '$Build' $cases -Results '$dir\results' *>&1 | Out-File '$dir\gate.log' -Append -Encoding utf8
    `$code = `$LASTEXITCODE
} catch { `$_ | Out-String | Out-File '$dir\gate.log' -Append -Encoding utf8 }
`$code | Out-File '$dir\exit.txt' -Encoding ascii
"@ | Set-Content "$dir\run.ps1" -Encoding utf8
$pwsh = "C:\Program Files\PowerShell\7\pwsh.exe"
$action = New-ScheduledTaskAction -Execute $pwsh -Argument "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$dir\run.ps1`""
$principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$User" -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 3) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName agterm-gate -Action $action -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName agterm-gate
"gate: started $Build in ${User}'s session; log $dir\gate.log"
