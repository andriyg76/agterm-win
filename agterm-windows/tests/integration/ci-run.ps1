# run.ps1 on a GitHub-hosted Windows runner: clears the first-run privacy screen hosted images raise over the desktop,
# where screen snapshots catch it, then runs the cases with a sweeper that closes the screen if it comes back.
#   ci-run.ps1 -App <staged folder> -Results <dir> [-Cases <folder holding run.ps1>] [-Only <names>] [-Repeat <n>]
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Results,
    [string]$Cases = $PSScriptRoot,
    # comma-separated wildcard case names, all when empty; -Repeat runs them that many times, each in round-<n>
    [string]$Only = "",
    [ValidateRange(1, 50)][int]$Repeat = 1
)
$ErrorActionPreference = "Stop"

# the runner is SYSTEM, so the policy goes to every loaded profile, not only its own HKCU
$hives = @("HKLM:") + (Get-ChildItem Registry::HKEY_USERS | ? { $_.PSChildName -notmatch "_Classes$" } |
                       % { "Registry::HKEY_USERS\$($_.PSChildName)" })
foreach ($hive in $hives) {
    $key = "$hive\SOFTWARE\Policies\Microsoft\Windows\OOBE"
    New-Item -Force $key | Out-Null
    Set-ItemProperty $key DisablePrivacyExperience 1 -Type DWord
    if ($hive -ne "HKLM:") {
        $key = "$hive\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement"
        New-Item -Force $key | Out-Null
        Set-ItemProperty $key ScoobeSystemSettingEnabled 0 -Type DWord
    }
}

# windows-11-arm's TEMP is 8.3 (C:\Users\RUNNER~1\...), while a shell started there reports the long folder the cases
# compare with
Add-Type -Namespace Win32 -Name LongPath -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
public static extern uint GetLongPathName(string shortPath, System.Text.StringBuilder longPath, uint size);
'@
$long = [Text.StringBuilder]::new(1024)
if ([Win32.LongPath]::GetLongPathName($env:TEMP, $long, $long.Capacity)) { $env:TEMP = $env:TMP = $long.ToString() }

# a fail-fast (0xC0000409, #511) skips every in-process handler, so only WER LocalDumps catches it; WER reads the key at
# the crash, so it covers a server already running. The step's job could kill a crashing process without a report, so a
# probe fails fast in the same job first and says whether a dump can come at all.
$dumpsKey = "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps"
function Set-LocalDumps([string]$Exe, [string]$Folder, [int]$Type) {
    # New-Item -Force would empty a key that exists
    foreach ($key in $dumpsKey, "$dumpsKey\$Exe") { if (-not (Test-Path $key)) { New-Item $key | Out-Null } }
    Set-ItemProperty "$dumpsKey\$Exe" DumpFolder $Folder -Type ExpandString
    Set-ItemProperty "$dumpsKey\$Exe" DumpType $Type -Type DWord
    Set-ItemProperty "$dumpsKey\$Exe" DumpCount 5 -Type DWord
}
# a crash dialog would sit on the desktop the cases snapshot and hold the process until it closes
Set-ItemProperty (Split-Path $dumpsKey) DontShowUI 1 -Type DWord
# DumpCount counts a folder, so each program gets its own and many relay dumps cannot push out the server's;
# a relay's stacks suffice, a 160 MB full dump each would only swell the results
$dumps = Join-Path $Results "dumps"
@{ "agterm-server.exe" = 2; "agtermctl.exe" = 1 }.GetEnumerator() | % {
    $folder = Join-Path $dumps ($_.Key -replace '\.exe$')
    New-Item -ItemType Directory -Force $folder | Out-Null
    Set-LocalDumps $_.Key $folder $_.Value
}
$probeDir = Join-Path ([IO.Path]::GetTempPath()) "agterm-dump-probe"
Remove-Item -Recurse -Force $probeDir -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $probeDir | Out-Null
$probe = Join-Path $probeDir "agterm-dump-probe.exe"
# PowerShell 7's Add-Type builds no executable; Windows PowerShell's does
$build = "Add-Type -OutputType ConsoleApplication -OutputAssembly '$probe' -TypeDefinition 'public static class Probe {
    [System.Runtime.InteropServices.DllImport(""kernel32.dll"")] static extern void RaiseFailFastException(System.IntPtr r, System.IntPtr c, uint f);
    public static void Main() { RaiseFailFastException(System.IntPtr.Zero, System.IntPtr.Zero, 0); } }'"
