# Builds agterm-sh.exe (agterm-sh\, Go, #764) into -Output: static, no cgo, for -Arch (default: this host's).
# usage: scripts\build-agterm-sh.ps1 -Output DIR [-Arch x64|arm64]; needs Go (go.mod names the version).
param(
    [Parameter(Mandatory)][string]$Output,
    [ValidateSet("x64", "arm64")][string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" })
)
$ErrorActionPreference = "Stop"
$source = Join-Path (Split-Path -Parent $PSScriptRoot) "agterm-sh"
New-Item -ItemType Directory -Force $Output | Out-Null
$exe = Join-Path (Resolve-Path $Output) "agterm-sh.exe"
$saved = $env:GOOS, $env:GOARCH, $env:CGO_ENABLED
$env:GOOS = "windows"; $env:GOARCH = @{ x64 = "amd64"; arm64 = "arm64" }[$Arch]; $env:CGO_ENABLED = "0"
Push-Location $source
try {
    go build -trimpath -ldflags "-s -w" -o $exe .
    if ($LASTEXITCODE) { throw "go build agterm-sh failed" }
} finally { Pop-Location; $env:GOOS, $env:GOARCH, $env:CGO_ENABLED = $saved }
