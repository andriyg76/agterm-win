# server-other-version-connects on a local agterm-server-win (#608): a Windows host's server of another version is attached
# as it is, with no question and no install, since agterm-win installs, starts and replaces nothing there; the connect checks
# the protocol versions. Dot-sourced by shell-cases.ps1 after local-server-cases.ps1 and server-version-cases.ps1.

# Set-LocalFakeServerVersion puts a stand-in at the agtermctl.exe beside the server's agterm-ssh.exe, the one it runs:
# `version` answers $Version with the launch profiles a Windows server lists, anything else runs the real one, moved beside
# it, on the same console and pipes. Built with the .NET Framework compiler every Windows carries.
function Set-LocalFakeServerVersion([string]$Version) {
    $bin = Join-Path $localServer.Home ".local\lib\agterm-server"
    $csc = @("Framework64", "Framework") | % { Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe" } | ? { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { return "no csc.exe in the .NET Framework folders" }
    $reply = '{"ok":true,"result":{"versions":{"server":"' + $Version + '","protocol":1,"catalog":1},"profiles":[{"name":"cmd","default":true}]}}'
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
    $real = Join-Path $bin "agtermctl.exe"
    Move-Item $real (Join-Path $bin "agtermctl.real.exe") -Force
    $built = (& $csc /nologo /target:exe "/out:$real" $file 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return "csc exited $LASTEXITCODE`: $built" }
}

function Prepare-LocalOtherVersion([string]$State) {
    Start-LocalServer $State
    $shipped = Get-ShippedServerVersion
    if (-not $localServer.Failure -and -not $shipped) { $localServer.Failure = "no SERVER_RELEASE beside agtermctl" }
    if (-not $localServer.Failure) {
        $versionFake.Fake = & $olderFake $shipped
        $versionFake.Shipped = $shipped
        $set = Set-LocalFakeServerVersion $versionFake.Fake
        if ($set) { $localServer.Failure = "could not fake the server version: $set" }
    }
    Set-Content (Join-Path $State "native.json") "{`"serverLaunch`": {`"$localServerName`": `"manual`"}, `"general`": {`"serverUpdates`": `"ask`"}}"
}

function Invoke-OtherVersionConnects($Shell) {
    if ($localServer.Failure) { return @($localServer.Failure) }
    $failures = @()
    if (-not (Wait-Until { (Get-RemoteWindow $Shell.State $localServerName).remote.state -eq "connected" } 90)) {
        $failures += "agterm-server $($versionFake.Fake) did not connect: $((Get-RemoteWindow $Shell.State $localServerName).remote | ConvertTo-Json -Compress)"
    }
    Save-Snapshot $Shell "other-version" (Get-ServerShellWindow $Shell 0)
    if ([AgtermWin32]::Visible($Shell.Process.Id, "#32770")) { $failures += "a question is up for agterm-server $($versionFake.Fake)" }
    if ((Get-AgtermWinLog $Shell.State) -match "server install|askVersion") { $failures += "agterm-win planned or ran an install" }
    $failures
}

$shellLaunches["server-other-version-connects"] = @{ Arguments = "--wsl $localServerName"; CaseWaits = $true; Environment = $localServerLaunch.Environment }
$shellCaseLimits["server-other-version-connects"] = 180
$shellTeardowns["server-other-version-connects"] = { param($Shell) Stop-LocalServer $Shell }
$shellPreparations["server-other-version-connects"] = { param($state) Prepare-LocalOtherVersion $state }
$shellCases["server-other-version-connects"] = { param($Shell) Invoke-OtherVersionConnects $Shell }