powershell.exe -NoProfile -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($build)))
if (Test-Path $probe) {
    Set-LocalDumps "agterm-dump-probe.exe" $probeDir 1
    $exit = (Start-Process $probe -PassThru -Wait -WindowStyle Hidden).ExitCode
    $deadline = (Get-Date).AddSeconds(30)
    while (-not ($dump = Get-ChildItem $probeDir -Filter *.dmp) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
    if ($dump) { "crash dumps: the probe (exit 0x{0:X8}) left {1}; a crash dumps into {2}" -f $exit, $dump[0].Name, $dumps }
    else { "::warning::crash dumps: a fail-fast probe (exit 0x{0:X8}) left no dump in this job, so a crashing server will not either" -f $exit }
    Remove-Item -Recurse -Force "$dumpsKey\agterm-dump-probe.exe", $probeDir -ErrorAction SilentlyContinue
} else {
    "::warning::crash dumps: the probe did not build, so whether a dump can come is unknown"
}

# What held the desktop when input went astray (#818): a case that sends keys can only say its window had no focus, so a
# watcher logs every change of the foreground window and the input desktop to focus.log, which shows the window that
# took the keys. Each FAIL line saves the visible windows, front first, and a whole-screen shot to desktop/; run.ps1
# prints FAIL once the case has closed agterm, so that shows what is left behind, not the failure.
$deskType = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class CiDesk {
    delegate bool EnumProc(IntPtr window, IntPtr param);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr param);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, StringBuilder text, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr window, StringBuilder text, int size);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetUserObjectInformationW(IntPtr handle, int index, StringBuilder info, int size, out int needed);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);

    public static string Describe(IntPtr window) {
        if (window == IntPtr.Zero) return "none";
        uint pid;
        GetWindowThreadProcessId(window, out pid);
        string name = "?";
        try { name = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch { }
        var cls = new StringBuilder(256);
        GetClassNameW(window, cls, cls.Capacity);
        var title = new StringBuilder(256);
        GetWindowTextW(window, title, title.Capacity);
        Rect r;
        GetWindowRect(window, out r);
        int cloaked;
        // DWMWA_CLOAKED: a suspended UWP shell window reads visible yet shows nothing
        bool hidden = DwmGetWindowAttribute(window, 14, out cloaked, 4) == 0 && cloaked != 0;
        return String.Format("0x{0:X} {1}[{2}] class '{3}' title '{4}' at {5},{6} {7}x{8}{9}", window.ToInt64(), name, pid, cls,
            title, r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top, hidden ? " cloaked" : "");
    }

    public static List<string> Visible() {
        var list = new List<string>();
        EnumWindows((window, param) => {
            Rect r;
            if (IsWindowVisible(window) && !IsIconic(window) && GetWindowRect(window, out r) && r.Right > r.Left && r.Bottom > r.Top)
                list.Add(Describe(window));
            return list.Count < 60;
        }, IntPtr.Zero);
        return list;
    }

    // the desktop that takes input: Default, or Winlogon while the screen is locked or a UAC prompt shows
    public static string InputDesktop() {
        IntPtr desktop = OpenInputDesktop(0, false, 0x0001);
        if (desktop == IntPtr.Zero) return "unreadable (error " + Marshal.GetLastWin32Error() + ")";
        var name = new StringBuilder(256);
        int needed;
        GetUserObjectInformationW(desktop, 2, name, name.Capacity * 2, out needed);
        CloseDesktop(desktop);
        return name.ToString();
    }
}
'@
# the diagnostics must never fail the run they describe
$desktopNotes = $true
try {
    Add-Type -TypeDefinition $deskType
    Add-Type -AssemblyName System.Drawing, System.Windows.Forms
} catch {
    "::warning::desktop diagnostics are off: $($_.Exception.Message)"
    $desktopNotes = $false
}

function Save-Desktop([string]$Dir, [string]$Line) {
    if (-not $desktopNotes) { return }
    try { Write-Desktop $Dir $Line } catch { Write-Host "  desktop: not saved: $($_.Exception.Message)" }
}

