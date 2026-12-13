# run.ps1 on a GitHub-hosted Windows runner: clears the first-run privacy screen hosted images raise over the desktop,
# where screen snapshots catch it, then runs the cases with a sweeper that closes the screen if it comes back.
#   ci-run.ps1 -App <staged folder> -Results <dir> [-Cases <folder holding run.ps1>]
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Results,
    [string]$Cases = $PSScriptRoot
)
$ErrorActionPreference = "Stop"

# the runner is SYSTEM, so the policy goes to every loaded profile, not only its own HKCU
$hives = @("HKLM:") + (Get-ChildItem Registry::HKEY_USERS | ? { $_.PSChildName -notmatch "_Classes$" } |
                       % { "Registry::HKEY_USERS\$($_.PSChildName)" })
foreach ($hive in $hives) {
    $key = "$hive\SOFTWARE\Policies\Microsoft\Windows\OOBE"
    New-Item -Force $key | Out-Null
    Set-ItemProperty $key DisablePrivacyExperience 1 -Type DWord
    if ($hive -ne "HKLM:") {
        $key = "$hive\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement"
        New-Item -Force $key | Out-Null
        Set-ItemProperty $key ScoobeSystemSettingEnabled 0 -Type DWord
    }
}

# windows-11-arm's TEMP is 8.3 (C:\Users\RUNNER~1\...), while a shell started there reports the long folder the cases
# compare with
Add-Type -Namespace Win32 -Name LongPath -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
public static extern uint GetLongPathName(string shortPath, System.Text.StringBuilder longPath, uint size);
'@
$long = [Text.StringBuilder]::new(1024)
if ([Win32.LongPath]::GetLongPathName($env:TEMP, $long, $long.Capacity)) { $env:TEMP = $env:TMP = $long.ToString() }

# a fail-fast (0xC0000409, #511) skips every in-process handler, so only WER LocalDumps catches it; WER reads the key at
# the crash, so it covers a server already running. The step's job could kill a crashing process without a report, so a
# probe fails fast in the same job first and says whether a dump can come at all.
$dumpsKey = "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps"
function Set-LocalDumps([string]$Exe, [string]$Folder, [int]$Type) {
    # New-Item -Force would empty a key that exists
    foreach ($key in $dumpsKey, "$dumpsKey\$Exe") { if (-not (Test-Path $key)) { New-Item $key | Out-Null } }
    Set-ItemProperty "$dumpsKey\$Exe" DumpFolder $Folder -Type ExpandString
    Set-ItemProperty "$dumpsKey\$Exe" DumpType $Type -Type DWord
    Set-ItemProperty "$dumpsKey\$Exe" DumpCount 5 -Type DWord
}
# a crash dialog would sit on the desktop the cases snapshot and hold the process until it closes
Set-ItemProperty (Split-Path $dumpsKey) DontShowUI 1 -Type DWord
# DumpCount counts a folder, so each program gets its own and many relay dumps cannot push out the server's;
# a relay's stacks suffice, a 160 MB full dump each would only swell the results
$dumps = Join-Path $Results "dumps"
@{ "agterm-server-win.exe" = 2; "agtermctl.exe" = 1 }.GetEnumerator() | % {
    $folder = Join-Path $dumps ($_.Key -replace '\.exe$')
    New-Item -ItemType Directory -Force $folder | Out-Null
    Set-LocalDumps $_.Key $folder $_.Value
}
$probeDir = Join-Path ([IO.Path]::GetTempPath()) "agterm-dump-probe"
Remove-Item -Recurse -Force $probeDir -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $probeDir | Out-Null
$probe = Join-Path $probeDir "agterm-dump-probe.exe"
# PowerShell 7's Add-Type builds no executable; Windows PowerShell's does
$build = "Add-Type -OutputType ConsoleApplication -OutputAssembly '$probe' -TypeDefinition 'public static class Probe {
    [System.Runtime.InteropServices.DllImport(""kernel32.dll"")] static extern void RaiseFailFastException(System.IntPtr r, System.IntPtr c, uint f);
    public static void Main() { RaiseFailFastException(System.IntPtr.Zero, System.IntPtr.Zero, 0); } }'"
powershell.exe -NoProfile -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($build)))
if (Test-Path $probe) {
    Set-LocalDumps "agterm-dump-probe.exe" $probeDir 1
    $exit = (Start-Process $probe -PassThru -Wait -WindowStyle Hidden).ExitCode
    $deadline = (Get-Date).AddSeconds(30)
    while (-not ($dump = Get-ChildItem $probeDir -Filter *.dmp) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
    if ($dump) { "crash dumps: the probe (exit 0x{0:X8}) left {1}; a crash dumps into {2}" -f $exit, $dump[0].Name, $dumps }
    else { "::warning::crash dumps: a fail-fast probe (exit 0x{0:X8}) left no dump in this job, so a crashing server will not either" -f $exit }
    Remove-Item -Recurse -Force "$dumpsKey\agterm-dump-probe.exe", $probeDir -ErrorAction SilentlyContinue
} else {
    "::warning::crash dumps: the probe did not build, so whether a dump can come is unknown"
}

# nothing under test uses the screen's hosts, so they are closed on sight
$sweeper = Start-Job {
    while ($true) {
        Get-Process WWAHost, CloudExperienceHostBroker -ErrorAction SilentlyContinue | % {
            "$(Get-Date -Format HH:mm:ss) closed $($_.ProcessName) $($_.Id) '$($_.MainWindowTitle)'"
            Stop-Process $_ -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Seconds 2
    }
}
try {
    & (Join-Path $Cases "run.ps1") -App $App -Results $Results
    $code = $LASTEXITCODE
} finally {
    Stop-Job $sweeper
    Receive-Job $sweeper | Write-Host
    Remove-Job $sweeper -Force
}
exit $code
