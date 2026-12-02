$ErrorActionPreference = 'Stop'
# the validator recognizes only the url64bit/checksum64 keys of a literal hashtable, not a URL picked from a custom one
$packageArgs = @{
    packageName    = $env:ChocolateyPackageName
    fileType       = 'exe'
    url64bit       = '{{UrlX64}}'
    checksum64     = '{{Sha256X64}}'
    checksumType64 = 'sha256'
    silentArgs     = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CHANNEL=choco'
}
# the OS's own architecture: an x64 PowerShell emulated on arm64 reports AMD64 in its environment
$native = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment').PROCESSOR_ARCHITECTURE
if ($native -eq 'ARM64') {
    $packageArgs.url64bit = '{{UrlArm64}}'
    $packageArgs.checksum64 = '{{Sha256Arm64}}'
}
Install-ChocolateyPackage @packageArgs
