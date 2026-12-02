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
