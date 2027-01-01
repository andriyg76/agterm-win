# Cases against the full window: each starts agterm-win with its own state directory, drives it with the staged
# agtermctl over that directory's control socket, reads the replies back, and stops the window. Dot-sourced by run.ps1,
# which owns $exe, $Results and the verdict printing; each case returns its failures.

$ctl = Join-Path (Split-Path $exe) "agtermctl.exe"
# the cases read what the app did in its log, which keeps only problems by default
$env:AGTERM_LOG_LEVEL = "trace"

# Snapshots go beside a case's results, which CI uploads as the integration-results artifact; one that fails only logs.
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermSnapshot {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr window, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
[AgtermSnapshot]::SetProcessDPIAware() | Out-Null

function Save-Bitmap([System.Drawing.Bitmap]$Bitmap, [string]$Path) {
    try { $Bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $Bitmap.Dispose() }
}

# Save-Snapshot draws the shell's window, or `$Window` when given, itself: PW_RENDERFULLCONTENT takes Direct2D's content
# even where something covers it.
function Save-Snapshot($Shell, [string]$Label, [IntPtr]$Window = [IntPtr]::Zero) {
    try {
        $window = $Window
        if ($window -eq [IntPtr]::Zero) {
            $Shell.Process.Refresh()
            $window = $Shell.Process.MainWindowHandle
        }
        if ($window -eq [IntPtr]::Zero) { return }
        $rect = New-Object AgtermSnapshot+Rect
        [AgtermSnapshot]::GetWindowRect($window, [ref]$rect) | Out-Null
        $bitmap = New-Object System.Drawing.Bitmap ([Math]::Max(1, $rect.Right - $rect.Left)), ([Math]::Max(1, $rect.Bottom - $rect.Top))
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $dc = $graphics.GetHdc()
        [AgtermSnapshot]::PrintWindow($window, $dc, 2) | Out-Null
        $graphics.ReleaseHdc($dc)
        $graphics.Dispose()
        Save-Bitmap $bitmap (Join-Path $Shell.Dir "$Label.png")
    } catch { Write-Host "snapshot $Label failed: $_" }
}

# Get-BarPixels hashes the left half of the native text page's bar as PrintWindow draws it, saved as $Label: a label drawn
# again must come back pixel for pixel, as GDI's stray box after a change did not (#862). Null without a native page.
function Get-BarPixels($Shell, [string]$Label) {
    $window = Get-ShellWindow $Shell
    $page = [AgtermWin32]::VisibleChildren($window, "agterm-text") | Select-Object -First 1
    if (-not $page) { return $null }
    $outer = New-Object AgtermSnapshot+Rect; $inner = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($window, [ref]$outer) | Out-Null; [AgtermSnapshot]::GetWindowRect($page, [ref]$inner) | Out-Null
    $scale = [AgtermWin32]::GetDpiForWindow($page) / 96.0
    $whole = New-Object System.Drawing.Bitmap ($outer.Right - $outer.Left), ($outer.Bottom - $outer.Top)
    $graphics = [System.Drawing.Graphics]::FromImage($whole)
    $dc = $graphics.GetHdc()
    [AgtermSnapshot]::PrintWindow($window, $dc, 2) | Out-Null
    $graphics.ReleaseHdc($dc); $graphics.Dispose()
    # off the page's 1 px edge, which its first paint can leave in the rule color
    $inset = [int][Math]::Ceiling(2 * $scale)
    $crop = [System.Drawing.Rectangle]::new($inner.Left - $outer.Left + $inset, $inner.Top - $outer.Top + $inset,
        [int](($inner.Right - $inner.Left) / 2) - $inset, [int](34 * $scale) - $inset)
    $bar = $whole.Clone($crop, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $whole.Dispose()
    $data = $bar.LockBits([System.Drawing.Rectangle]::new(0, 0, $bar.Width, $bar.Height), [System.Drawing.Imaging.ImageLockMode]::ReadOnly, $bar.PixelFormat)
    $bytes = New-Object byte[] ($data.Stride * $data.Height)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    $bar.UnlockBits($data)
    Save-Bitmap $bar (Join-Path $Shell.Dir "$Label.png")
    [Convert]::ToBase64String([System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes))
}

# Save-ScreenSnapshot takes the whole desktop, for what lies outside the window, a notification's banner.
function Save-ScreenSnapshot($Shell, [string]$Label) {
    try {
        $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bitmap.Size)
        $graphics.Dispose()
        Save-Bitmap $bitmap (Join-Path $Shell.Dir "$Label.png")
    } catch { Write-Host "screen snapshot $Label failed: $_" }
}

# every command but these reads changes what the window shows, so Invoke-Ctl snapshots the window after it
$readCommands = @("tree", "version", "text", "list", "result", "copy", "info", "read")
$stepShells = @{}

function Invoke-Ctl([string]$State, [string[]]$Arguments) {
    # Windows PowerShell 5.1 turns a native program's redirected stderr into errors, which run.ps1's Stop would throw
    $ErrorActionPreference = "Continue"
    $env:AGTERM_STATE_DIR = $State
    # agtermctl writes UTF-8, which PowerShell would decode in the console's code page: under a scheduled task that is
    # the OEM one, and a non-ASCII name in the reply came back garbled
    $encoding = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) } catch { }
    try { $out = (& $ctl @Arguments --json 2>&1 | Out-String).Trim() } finally {
        Remove-Item Env:AGTERM_STATE_DIR
        try { [Console]::OutputEncoding = $encoding } catch { }
    }
    $reply = try { $out | ConvertFrom-Json } catch { [pscustomobject]@{ ok = $false; error = $out } }
    $shell = $stepShells[$State]
    $first = [Array]::FindIndex([string[]]$Arguments, [Predicate[string]] { param($a) $a.StartsWith("-") })
    $words = @(if ($first -lt 0) { $Arguments } else { $Arguments | Select-Object -First $first }) | ? { $_ -match '^[a-z][a-z-]*$' }
    if ($shell -and $words -and -not ($words | ? { $readCommands -contains $_ })) {
        $shell.Step++
        Start-Sleep -Milliseconds 250
        Save-Snapshot $shell ("{0:d2}-{1}" -f $shell.Step, ($words -join "-"))
        if ($StepSeconds) { Start-Sleep -Milliseconds ([int]($StepSeconds * 1000)) }
    }
    $reply
}

