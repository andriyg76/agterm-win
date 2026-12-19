# Run Command (SYSTEM) side of `azure-vm.sh gate`: starts gate.ps1 as a scheduled task in the user's desktop session,
# since the cases need that desktop and the user's own Docker, WSL and gh, none of which SYSTEM sees.
# The task runs gate.ps1 from its own clone at $Ref, never from a checkout someone works in.
param([string]$Build, [string]$Case = "", [string]$User, [string]$Ref = "master")
$ErrorActionPreference = "Stop"
if (-not $Build -or -not $User) { throw "Build and User are required" }
if (-not $Ref) { $Ref = "master" }
# gate-wsl.ps1 -RemoveStale unregisters every agterm-gate-* distribution, so a second gate breaks the running one
$running = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'gate\.ps1|agterm-gate\\remote\\run\.ps1' }
if ($running) { throw "a gate is already running (pid $($running.ProcessId -join ', '))" }
if (-not ((quser 2>$null | Out-String) -match "\b$User\b.*\bActive\b")) {
    throw "$User has no active desktop session; start the box so autologon signs in, or sign in over RDP"
}
$dir = "C:\Users\$User\AppData\Local\agterm-gate\remote"
New-Item -ItemType Directory -Force $dir | Out-Null
Remove-Item "$dir\exit.txt", "$dir\code.txt", "$dir\gate.log", "$dir\heavy.log" -ErrorAction SilentlyContinue
$cases = if ($Case) { "-Case " + (($Case -split ',' | ForEach-Object { "'$($_.Trim())'" }) -join ',') } else { "" }
$checkout = "$dir\checkout"
@"
`$ErrorActionPreference = 'Continue'
`$code = 1
try {
    if (-not (Test-Path '$checkout\.git')) { git clone -q --filter=blob:none https://github.com/andriyg76/agterm-win '$checkout' }
    git -C '$checkout' fetch -q origin '$Ref'
    if (`$LASTEXITCODE) { throw "git fetch $Ref failed" }
    git -C '$checkout' checkout -q --detach FETCH_HEAD
    "checkout `$(git -C '$checkout' rev-parse --short HEAD) ($Ref); build $Build" | Out-File '$dir\gate.log' -Encoding utf8
    # every gate takes the box's heavy and console locks, so it never runs beside an agent's build or desktop case.
    # The box keeps the newest heavy.ps1 that knows the console lock, so a ref predating it still takes both.
    `$heavy = '$checkout\scripts\azure-vm\heavy.ps1'
    `$shared = 'C:\ProgramData\agterm-heavy\heavy.ps1'
    `$both = { param(`$file) (Test-Path `$file) -and (Select-String -Path `$file -Pattern '"both"' -SimpleMatch -Quiet) }
    if (& `$both `$heavy) { New-Item -ItemType Directory -Force (Split-Path `$shared) | Out-Null; Copy-Item `$heavy `$shared -Force -ErrorAction SilentlyContinue }
    if (& `$both `$shared) {
        & `$shared -Owner agterm-gate -Job 'gate $Build' -Lock both -Script '$dir\body.ps1' *> '$dir\heavy.log'
    } elseif (Test-Path `$heavy) {
        & `$heavy -Owner agterm-gate -Job 'gate $Build' -Script '$dir\body.ps1' *> '$dir\heavy.log'
    } else {
        & '$dir\body.ps1'
    }
    `$code = if (Test-Path '$dir\code.txt') { [int](Get-Content '$dir\code.txt') } else { 1 }
} catch { `$_ | Out-String | Out-File '$dir\gate.log' -Append -Encoding utf8 }
`$code | Out-File '$dir\exit.txt' -Encoding ascii
"@ | Set-Content "$dir\run.ps1" -Encoding utf8
@"
`$ErrorActionPreference = 'Continue'
    # Docker Desktop is a per-user install that does not start with the autologon session; the gate needs its Linux engine
    `$desktop = @("`$env:LOCALAPPDATA\Programs\DockerDesktop", "`$env:ProgramFiles\Docker\Docker") | ? { Test-Path "`$_\Docker Desktop.exe" } | Select-Object -First 1
    if (`$desktop) {
        `$engine = { (& "`$desktop\resources\bin\docker.exe" info --format '{{.OSType}}' 2>`$null) -eq 'linux' }
        if (-not (& `$engine)) {
            Start-Process "`$desktop\Docker Desktop.exe"
            `$up = `$false
            for (`$i = 0; `$i -lt 60 -and -not `$up; `$i++) { Start-Sleep 5; `$up = & `$engine }
            "started Docker Desktop: engine `$(if (`$up) { 'up' } else { 'not up after 5 min' })" | Out-File '$dir\gate.log' -Append -Encoding utf8
        }
    }
    & '$checkout\agterm-windows\tests\integration\gate.ps1' -Build '$Build' $cases -Results '$dir\results' *>&1 | Out-File '$dir\gate.log' -Append -Encoding utf8
    `$LASTEXITCODE | Out-File '$dir\code.txt' -Encoding ascii
"@ | Set-Content "$dir\body.ps1" -Encoding utf8
$pwsh = "C:\Program Files\PowerShell\7\pwsh.exe"
$action = New-ScheduledTaskAction -Execute $pwsh -Argument "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$dir\run.ps1`""
$principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$User" -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 3) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName agterm-gate -Action $action -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName agterm-gate
"gate: started $Build with gate.ps1 at $Ref in ${User}'s session; log $dir\gate.log"
