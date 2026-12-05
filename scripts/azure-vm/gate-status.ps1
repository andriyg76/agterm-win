# Run Command (SYSTEM) side of `azure-vm.sh gate-status`; its last line is `gate: none|running|passed|failed`.
param([string]$User)
$dir = "C:\Users\$User\AppData\Local\agterm-gate\remote"
$task = Get-ScheduledTask -TaskName agterm-gate -ErrorAction SilentlyContinue
if (-not $task) { "gate: none"; exit }
if (Test-Path "$dir\gate.log") { Get-Content "$dir\gate.log" -Tail 25 }
$summary = "$dir\results\gate-summary.md"
if ($task.State -eq "Running" -or -not (Test-Path "$dir\exit.txt")) {
    $heavy = "C:\ProgramData\agterm-heavy\heavy.ps1"
    if (Test-Path $heavy) { & $heavy -Status }
    "gate: running"; exit
}
"--- gate-summary.md"
if (Test-Path $summary) { Get-Content $summary }
$code = (Get-Content "$dir\exit.txt" -Raw).Trim()
if ($code -eq "0") { "gate: passed" } else { "gate: failed (exit $code)" }
