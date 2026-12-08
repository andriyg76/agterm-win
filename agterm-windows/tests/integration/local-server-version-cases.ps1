# server-older-asks and server-suffix-asks on a local agterm-server-win (#498), with server-version-cases.ps1's bodies:
# a Windows host's server of another version must ask too. Dot-sourced by shell-cases.ps1 after local-server-cases.ps1.
# Neither answers Update (older dismisses with Esc, suffix picks Keep installed): every published release's installer
# predates AGTERM_SERVER_HOME, so an Update would install into the runner's own profile. install-fails stays docker-only for the same reason.

$localVersionBackend = [pscustomobject]@{
    Name = $localServerName
    Failure = { $localServer.Failure }
    Version = { $out = (Invoke-LocalServerCtl @("version", "--json")).Out; try { ($out | ConvertFrom-Json).result.versions.server } catch { $null } }
    CtlEnv = { @{ AGTERM_SERVER_HOME = $localServer.Home } }
    RunsUpdate = $false
}

# Set-LocalFakeServerVersion puts a stand-in at the server's agtermctl.exe, the path every server line names: `version`
# answers $Version, anything else runs the real one, moved beside it, on the same console and pipes. Built with the .NET
# Framework compiler every Windows carries.
function Set-LocalFakeServerVersion([string]$Version) {
    $bin = Split-Path $localServer.Ctl
    $csc = @("Framework64", "Framework") | % { Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe" } | ? { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { return "no csc.exe in the .NET Framework folders" }
    $reply = '{"ok":true,"result":{"versions":{"server":"' + $Version + '","protocol":1,"catalog":1}}}'
    $source = @"
using System; using System.Diagnostics; using System.IO;
static class FakeServerVersion {
    static int Main(string[] args) {
        if (args.Length > 0 && args[0] == "version") { Console.WriteLine(@"$($reply.Replace('"', '""'))"); return 0; }
        string line = Environment.CommandLine.TrimStart();
        int end = line.StartsWith("\"") ? line.IndexOf('"', 1) + 1 : line.IndexOf(' ');
        string rest = end <= 0 || end >= line.Length ? "" : line.Substring(end);
        var start = new ProcessStartInfo(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "agtermctl.real.exe"), rest) { UseShellExecute = false };
        using (var process = Process.Start(start)) { process.WaitForExit(); return process.ExitCode; }
    }
}
"@
    $file = Join-Path $bin "fake-version.cs"
    [IO.File]::WriteAllText($file, $source)
    Move-Item $localServer.Ctl (Join-Path $bin "agtermctl.real.exe") -Force
    $built = (& $csc /nologo /target:exe "/out:$($localServer.Ctl)" $file 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return "csc exited $LASTEXITCODE`: $built" }
}

function Prepare-LocalVersionQuestion([string]$State, [scriptblock]$Fake) {
    Start-LocalServer $State
    $shipped = Get-ShippedServerVersion
    if (-not $localServer.Failure -and -not $shipped) { $localServer.Failure = "no SERVER_RELEASE beside agtermctl" }
    if (-not $localServer.Failure) {
        $made = & $Fake $shipped
        $set = Set-LocalFakeServerVersion $made
        if ($set) { $localServer.Failure = "could not fake the server version: $set" }
        $versionFake.Fake = $made
        $versionFake.Shipped = $shipped
    }
    Set-Content (Join-Path $State "native.json") "{`"serverLaunch`": {`"$localServerName`": `"manual`"}, `"general`": {`"serverUpdates`": `"ask`"}}"
}

foreach ($name in @("server-older-asks", "server-suffix-asks")) {
    $shellLaunches[$name] = @{ Arguments = "--wsl $localServerName"; CaseWaits = $true; Environment = $localServerLaunch.Environment }
    $shellCaseLimits[$name] = 240
    $shellTeardowns[$name] = { param($Shell) Stop-LocalServer $Shell }
}
$shellPreparations["server-older-asks"] = { param($state) Prepare-LocalVersionQuestion $state $olderFake }
$shellPreparations["server-suffix-asks"] = { param($state) Prepare-LocalVersionQuestion $state $suffixFake }
$shellCases["server-older-asks"] = { param($Shell) Invoke-OlderAsks $Shell $localVersionBackend }
$shellCases["server-suffix-asks"] = { param($Shell) Invoke-SuffixAsks $Shell $localVersionBackend }
