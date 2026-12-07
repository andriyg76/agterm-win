# Records the sha256 of the agterm-server tarballs, and an agterm-win release's Windows zips, of the release SERVER_RELEASE
# names (`<owner>/<repo> <version>`) into vendor\server\agterm-server.sha256, which `agtermctl server install` checks its
# download against. A release build writes both from the server it built itself (windows-release.yml), so this runs for
# development builds only.
# The tarballs are not shipped.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$line = (Get-Content (Join-Path $root "SERVER_RELEASE") -TotalCount 1).Trim()
$repository, $version = $line -split '\s+'
if (-not $version) { throw "SERVER_RELEASE is not '<owner>/<repo> <version>': $line" }
$target = Join-Path $root "vendor\server"
$checksums = Join-Path $target "agterm-server.sha256"
$stamp = Join-Path $target ".version"
if ((Test-Path $stamp) -and ((Get-Content $stamp) -eq $line) -and (Test-Path $checksums)) { exit 0 }

# ServerInstall.releaseTag: an intermediate x.y.z-agw.preN (or older x.y.z-agw.N) has a server-v tag, a release's x.y.z-agw rides on vx.y.z
$tag = if ($version -match '^\d+\.\d+\.\d+-agw\.(pre)?\d+$') { "server-v$version" } else { "v$($version -replace '-agw$', '')" }
$base = "https://github.com/$repository/releases/download/$tag"
$names = foreach ($arch in "aarch64", "x86_64") { "agterm-server-$version-linux-$arch.tar.gz" }
# an agterm-win server release adds the Windows zips, which agterm-win installs on a Windows remote; upstream's has none
$windowsNames = foreach ($arch in "aarch64", "x86_64") { "agterm-server-$version-windows-$arch.zip" }
# an agterm-win release publishes agterm-server.sha256, the file its own installers check against: a few hundred bytes
# instead of both tarballs. Upstream's releases have none, so their tarballs are downloaded and hashed.
$lines = $null
try {
    $published = (Invoke-WebRequest -UseBasicParsing "$base/agterm-server.sha256").Content
    if ($published -is [byte[]]) { $published = [Text.Encoding]::UTF8.GetString($published) }
    $parsed = @($published -split "`n" | ? { $_ } | % { $_.TrimEnd("`r") })
    $wellFormed = $parsed | ? { $_ -match '^[0-9a-f]{64}  agterm-server-[\d.]+(-agw(\.(pre)?\d+)?)?-(linux-(aarch64|x86_64)\.tar\.gz|windows-(aarch64|x86_64)\.zip)$' }
    $covers = @($names | ? { $name = $_; $parsed | ? { $_.EndsWith("  $name") } })
    $windows = @($windowsNames | ? { $name = $_; $parsed | ? { $_.EndsWith("  $name") } })
    if ($windows.Count -ne 0 -and $windows.Count -ne $windowsNames.Count) { $covers = @() }
    if (@($wellFormed).Count -eq $parsed.Count -and $covers.Count -eq $names.Count) { $lines = $parsed }
} catch { }
if (-not $lines) {
    $download = Join-Path $env:TEMP "agterm-server-$version"
    if (Test-Path $download) { Remove-Item -Recurse -Force $download }
    New-Item -ItemType Directory $download | Out-Null
    $lines = foreach ($name in $names) {
        $path = Join-Path $download $name
        Invoke-WebRequest -UseBasicParsing "$base/$name" -OutFile $path
        "$((Get-FileHash -Algorithm SHA256 $path).Hash.ToLowerInvariant())  $name"
    }
    Remove-Item -Recurse -Force $download
}
New-Item -ItemType Directory -Force $target | Out-Null
# ServerInstall.checksum splits on LF and reads the name to the line's end, so no CRLF
[IO.File]::WriteAllText($checksums, ($lines -join "`n") + "`n")
Set-Content $stamp $line
"recorded $checksums for $line"