function Wait-Until([scriptblock]$Condition, [int]$Seconds = 20) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $value = & $Condition
        if ($value) { return $value }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    $null
}

# Set-ReplaceServerUpdates keeps the server version question (#333) out of test runs: a server of another version is
# replaced, unless the case's own native.json chose a mode or is one a case broke on purpose
function Set-ReplaceServerUpdates([string]$State) {
    $path = Join-Path $State "native.json"
    $settings = if (Test-Path $path) { try { [IO.File]::ReadAllText($path) | ConvertFrom-Json } catch { return } } else { [pscustomobject]@{} }
    if (-not $settings.general) { $settings | Add-Member general ([pscustomobject]@{}) -Force }
    if ($settings.general.serverUpdates) { return }
    $settings.general | Add-Member serverUpdates "replace" -Force
    [IO.File]::WriteAllText($path, ($settings | ConvertTo-Json -Depth 32))
}

# Start-Shell launches the window on a fresh state directory, after `$Prepare` seeds it, with `$Launch`'s arguments, and
# waits for its socket unless `$Launch` says the case does: a modal dialog at launch holds every control request.
# `$Launch.Environment` maps the state directory to variables set for the launch only.
# Format-Remote is one remotes.conf record, `cmd` (a whole command) unless `$Kind` names another type; the value is a
# TOML literal string, which keeps its backslashes as written.
function Format-Remote([string]$Name, [string]$Value, [string]$Kind = "cmd") { "`n[remote.$Name]`n$Kind = '$Value'" }

