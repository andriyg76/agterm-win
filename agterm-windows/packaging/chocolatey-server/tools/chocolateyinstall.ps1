$ErrorActionPreference = 'Stop'
# /OpenSSH and /DefaultShell ask for the installer's two tasks for this PC's ssh server; without them OpenSSH stays as it is.
# Start at sign-in and the icon are never named: a first install takes their defaults and an upgrade keeps the user's choices
$pp = Get-PackageParameters
$tasks = @()
if ($pp['OpenSSH']) { $tasks += 'openssh' }
if ($pp['DefaultShell']) { $tasks += 'defaultshell' }
# the validator recognizes only the url64bit/checksum64 keys of a literal hashtable, not a URL picked from a custom one
$packageArgs = @{
    packageName    = $env:ChocolateyPackageName
    fileType       = 'exe'
    url64bit       = '{{ServerSetupUrlX64}}'
    checksum64     = '{{ServerSetupSha256X64}}'
    checksumType64 = 'sha256'
    silentArgs     = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /ALLUSERS /CHANNEL=choco"
}
if ($tasks.Count) { $packageArgs.silentArgs += " /MERGETASKS=`"$($tasks -join ',')`"" }
# the OS's own architecture: an x64 PowerShell emulated on arm64 reports AMD64 in its environment
$native = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment').PROCESSOR_ARCHITECTURE
if ($native -eq 'ARM64') {
    $packageArgs.url64bit = '{{ServerSetupUrlArm64}}'
    $packageArgs.checksum64 = '{{ServerSetupSha256Arm64}}'
}
Install-ChocolateyPackage @packageArgs
