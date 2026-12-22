# Writes the lcov report of a package's last `swift test --enable-code-coverage`, for the coverage job in windows.yml.
# Only files under -Source are kept, with the repository-relative / paths Coveralls matches on its own checkout.
param(
    [Parameter(Mandatory)][string]$Package,
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = "Stop"
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
$packagePath = Join-Path $root $Package

$bin = (swift build --package-path $packagePath --show-bin-path | Select-Object -Last 1).Trim()
if ($LASTEXITCODE) { throw "swift build --show-bin-path failed" }
$json = (swift test --package-path $packagePath --show-codecov-path | Select-Object -Last 1).Trim()
if ($LASTEXITCODE) { throw "swift test --show-codecov-path failed" }
$profdata = Join-Path (Split-Path $json) "default.profdata"
if (-not (Test-Path $profdata)) { throw "no coverage profile at $profdata" }

# every test target links into a binary of its own
$binaries = @(Get-ChildItem $bin -File | Where-Object { $_.Name -match '^\w+Tests(-test-runner)?\.(xctest|dll|exe)$' })
if (-not $binaries) { throw "no test binaries in $bin" }
Write-Host "profile $profdata, binaries $($binaries.Name -join ', ')"

$objects = $binaries | Select-Object -Skip 1 | ForEach-Object { "-object"; $_.FullName }
$lcov = llvm-cov export $binaries[0].FullName @objects "-instr-profile=$profdata" -format=lcov
if ($LASTEXITCODE) { throw "llvm-cov export failed" }

$prefix = "$Source/"
$kept = [Collections.Generic.List[string]]::new()
$keep = $false
$files = 0
foreach ($line in $lcov) {
    if ($line.StartsWith("SF:")) {
        $path = [IO.Path]::GetRelativePath($root, $line.Substring(3)).Replace("\", "/")
        $keep = $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
        if ($keep) { $files++ }
        $line = "SF:$path"
    }
    if ($keep) { $kept.Add($line) }
}
if (-not $files) { throw "the report has no file under $Source" }
[IO.File]::WriteAllText($Output, ($kept -join "`n") + "`n")
$hit = @($kept | Where-Object { $_ -match '^DA:\d+,[1-9]' }).Count
$all = @($kept | Where-Object { $_.StartsWith("DA:") }).Count
Write-Host "$Source`: $files files, $hit of $all lines covered"