function Start-Shell([string]$Name, [scriptblock]$Prepare, $Launch) {
    $dir = Join-Path $Results $Name
    $state = Join-Path $dir "state"
    New-Item -ItemType Directory -Force $state | Out-Null
    if ($Prepare) { & $Prepare $state }
    Set-ReplaceServerUpdates $state
    $env:AGTERM_STATE_DIR = $state
    $environment = if ($Launch.Environment) { & $Launch.Environment $state } else { @{} }
    # what the run set (AGTERM_LOG_LEVEL=trace) comes back after the launch, so one case's launch never changes the next's
    $saved = @{}
    foreach ($name in $environment.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name); Set-Item "Env:$name" $environment[$name] }
    try {
        $style = if ($Launch.Minimized) { "Minimized" } else { "Normal" }
        $process = if ($Launch.Arguments) { Start-Process -FilePath $exe -ArgumentList $Launch.Arguments -WindowStyle $style -PassThru }
                   else { Start-Process -FilePath $exe -WindowStyle $style -PassThru }
    } finally {
        Remove-Item Env:AGTERM_STATE_DIR
        foreach ($name in $environment.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    }
    $ready = if ($Launch.CaseWaits) { $true } else { Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30 }
    $shell = [pscustomobject]@{ Dir = $dir; State = $state; Process = $process; Ready = [bool]$ready; Step = 0 }
    $stepShells[$state] = $shell
    $shell
}

function Stop-Shell($Shell) {
    $stepShells.Remove($Shell.State)
    Stop-Process -Id $Shell.Process.Id -Force -ErrorAction SilentlyContinue
    $Shell.Process.WaitForExit(10000) | Out-Null
}

# Get-Node finds a session in the local window's tree, else in a server window's, which bare tree leaves out.
function Get-Node([string]$State, [string]$Id) {
    $tree = Invoke-Ctl $State @("tree")
    if (-not $tree.ok) { return $null }
    $node = $tree.result.tree.workspaces | % { $_.sessions } | ? { $_.id -eq $Id } | Select-Object -First 1
    if ($node) { return $node }
    foreach ($window in @((Invoke-Ctl $State @("window", "list")).result.windows | ? { $_.remote })) {
        $node = (Invoke-Ctl $State @("tree", "--window", $window.id)).result.tree.workspaces | % { $_.sessions } | ? { $_.id -eq $Id } |
            Select-Object -First 1
        if ($node) { return $node }
    }
}

# Get-PageFault is the state and error of session $Id's page, for a case's "never loaded" failure
function Get-PageFault([string]$State, [string]$Id) {
    $page = @((Get-Node $State $Id).htmlOverlays)[0]
    if (-not $page) { return " (no page in the tree)" }
    " (state $($page.state), error $(if ($page.error) { $page.error } else { 'none' }))"
}

function New-PowerShellSession([string]$State, [string[]]$Extra = @()) {
    $reply = Invoke-Ctl $State (@("session", "new", "--command", "powershell.exe -NoLogo -NoProfile") + $Extra)
    if ($reply.ok) { $reply.result.id } else { $null }
}

