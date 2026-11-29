# Records the sha256 of the agterm-server tarballs SERVER_RELEASE names (`<owner>/<repo> <version>`, then their URL) into
# vendor\server\agterm-server.sha256, which `agtermctl server install` checks its download against. A release build
# writes both from the server it built itself (windows-release.yml), so this runs for development builds only.
# The tarballs are hashed here and not shipped.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$line, $url = @(Get-Content (Join-Path $root "SERVER_RELEASE") -TotalCount 2) | ForEach-Object { $_.Trim() }
$version = ($line -split '\s+')[1]
if (-not $version -or $url -notlike "https://*{arch}*") { throw "SERVER_RELEASE is not '<owner>/<repo> <version>' and the tarball URL: $line $url" }
$target = Join-Path $root "vendor\server"
$checksums = Join-Path $target "agterm-server.sha256"
$stamp = Join-Path $target ".version"
if ((Test-Path $stamp) -and ((Get-Content $stamp) -eq "$line $url") -and (Test-Path $checksums)) { exit 0 }

$download = Join-Path $env:TEMP "agterm-server-$version"
if (Test-Path $download) { Remove-Item -Recurse -Force $download }
New-Item -ItemType Directory $download | Out-Null
$lines = foreach ($arch in "aarch64", "x86_64") {
    $name = "agterm-server-$version-linux-$arch.tar.gz"
    $path = Join-Path $download $name
    $from = $url.Replace("{arch}", $arch)
    # agtermctl checks the tarball against the line for its asset name, so the URL must end in that name
    if (-not $from.EndsWith("/$name")) { throw "SERVER_RELEASE's URL does not name ${name}: $from" }
    Invoke-WebRequest -UseBasicParsing $from -OutFile $path
    "$((Get-FileHash -Algorithm SHA256 $path).Hash.ToLowerInvariant())  $name"
}
New-Item -ItemType Directory -Force $target | Out-Null
# ServerInstall.checksum splits on LF and reads the name to the line's end, so no CRLF
[IO.File]::WriteAllText($checksums, ($lines -join "`n") + "`n")
Set-Content $stamp "$line $url"
Remove-Item -Recurse -Force $download
"recorded $checksums for $line"
