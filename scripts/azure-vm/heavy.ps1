<#
Runs one heavy job at a time on the shared gate box (a build, a test run, a gate, a test app instance), across every
agent session and user on it.
  heavy.ps1 -Owner <session> -Job <what> -Script <path.ps1> [-Arguments @(...)]   waits its turn, runs, releases
  heavy.ps1 -Status                                                                the holder and who waits
The lock is C:\ProgramData\agterm-heavy\lock, held open with no sharing while the job runs. Windows closes it when the
process ends, so a killed or crashed job never blocks the box, and taking it needs no privilege, unlike a Global mutex.
holder.json and queue\ beside it are only for -Status.
#>
param([string]$Owner, [string]$Job, [string]$Script, [object[]]$Arguments = @(), [switch]$Status, [int]$WaitMinutes = 240)
$dir = "C:\ProgramData\agterm-heavy"
$queue = Join-Path $dir "queue"
$holderFile = Join-Path $dir "holder.json"
if (-not (Test-Path $queue)) {
    New-Item -ItemType Directory -Force $queue | Out-Null
    # an elevated session and the gate's limited task share these files
    icacls $dir /grant "*S-1-5-32-545:(OI)(CI)M" /Q | Out-Null
}

if ($Status) {
    $live = { param($file) $entry = Get-Content $file -Raw | ConvertFrom-Json; if (Get-Process -Id $entry.pid -ErrorAction SilentlyContinue) { $entry } }
    $holder = if (Test-Path $holderFile) { & $live $holderFile }
    if ($holder) { "holder: $($holder.owner) / $($holder.job) since $($holder.since) (pid $($holder.pid))" } else { "holder: none" }
    Get-ChildItem $queue -Filter *.json | Sort-Object Name | ForEach-Object {
        $waiter = & $live $_.FullName
        if ($waiter) { "waiting: $($waiter.owner) / $($waiter.job) since $($waiter.since)" } else { Remove-Item $_.FullName -ErrorAction SilentlyContinue }
    }
    return
}
if (-not $Owner -or -not $Job -or -not $Script) { throw "usage: heavy.ps1 -Owner <session> -Job <what> -Script <path.ps1> [-Arguments @(...)] | -Status" }

$me = [ordered]@{ owner = $Owner; job = $Job; pid = $PID; since = (Get-Date -Format s) }
$ticket = Join-Path $queue ("{0:yyyyMMddHHmmssfff}-{1}.json" -f (Get-Date), $PID)
$me | ConvertTo-Json | Set-Content $ticket
$lock = $null
try {
    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    while (-not $lock) {
        try { $lock = [System.IO.File]::Open((Join-Path $dir "lock"), "OpenOrCreate", "Read", "None") }
        catch [System.IO.IOException] {
            if ((Get-Date) -gt $deadline) { throw "heavy: gave up after $WaitMinutes min; $(& $PSCommandPath -Status | Select-Object -First 1)" }
            Start-Sleep -Seconds 5
        }
    }
    Remove-Item $ticket -ErrorAction SilentlyContinue
    $me.since = Get-Date -Format s
    $me | ConvertTo-Json | Set-Content $holderFile
    & $Script @Arguments
} finally {
    Remove-Item $ticket -ErrorAction SilentlyContinue
    if ($lock) { Remove-Item $holderFile -ErrorAction SilentlyContinue; $lock.Dispose() }
}