# a prompt comes up once PowerShell has run the integration's prompt, which reports the folder
# ConvertTo-WirePath is `C:\x` as the control API reports it, `/C:/x` (#629).
function ConvertTo-WirePath([string]$Path) {
    if ($Path -match '^[A-Za-z]:') { "/" + $Path.Replace("\", "/") } else { $Path.Replace("\", "/") }
}

function Wait-Prompt([string]$State, [string]$Id) {
    Wait-Until { (Get-Node $State $Id).cwd } 30
}

$shellCases = [ordered]@{
    # the name follows the folder the shell reports with OSC 9;9; a rename pins one; a blank rename restores the folder's
    "session-name" = {
        param($Shell)
        $state = $Shell.State
        $id = New-PowerShellSession $state
        if (-not $id) { return @("session new failed") }
        if (-not (Wait-Prompt $state $id)) { return @("the shell never reported a folder: $((Get-Node $state $id) | ConvertTo-Json -Compress)") }
        Invoke-Ctl $state @("session", "type", "--target", $id, "cd C:\Windows`r") | Out-Null
        $failures = @()
        $node = Wait-Until { $n = Get-Node $state $id; if ($n.name -eq "Windows") { $n } }
        if (-not $node) { $failures += "name after cd is '$((Get-Node $state $id).name)', not 'Windows'" }
        elseif ($node.cwd -ne "/C:/Windows") { $failures += "cwd is '$($node.cwd)'" }
        Save-Snapshot $Shell "after-cd"
        Invoke-Ctl $state @("session", "rename", "--target", $id, "logs") | Out-Null
        if ((Get-Node $state $id).name -ne "logs") { $failures += "rename to 'logs' did not stick" }
        Invoke-Ctl $state @("session", "rename", "--target", $id, " ") | Out-Null
        if ((Get-Node $state $id).name -ne "Windows") { $failures += "a blank rename left '$((Get-Node $state $id).name)'" }
        $failures
    }

    # session new --cwd starts the shell there, which names the session after it
    "session-cwd" = {
        param($Shell)
        $state = $Shell.State
        $id = New-PowerShellSession $state @("--cwd", "C:\Windows\System32")
        if (-not $id) { return @("session new failed") }
        $node = Wait-Until { $n = Get-Node $state $id; if ($n.cwd -eq "/C:/Windows/System32") { $n } } 30
        if (-not $node) { return @("cwd is '$((Get-Node $state $id).cwd)', not /C:/Windows/System32") }
        if ($node.name -ne "System32") { @("name is '$($node.name)', not System32") }
    }

    # notify and a program's OSC 9 count on a session out of view; selecting it clears the count
    "notifications" = {
        param($Shell)
        $state = $Shell.State
        $shown = New-PowerShellSession $state
        $background = New-PowerShellSession $state @("--no-select")
        if (-not $shown -or -not $background) { return @("session new failed") }
        $failures = @()
        $reply = Invoke-Ctl $state @("notify", "--target", $background, "built")
        if (-not $reply.ok -or $reply.result.text) { $failures += "notify replied $($reply | ConvertTo-Json -Compress)" }
        if (-not (Wait-Until { (Get-Node $state $background).unseen -eq 1 })) {
            $failures += "unseen after notify is '$((Get-Node $state $background).unseen)', not 1"
        }
        # a banner slides in over a second or so
        Start-Sleep -Seconds 2
        Save-ScreenSnapshot $Shell "notify-banner"
        Save-Snapshot $Shell "notify-count"
        if (Wait-Prompt $state $background) {
            Invoke-Ctl $state @("session", "type", "--target", $background, ('[Console]::Write("$([char]27)]9;osc-note$([char]7)")' + "`r")) | Out-Null
            if (-not (Wait-Until { (Get-Node $state $background).unseen -eq 2 })) {
                $failures += "OSC 9 did not count: unseen is '$((Get-Node $state $background).unseen)'"
            }
        } else {
            $failures += "the background shell never reached its prompt"
        }
        Invoke-Ctl $state @("session", "select", "--target", $background) | Out-Null
        if ((Get-Node $state $background).unseen) { $failures += "selecting the session left unseen '$((Get-Node $state $background).unseen)'" }
        $failures
    }

    # with banners off, notify says so instead of a plain ok
    "notify-banners-off" = {
        param($Shell)
        $id = New-PowerShellSession $Shell.State
        if (-not $id) { return @("session new failed") }
        $reply = Invoke-Ctl $Shell.State @("notify", "--target", $id, "built")
        if (-not $reply.ok -or "$($reply.result.text)" -notmatch "is off") { @("notify replied $($reply | ConvertTo-Json -Compress)") }
    }

    # theme set takes a bundled theme, reads it back, saves it, refuses an unknown one, and resets bare
    "theme" = {
        param($Shell)
        $state = $Shell.State
        $failures = @()
        $list = Invoke-Ctl $state @("theme", "list")
        if (-not ($list.result.themes -contains "Dracula")) { $failures += "theme list lacks Dracula: $($list | ConvertTo-Json -Compress)" }
        $set = Invoke-Ctl $state @("theme", "set", "Dracula")
        if ($set.result.theme -ne "Dracula") { $failures += "theme set replied $($set | ConvertTo-Json -Compress)" }
        $id = New-PowerShellSession $state
        if ($id -and (Wait-Prompt $state $id)) {
            Invoke-Ctl $state @("session", "type", "--target", $id, ('Write-Host "palette" -NoNewline; 0..15 | % { Write-Host " $_ " -BackgroundColor ([ConsoleColor]$_) -NoNewline }; ""' + "`r")) | Out-Null
            Start-Sleep -Seconds 1
        }
        Save-Snapshot $Shell "dracula"
        foreach ($nordic in "Nordic Light", "Nordic Dark", "Nordic Blue Light", "Nordic Blue Dark") {
            $reply = Invoke-Ctl $state @("theme", "set", $nordic)
            if ($reply.result.theme -ne $nordic) { $failures += "$nordic replied $($reply | ConvertTo-Json -Compress)" }
        }
        Invoke-Ctl $state @("theme", "set", "Nordic Light") | Out-Null
        Start-Sleep -Milliseconds 500
        Save-Snapshot $Shell "nordic-light"
        Invoke-Ctl $state @("theme", "set", "Dracula") | Out-Null
        $saved = Get-Content (Join-Path $state "native.json") -Raw | ConvertFrom-Json
        if ($saved.appearance.theme -ne "Dracula") { $failures += "native.json keeps theme '$($saved.appearance.theme)'" }
        $missing = Invoke-Ctl $state @("theme", "set", "No Such Theme")
        if ($missing.ok -or $missing.error -ne "unknown theme: No Such Theme") { $failures += "an unknown theme replied $($missing | ConvertTo-Json -Compress)" }
        $reset = Invoke-Ctl $state @("theme", "set")
        if (-not $reset.ok -or $reset.result.theme) { $failures += "a bare theme set replied $($reset | ConvertTo-Json -Compress)" }
        $failures
    }

    # keymap.conf rebinds a built-in; a reload reports a line agterm-win cannot run
    "keymap" = {
        param($Shell)
        $state = $Shell.State
        $failures = @()
        $list = Invoke-Ctl $state @("keymap", "list")
        $chord = ($list.result.keymap.actions | ? { $_.action -eq "new_session" }).chord
        if ($chord -ne "ctrl+opt+t") { $failures += "new_session is '$chord', not ctrl+opt+t" }
        Add-Content (Join-Path $state "config\keymap.conf") "map ctrl+alt+d toggle_sidebar`nmap ctrl+alt+f select_theme"
        $reload = Invoke-Ctl $state @("keymap", "reload")
        if (-not $reload.ok -or $reload.result.count -lt 1) { $failures += "keymap reload replied $($reload | ConvertTo-Json -Compress)" }
        $keymap = (Invoke-Ctl $state @("keymap", "list")).result.keymap
        $sidebarChord = ($keymap.actions | ? { $_.action -eq "toggle_sidebar" }).chord
        if ($sidebarChord -ne "ctrl+opt+d") { $failures += "toggle_sidebar is '$sidebarChord', not ctrl+opt+d" }
        $messages = $keymap.diagnostics.message
        if (-not ($messages -contains "'select_theme' is not available on Windows")) { $failures += "diagnostics are $($messages -join ' | ')" }
        $failures
    }
}

. (Join-Path $PSScriptRoot "ctl-connect-cases.ps1")
. (Join-Path $PSScriptRoot "title-bar-cases.ps1")
. (Join-Path $PSScriptRoot "sidebar-menu-cases.ps1")
. (Join-Path $PSScriptRoot "sidebar-icons-cases.ps1")
. (Join-Path $PSScriptRoot "palette-cases.ps1")
. (Join-Path $PSScriptRoot "recent-cases.ps1")
. (Join-Path $PSScriptRoot "session-switcher-cases.ps1")
. (Join-Path $PSScriptRoot "duplicate-cases.ps1")
. (Join-Path $PSScriptRoot "attention-cases.ps1")
. (Join-Path $PSScriptRoot "clear-status-cases.ps1")
. (Join-Path $PSScriptRoot "pick-ask-cases.ps1")
. (Join-Path $PSScriptRoot "settings-cases.ps1")
. (Join-Path $PSScriptRoot "toolbar-mode-cases.ps1")
. (Join-Path $PSScriptRoot "clipboard-cases.ps1")
. (Join-Path $PSScriptRoot "surface-io-cases.ps1")
. (Join-Path $PSScriptRoot "paste-transfer-cases.ps1")
. (Join-Path $PSScriptRoot "panes-cases.ps1")
. (Join-Path $PSScriptRoot "sidebar-resize-cases.ps1")
. (Join-Path $PSScriptRoot "agent-status-cases.ps1")
. (Join-Path $PSScriptRoot "message-cases.ps1")
. (Join-Path $PSScriptRoot "window-cases.ps1")

# seeds a case's state directory before its window starts; a keymap problem at launch would open a message box
$shellPreparations = @{
    "notify-banners-off" = { param($state) Set-Content (Join-Path $state "native.json") '{"notifications": {"banners": false}}' }
    "keymap" = {
        param($state)
        New-Item -ItemType Directory -Force (Join-Path $state "config") | Out-Null
        Set-Content (Join-Path $state "config\keymap.conf") "map ctrl+alt+t new_session"
    }
}
# what a case's window is started with, when not the bare window
$shellLaunches = @{}
# $shellOnRequest names the cases a wildcard never picks: they run only when named in full (-Case, -Only, gate -Cases),
# as the localized ones are, which photograph a language for review rather than gate every change
$shellOnRequest = [System.Collections.Generic.HashSet[string]]::new()
. (Join-Path $PSScriptRoot "welcome-cases.ps1")
. (Join-Path $PSScriptRoot "attention-windows-cases.ps1")
# a case's own time limit, when not $ShellCaseSeconds, and what it removes after its window stops, whether it ran or not
$shellCaseLimits = @{}
$shellTeardowns = @{}

. (Join-Path $PSScriptRoot "wsl-cases.ps1")
. (Join-Path $PSScriptRoot "docker-remote-cases.ps1")
. (Join-Path $PSScriptRoot "askpass-cases.ps1")
. (Join-Path $PSScriptRoot "docker-linux-cases.ps1")
. (Join-Path $PSScriptRoot "edit-remotes-cases.ps1")
. (Join-Path $PSScriptRoot "remotes-conf-cases.ps1")
. (Join-Path $PSScriptRoot "remote-setup-cases.ps1")
. (Join-Path $PSScriptRoot "server-version-cases.ps1")
. (Join-Path $PSScriptRoot "wsl-sim-cases.ps1")
. (Join-Path $PSScriptRoot "overlay-cases.ps1")
. (Join-Path $PSScriptRoot "text-page-cases.ps1")
. (Join-Path $PSScriptRoot "markdown-page-cases.ps1")
. (Join-Path $PSScriptRoot "review-cases.ps1")
# after $shellPreparations and $shellTeardowns, which it fills
. (Join-Path $PSScriptRoot "live-reset-cases.ps1")
. (Join-Path $PSScriptRoot "unreadable-settings-cases.ps1")
. (Join-Path $PSScriptRoot "zmx-origin-cases.ps1")
. (Join-Path $PSScriptRoot "session-lead-cases.ps1")
# after palette-cases.ps1, whose helpers it uses, and after $shellPreparations, which it fills
. (Join-Path $PSScriptRoot "custom-commands-cases.ps1")
# after $shellPreparations, which they fill
. (Join-Path $PSScriptRoot "sidebar-chevrons-cases.ps1")
. (Join-Path $PSScriptRoot "sidebar-own-cases.ps1")
. (Join-Path $PSScriptRoot "sidebar-panel-cases.ps1")
. (Join-Path $PSScriptRoot "snooze-cases.ps1")
. (Join-Path $PSScriptRoot "session-history-cases.ps1")
. (Join-Path $PSScriptRoot "updates-cases.ps1")
. (Join-Path $PSScriptRoot "modal-cases.ps1")
. (Join-Path $PSScriptRoot "log-level-cases.ps1")
. (Join-Path $PSScriptRoot "saved-environment-cases.ps1")
. (Join-Path $PSScriptRoot "restore-cases.ps1")
. (Join-Path $PSScriptRoot "live-cases.ps1")
. (Join-Path $PSScriptRoot "key-mapping-cases.ps1")
. (Join-Path $PSScriptRoot "ghostty-conf-cases.ps1")
. (Join-Path $PSScriptRoot "hooks-cases.ps1")
. (Join-Path $PSScriptRoot "link-open-cases.ps1")
. (Join-Path $PSScriptRoot "ssh-link-cases.ps1")
. (Join-Path $PSScriptRoot "default-terminal-cases.ps1")
. (Join-Path $PSScriptRoot "page-session-cases.ps1")
# after settings, palette and title-bar cases, whose helpers it uses
. (Join-Path $PSScriptRoot "localized-cases.ps1")
. (Join-Path $PSScriptRoot "background-cases.ps1")
. (Join-Path $PSScriptRoot "browser-clear-cases.ps1")
. (Join-Path $PSScriptRoot "progress-cases.ps1")
. (Join-Path $PSScriptRoot "local-server-cases.ps1")
. (Join-Path $PSScriptRoot "perf-counters-cases.ps1")
. (Join-Path $PSScriptRoot "server-panes-cases.ps1")
. (Join-Path $PSScriptRoot "server-twin-cases.ps1")
. (Join-Path $PSScriptRoot "server-attach-cases.ps1")
. (Join-Path $PSScriptRoot "local-server-version-cases.ps1")
. (Join-Path $PSScriptRoot "server-presentation-cases.ps1")
. (Join-Path $PSScriptRoot "server-click-cases.ps1")
. (Join-Path $PSScriptRoot "server-agent-pause-cases.ps1")
. (Join-Path $PSScriptRoot "server-panel-cases.ps1")
. (Join-Path $PSScriptRoot "server-filter-cases.ps1")
. (Join-Path $PSScriptRoot "default-folder-cases.ps1")
. (Join-Path $PSScriptRoot "command-coverage-cases.ps1")
. (Join-Path $PSScriptRoot "phone-cases.ps1")
. (Join-Path $PSScriptRoot "remote-open-cases.ps1")
. (Join-Path $PSScriptRoot "remote-list-cases.ps1")
. (Join-Path $PSScriptRoot "jump-list-cases.ps1")

# Note marks a step in the log, so a case that stops shows where.
function Note([string]$Text) { Write-Host ("  {0:HH:mm:ss} {1}" -f (Get-Date), $Text) }
# Skip-Step leaves a step of a running case unrun, which the runner reports as a SKIP line beside the case's verdict
function Skip-Step([string]$Reason) { $script:stepSkips += $Reason; Note "skipped: $Reason" }

# A window that stops answering blocks SendMessage, PrintWindow and agtermctl for good, so a watchdog process stops
# it after $ShellCaseSeconds: every blocked call then returns and the case fails instead of hanging the run.
$ShellCaseSeconds = 180

function Invoke-ShellCase([string]$Name) {
    $shell = Start-Shell $Name $shellPreparations[$Name] $shellLaunches[$Name]
    Note "$Name started"
    $limit = if ($shellCaseLimits[$Name]) { $shellCaseLimits[$Name] } else { $ShellCaseSeconds }
    $watchdog = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList @("-NoProfile", "-Command",
        "Start-Sleep -Seconds $limit; Stop-Process -Id $($shell.Process.Id) -Force -ErrorAction SilentlyContinue")
    $started = Get-Date
    try {
        $failures = if ($shell.Ready) { @(& $shellCases[$Name] $shell) } else { @("the control socket did not answer within 30 s") }
    } catch {
        # a case's own script error fails that case, with where it stopped, and the run goes on
        $failures = @("script error at $(Split-Path -Leaf $_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)")
    } finally {
        Save-Snapshot $shell "final"
        Stop-Process -Id $watchdog.Id -Force -ErrorAction SilentlyContinue
        Stop-Shell $shell
        if ($shellTeardowns[$Name]) { & $shellTeardowns[$Name] $shell }
    }
    if (((Get-Date) - $started).TotalSeconds -ge $limit) { $failures += "the case did not finish within $limit s; the window was stopped" }
    if (@($failures | ? { $_ }).Count -gt 0) {
        # the app's own account of the case, since CI's uploaded results are not always at hand
        $logFile = Join-Path $shell.State "agterm-win.log"
        if (Test-Path $logFile) { Get-Content $logFile -Tail 25 | % { Write-Host "    log: $_" } }
    }
    $crash = Join-Path $shell.State "crash.log"
    if (Test-Path $crash) { $failures += "crash: " + (Get-Content $crash -Raw).Trim() }
    @($failures | ? { $_ })
}
. (Join-Path $PSScriptRoot "sidebar-projection-cases.ps1")
. (Join-Path $PSScriptRoot "insert-cases.ps1")
. (Join-Path $PSScriptRoot "visible-steps-cases.ps1")
. (Join-Path $PSScriptRoot "held-keys-cases.ps1")
. (Join-Path $PSScriptRoot "ask-front-cases.ps1")
