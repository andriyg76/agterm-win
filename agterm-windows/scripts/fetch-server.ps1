# Records the sha256 of the agterm-server tarballs of the release SERVER_RELEASE names (`<owner>/<repo> <version>`) into
# vendor\server\agterm-server.sha256, which `agtermctl server install` checks its download against. A release build
# writes both from the server it built itself (windows-release.yml), so this runs for development builds only.
# The tarballs are hashed here and not shipped.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$line = (Get-Content (Join-Path $root "SERVER_RELEASE") -TotalCount 1).Trim()
$repository, $version = $line -split '\s+'
if (-not $version) { throw "SERVER_RELEASE is not '<owner>/<repo> <version>': $line" }
$target = Join-Path $root "vendor\server"
$checksums = Join-Path $target "agterm-server.sha256"
$stamp = Join-Path $target ".version"
if ((Test-Path $stamp) -and ((Get-Content $stamp) -eq $line) -and (Test-Path $checksums)) { exit 0 }

$download = Join-Path $env:TEMP "agterm-server-$version"
if (Test-Path $download) { Remove-Item -Recurse -Force $download }
New-Item -ItemType Directory $download | Out-Null
$lines = foreach ($arch in "aarch64", "x86_64") {
    $name = "agterm-server-$version-linux-$arch.tar.gz"
    $path = Join-Path $download $name
    Invoke-WebRequest -UseBasicParsing "https://github.com/$repository/releases/download/v$version/$name" -OutFile $path
    "$((Get-FileHash -Algorithm SHA256 $path).Hash.ToLowerInvariant())  $name"
}
New-Item -ItemType Directory -Force $target | Out-Null
# ServerInstall.checksum splits on LF and reads the name to the line's end, so no CRLF
[IO.File]::WriteAllText($checksums, ($lines -join "`n") + "`n")
Set-Content $stamp $line
Remove-Item -Recurse -Force $download
"recorded $checksums for $line"