function Write-Desktop([string]$Dir, [string]$Line) {
    $script:snapshots++
    $folder = Join-Path $Dir "desktop"
    New-Item -ItemType Directory -Force $folder | Out-Null
    $name = (($Line -replace '^FAIL (\S+).*', '$1') -replace '[^\w.-]', '_')
    $base = Join-Path $folder ("{0:D2}-{1}" -f $script:snapshots, $name)
    $front = [CiDesk]::Describe([CiDesk]::GetForegroundWindow())
    $desk = [CiDesk]::InputDesktop()
    @(("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $Line), "input desktop: $desk", "foreground: $front", "visible windows, front first:") +
        @([CiDesk]::Visible() | % { "  $_" }) | Set-Content "$base.txt" -Encoding UTF8
    try {
        $screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $bitmap = [System.Drawing.Bitmap]::new($screen.Width, $screen.Height)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($screen.Left, $screen.Top, 0, 0, $bitmap.Size)
        $bitmap.Save("$base.png", [System.Drawing.Imaging.ImageFormat]::Png)
        $graphics.Dispose()
        $bitmap.Dispose()
    } catch { Write-Host "  desktop: no screenshot: $($_.Exception.Message)" }
    Write-Host "  desktop after the failure ($desk): foreground $front; $(Split-Path -Leaf $base).txt/.png"
}

$focusLog = Join-Path $Results "focus.log"
New-Item -ItemType Directory -Force $Results | Out-Null
$watcher = Start-Job -ArgumentList $deskType, $focusLog {
    param($type, $log)
    Add-Type -TypeDefinition $type
    $last = $null
    while ($true) {
        $entry = "{0}: {1}" -f [CiDesk]::InputDesktop(), [CiDesk]::Describe([CiDesk]::GetForegroundWindow())
        if ($entry -ne $last) {
            $line = "{0:HH:mm:ss.fff} {1}" -f (Get-Date), $entry
            # who started a window that is not agterm's
            if ($entry -notmatch ' agterm\[' -and $entry -match '\[(\d+)\]') {
                $process = Get-CimInstance Win32_Process -Filter "ProcessId=$($Matches[1])" -ErrorAction SilentlyContinue
                if ($process) {
                    $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.ParentProcessId)" -ErrorAction SilentlyContinue
                    $line += "`n    command: $($process.CommandLine)`n    parent: $($parent.Name)[$($process.ParentProcessId)] $($parent.CommandLine)"
                }
            }
            $line | Add-Content $log -Encoding UTF8
            $last = $entry
        }
        Start-Sleep -Milliseconds 200
    }
}

# windows-11-arm has only the inbox wsl.exe stub, whose every call opens a `wsl --update` console (the runner's provjobd calls it too)
# (#818): procs.log names every process start with its parent chain, so a new caller shows
$procsLog = Join-Path $Results "procs.log"
$tracer = Start-Job -ArgumentList $procsLog {
    param($log)
    $names = @{}
    try { Register-CimIndicationEvent -Query "SELECT * FROM Win32_ProcessStartTrace" -SourceIdentifier start -ErrorAction Stop }
    catch { "::warning::no process start trace: $($_.Exception.Message)"; return }
    while ($true) {
        $event = Wait-Event -SourceIdentifier start
        Remove-Event -EventIdentifier $event.EventIdentifier
        $e = $event.SourceEventArgs.NewEvent
        $id = [int]$e.ProcessID; $parentId = [int]$e.ParentProcessID
        # a WMI query per start loads a runner the cases share, so only console programs get their command line
        $command = if ($e.ProcessName -match '^(wsl|conhost|OpenConsole|WindowsTerminal)') {
            (Get-CimInstance Win32_Process -Filter "ProcessId=$id" -ErrorAction SilentlyContinue).CommandLine
        }
        if (-not $names.ContainsKey($parentId)) {
            $parent = Get-Process -Id $parentId -ErrorAction SilentlyContinue
            $names[$parentId] = if ($parent) { "$($parent.ProcessName).exe[$parentId]" } else { "?[$parentId]" }
        }
        $names[$id] = "$($e.ProcessName)[$id] <- $($names[$parentId])"
        "{0:HH:mm:ss.fff} {1}`n    command: {2}" -f (Get-Date), $names[$id], $command | Add-Content $log -Encoding UTF8
    }
}

# the inbox wsl.exe stub answers every call, the runner's provjobd ones every ~30 s included, with a `wsl --update`
# console in front of agterm, so its keys go there (#818); the WSL package from microsoft/WSL's release replaces the stub
if (-not (Get-AppxPackage MicrosoftCorporationII.WindowsSubsystemForLinux -ErrorAction SilentlyContinue)) {
    try {
        $arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
        $headers = @{ "User-Agent" = "agterm-ci" }
        if ($env:GH_TOKEN) { $headers.Authorization = "Bearer $env:GH_TOKEN" }
        $release = Invoke-RestMethod "https://api.github.com/repos/microsoft/WSL/releases/latest" -Headers $headers
        $asset = $release.assets | ? name -like "*.$arch.msi" | Select-Object -First 1
        $msi = Join-Path $env:RUNNER_TEMP $asset.name
        Invoke-WebRequest $asset.browser_download_url -OutFile $msi -Headers @{ "User-Agent" = "agterm-ci" }
        $install = Start-Process msiexec.exe "/i `"$msi`" /qn /norestart /l*v `"$(Join-Path $Results 'wsl-install.log')`"" -Wait -PassThru
        "WSL $($release.tag_name) ($($asset.name)) install exited $($install.ExitCode)"
        $version = Start-Process wsl.exe "--version" -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $Results "wsl-version.txt")
        if (-not $version.WaitForExit(60000)) { $version.Kill(); "::warning::wsl --version did not finish in 60 s" }
        (Get-Content (Join-Path $Results "wsl-version.txt") -Raw -ErrorAction SilentlyContinue) -replace "`0", "" | Write-Host
    } catch { "::warning::the WSL package did not install: $($_.Exception.Message)" }
}

