<#
Runs one heavy job at a time on the shared gate box (a build, a test run, a gate), across every agent session and user
on it. -Lock console is a second, separate lock for what needs the console desktop (an integration case, a test app
left running, a build tried by hand), so one such job can run beside one build. A gate, which builds and drives the
desktop, takes both, heavy first.
  heavy.ps1 -Owner <session> -Job <what> -Script <path.ps1> [-Arguments @(...)] [-Lock heavy|console|both]   waits its turn, runs, releases
  heavy.ps1 -Status                                                                                   the holder and who waits, per lock
The lock is C:\ProgramData\agterm-heavy\lock, held open with no sharing while the job runs. Windows closes it when the
process ends, so a killed or crashed job never blocks the box, and taking it needs no privilege, unlike a Global mutex.
holder.json and queue\ beside it are only for -Status.
#>
param([string]$Owner, [string]$Job, [string]$Script, [object[]]$Arguments = @(), [switch]$Status, [int]$WaitMinutes = 240,
      [ValidateSet("heavy", "console", "both")][string]$Lock = "heavy")
$dir = "C:\ProgramData\agterm-heavy"
# the heavy lock keeps its original file names, so a gate copy of an older heavy.ps1 still shares it
function Prefix([string]$name) { if ($name -eq "heavy") { "" } else { "$name-" } }
$names = if ($Lock -eq "both") { "heavy", "console" } else { , $Lock }
foreach ($name in $names) {
    $queue = Join-Path $dir "$(Prefix $name)queue"
    if (-not (Test-Path $queue)) {
        New-Item -ItemType Directory -Force $queue | Out-Null
        # an elevated session and the gate's limited task share these files
        icacls $dir /grant "*S-1-5-32-545:(OI)(CI)M" /Q | Out-Null
    }
}

if ($Status) {
    if ($names.Count -gt 1 -or -not $PSBoundParameters.ContainsKey("Lock")) { foreach ($name in "heavy", "console") { "[$name]"; & $PSCommandPath -Status -Lock $name }; return }
    $queue = Join-Path $dir "$(Prefix $Lock)queue"
    $holderFile = Join-Path $dir "$(Prefix $Lock)holder.json"
    # GetProcessById, not Get-Process -Id: in Windows PowerShell 5.1 the cmdlet costs ~0.2 s of CPU a call, every ticket every poll
    $live = { param($file) $entry = Get-Content $file -Raw | ConvertFrom-Json; if ($(try { [System.Diagnostics.Process]::GetProcessById([int]$entry.pid) } catch { $null })) { $entry } }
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
$held = @()
try {
    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    foreach ($name in $names) {
        $ticket = Join-Path $dir ("$(Prefix $name)queue\{0:yyyyMMddHHmmssfff}-{1}.json" -f (Get-Date), $PID)
        $me | ConvertTo-Json | Set-Content $ticket
        $handle = $null
        try {
            while (-not $handle) {
                try { $handle = [System.IO.File]::Open((Join-Path $dir "$(Prefix $name)lock"), "OpenOrCreate", "Read", "None") }
                catch [System.IO.IOException] {
                    if ((Get-Date) -gt $deadline) { throw "heavy: gave up after $WaitMinutes min; $(& $PSCommandPath -Status -Lock $name | Select-Object -First 1)" }
                    Start-Sleep -Seconds 5
                }
            }
        } finally { Remove-Item $ticket -ErrorAction SilentlyContinue }
        $holder = Join-Path $dir "$(Prefix $name)holder.json"
        $held += [pscustomobject]@{ handle = $handle; holder = $holder }
        $me.since = Get-Date -Format s
        $me | ConvertTo-Json | Set-Content $holder
    }
    & $Script @Arguments
} finally {
    foreach ($taken in $held) { Remove-Item $taken.holder -ErrorAction SilentlyContinue; $taken.handle.Dispose() }
}
