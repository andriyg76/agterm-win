$ErrorActionPreference = 'Stop'
# installed for all users, so its uninstall entry is under HKLM
[array]$keys = Get-UninstallRegistryKey -SoftwareName 'agterm-server-win*' | Where-Object { $_.PSChildName -eq '{250DBF7C-C2BF-4691-A139-E1F977051D06}_is1' }
foreach ($key in $keys) {
    Uninstall-ChocolateyPackage -PackageName $env:ChocolateyPackageName -FileType exe `
        -SilentArgs '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -File ($key.UninstallString -replace '"', '')
}