# whatever window sits behind agterm takes the foreground when an agterm window closes, and the case's next keys go there
# (#818). Nothing under test uses the screen's hosts, the image's open System Properties or a visible wsl.exe console,
# so they are closed on sight; the runner's own hosted-compute-agent console cannot close with the job alive, and is
# minimized instead.
$sweeper = Start-Job -ArgumentList $deskType {
    param($type)
    $minimize = $true
    try { Add-Type -TypeDefinition $type } catch { "::warning::the agent console stays: $($_.Exception.Message)"; $minimize = $false }
    while ($true) {
        if ($minimize) {
            Get-Process hosted-compute-agent -ErrorAction SilentlyContinue | ? MainWindowHandle -ne 0 |
                ? { -not [CiDesk]::IsIconic($_.MainWindowHandle) } | % {
                    [void][CiDesk]::ShowWindow($_.MainWindowHandle, 7)  # SW_SHOWMINNOACTIVE: activates nothing
                    "$(Get-Date -Format HH:mm:ss) minimized $($_.ProcessName) $($_.Id) '$($_.MainWindowTitle)'"
                }
        }
        @(Get-Process WWAHost, CloudExperienceHostBroker, SystemPropertiesPerformance -ErrorAction SilentlyContinue) +
            @(Get-Process wsl -ErrorAction SilentlyContinue | ? MainWindowHandle -ne 0) +
            @(Get-Process WindowsTerminal -ErrorAction SilentlyContinue | ? MainWindowTitle -like "*wsl.exe*") | % {
                "$(Get-Date -Format HH:mm:ss) closed $($_.ProcessName) $($_.Id) '$($_.MainWindowTitle)'"
                Stop-Process $_ -Force -ErrorAction SilentlyContinue
            }
        Start-Sleep -Seconds 2
    }
}
$filter = @{}
if ($Only.Trim()) { $filter.Case = @($Only -split "," | % { $_.Trim() } | ? { $_ }) }
$code = 0
try {
    for ($round = 1; $round -le $Repeat; $round++) {
        $out = $Results
        if ($Repeat -gt 1) {
            $out = Join-Path $Results "round-$round"
            Write-Host "round $round of $Repeat"
        }
        # Write-Host's stream joins the pipeline so a FAIL line is seen as the case reports it
        & (Join-Path $Cases "run.ps1") -App $App -Results $out @filter 6>&1 | % {
            Write-Host "$_"
            if ("$_" -like "FAIL *") { Save-Desktop $out "$_" }
        }
        if ($LASTEXITCODE) { $code = $LASTEXITCODE }
    }
} finally {
    Stop-Job $sweeper, $watcher, $tracer
    Receive-Job $sweeper | Write-Host
    Receive-Job $watcher | Write-Host
    Receive-Job $tracer | Write-Host
    Remove-Job $sweeper, $watcher, $tracer -Force
    # which programs held the foreground, and how often, without downloading focus.log
    if (Test-Path $focusLog) {
        $held = Get-Content $focusLog | % { if ($_ -match ': (?:0x\w+ (\S+)\[|(none))') { "$($Matches[1])$($Matches[2])" } } |
            Group-Object | Sort-Object Count -Descending | % { "$($_.Name) x$($_.Count)" }
        Write-Host "foreground changes by program: $($held -join ', ')"
    }
    # who started the console programs, grouped without pids
    if (Test-Path $procsLog) {
        Get-Content $procsLog | ? { $_ -match '^\S+ ((?:wsl|wslhost|wslservice|conhost|OpenConsole|WindowsTerminal)\S*\[.*)' } |
            % { $Matches[1] -replace '\[\d+\]', '' } | Group-Object | Sort-Object Count -Descending |
            % { Write-Host "started $($_.Count)x: $($_.Name)" }
    }
}
exit $code
