# Text and log pages (#862): the native renderer and the WebView2 one show the same file the same way. The renderer is
# the one AGTERM_TEXT_RENDERER names in the environment the case's app inherits.

# Write-Parity records what the model reads back from the page at a step, for the parity check that runs the case under
# both renderers and compares the two records line by line (AGTERM_TEXT_PARITY names the folder)
function Write-Parity($state, $id, $renderer, $step) {
    if (-not $env:AGTERM_TEXT_PARITY) { return }
    $node = (Get-Node $state $id).htmlOverlays | Select-Object -First 1
    # keys sorted, as each app process orders them its own way, and the file by name, as each renderer has its folder
    $sorted = {
        param($value)
        if ($value -isnot [System.Management.Automation.PSCustomObject]) { return $value }
        $ordered = [ordered]@{}
        foreach ($name in ($value.PSObject.Properties.Name | Sort-Object)) {
            $ordered[$name] = if ($name -eq "file") { Split-Path -Leaf $value.$name } else { & $sorted $value.$name }
        }
        [pscustomobject]$ordered
    }
    $line = "$step $(if ($node) { & $sorted $node.text | ConvertTo-Json -Compress -Depth 6 } else { 'closed' })"
    Add-Content -Path (Join-Path $env:AGTERM_TEXT_PARITY "$renderer.txt") -Value $line -Encoding utf8
}

# a source file opened at a line, and a log: each page loads, shows its text, and is shot for review
$shellCases["text-page-shot"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $renderer = if ($env:AGTERM_TEXT_RENDERER) { $env:AGTERM_TEXT_RENDERER } else { "default" }
    $source = Join-Path $Shell.Dir "OverlayPage.swift"
    Copy-Item (Join-Path $PSScriptRoot "..\..\Sources\agterm\OverlayPage.swift") $source
    $log = Join-Path $Shell.Dir "build.log"
    # every tenth line carries SGR colors, which both renderers draw and neither shows as escapes
    $e = [char]27
    Set-Content -Path $log -Encoding utf8 -Value (1..60 | % {
        if ($_ % 10) { "$(Get-Date -Format HH:mm:ss) step $_ of 60: compiling module $_" }
        else { "$(Get-Date -Format HH:mm:ss) step $_ of 60: $e[1;33mwarning$e[0m module $_ $e[32mok$e[0m $e[38;5;208mcached$e[0m" } })
    $failures = @()
    foreach ($page in @(@("source", @("--text", $source, "--line", "40")), @("log", @("--text", $log)))) {
        $name, $arguments = $page
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $open = Invoke-Ctl $state (@("session", "overlay", "open") + $arguments + @("--target", $id))
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the $name page never loaded: $($open | ConvertTo-Json -Compress)"; continue }
        Write-Host "text-page-shot: $renderer $name loaded in $([int]$clock.Elapsed.TotalMilliseconds) ms"
        Start-Sleep -Milliseconds 600
        Save-Snapshot $Shell "text-$renderer-$name"
        Write-Parity $state $id $renderer "$name-loaded"
        if ($name -eq "source" -and $renderer -eq "native") { $failures += Test-TextAccess $Shell }
        if ($name -eq "source") { $failures += Test-TextFind $Shell $id $renderer }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    if ($renderer -eq "native") { foreach ($move in "wheel", "pagedown", "resize") { $failures += Test-TextHold $Shell $id $source $move } }
    $failures + (Test-TextFollow $Shell $id $renderer $log) + (Test-TextExpand $Shell $id $renderer)
}

# the page holds a centred --line against a layout that snaps it back; the user's first wheel or PageDown ends that hold,
# so the view stays where the user put it and never jumps back to the centred line; a new window size before any of them
# keeps the line in view, centred for the new height, and the view still at once
function Test-TextHold($Shell, $id, $file, $move) {
    $state = $Shell.State
    if (-not ('AgtermWheel' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AgtermWheel {
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
    public static void Down(int x, int y) { SetCursorPos(x, y); mouse_event(0x0800, 0, 0, -120, UIntPtr.Zero); }
}
"@
    }
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $file, "--line", "40", "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the $move hold page never loaded") }
    $window = Get-ShellWindow $Shell
    $failures = @()
    try {
        if (-not (Bring-Front $window)) { return @("could not bring the window forward for the $move hold") }
        $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
        $document = [System.Windows.Automation.AutomationElement]::FromHandle($window).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::IsTextPatternAvailableProperty, $true)))
        $pattern = $null
        if (-not $frame -or -not $document -or -not $document.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$pattern)) {
            return @("the $move hold found no page frame or TextPattern")
        }
        $topLine = { (($pattern.GetVisibleRanges() | % { $_.GetText(-1) }) -join "" -split "\r?\n|\r" | Where-Object { $_.Trim() } | Select-Object -First 1) }
        $before = & $topLine
        $bounds = New-Object AgtermSnapshot+Rect
        [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
        if ($move -eq "resize") {
            $node = @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1
            $was = $node.geometry
            if (-not $was) { return @("the resize hold read no window geometry") }
            $resized = Invoke-Ctl $state @("window", "resize", $node.id, "--width", "$($was.width)", "--height", "$([int]($was.height - 160))")
            try {
                if (-not $resized.ok) { return @("the resize hold's window resize replied $($resized | ConvertTo-Json -Compress)") }
                Start-Sleep -Milliseconds 300
                $line40 = (Get-Content $file)[39].Trim()
                $tops = @(); $inView = $true
                foreach ($sample in 1..16) {
                    Start-Sleep -Milliseconds 100
                    $visible = ($pattern.GetVisibleRanges() | % { $_.GetText(-1) }) -join ""
                    if (-not $visible.Contains($line40)) { $inView = $false }
                    $tops += & $topLine
                }
                $distinct = @($tops | Select-Object -Unique)
                Write-Host "text-page-shot: native resize after --line 40: line 40 in view $inView, $($distinct.Count) top(s) in 1.5 s"
                if (-not $inView) { $failures += "after a resize at --line 40 line 40 left the view" }
                if ($distinct.Count -gt 1) { $failures += "the view moved for 1.5 s after a resize at --line 40: '$($distinct -join "', '")'" }
            } finally {
                Invoke-Ctl $state @("window", "resize", $node.id, "--width", "$($was.width)", "--height", "$($was.height)") | Out-Null
            }
            return $failures
        }
        if ($move -eq "wheel") { [AgtermWheel]::Down([int](($bounds.Left + $bounds.Right) / 2), [int](($bounds.Top + $bounds.Bottom) / 2)) }
        else { [AgtermInput]::Press(0x22) }
        # a wheel notch scrolls smoothly, so the top may go on down for a moment; a jump back is a top above one seen before
        $lines = @(Get-Content $file)
        $lineOf = { param($text) for ($at = 0; $at -lt $lines.Count; $at++) { if ($lines[$at].TrimEnd() -eq "$text".TrimEnd()) { return $at + 1 } }; 0 }
        $start = & $lineOf $before
        $tops = @()
        foreach ($sample in 1..16) { Start-Sleep -Milliseconds 100; $tops += & $lineOf (& $topLine) }
        Write-Host "text-page-shot: native $move after --line 40: top line $start, then $($tops -join ', ')"
        $back = $false
        for ($at = 1; $at -lt $tops.Count; $at++) { if ($tops[$at] -lt $tops[$at - 1]) { $back = $true } }
        if (-not $start -or ($tops | Where-Object { -not $_ })) { $failures += "the $move hold could not place the top line in the file" }
        elseif ($tops[-1] -le $start) { $failures += "the $move after --line 40 did not move the view down: top line $start, then $($tops -join ', ')" }
        elseif ($back) { $failures += "the view jumped back after the ${move}: top line $start, then $($tops -join ', ')" }
    } finally {
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# the bar's search through control and through the page's own Find, and Wrap: the same read-back from both renderers
function Test-TextFind($Shell, $id, $renderer) {
    $state = $Shell.State
    $failures = @()
    $text = { (Get-Node $state $id).htmlOverlays[0].text }
    $search = Invoke-Ctl $state @("session", "overlay", "search", "func", "--target", $id)
    if (-not $search.ok) { $failures += "search replied $($search | ConvertTo-Json -Compress)" }
    $found = Wait-Until { $t = & $text; if ($t.search.matches -gt 0) { $t.search } } 15
    if (-not $found -or $found.matches -lt 10) { $failures += "the search read back $(& $text | ConvertTo-Json -Compress)" }
    $next = Invoke-Ctl $state @("session", "overlay", "search", "--next", "--target", $id)
    if ($next.result.text -notmatch "^\d+ of $($found.matches)$") { $failures += "search next replied $($next | ConvertTo-Json -Compress)" }
    # both renderers open the file at the same line, so the match a fresh query picks and the next one are the same
    Write-Host "text-page-shot: $renderer search picked $($found.current) of $($found.matches), next $($next.result.text)"
    Write-Parity $state $id $renderer "search-next"
    if ($found.current -ne 3) { $failures += "a fresh search picked match $($found.current), not 3, the first whose line is wholly below the bar with line 40 centred as text.js centres it" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "text-$renderer-search"
    $wrapBar = Get-BarPixels $Shell "text-$renderer-bar-wrap-off"
    $wrap = Invoke-Ctl $state @("session", "overlay", "wrap", "on", "--target", $id)
    if ($wrap.result.text -ne "wrapped" -or -not (& $text).wrap) { $failures += "wrap replied $($wrap | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "text-$renderer-wrap"
    Write-Parity $state $id $renderer "wrap-on"
    Invoke-Ctl $state @("session", "overlay", "wrap", "off", "--target", $id) | Out-Null
    if ($wrapBar) {
        Start-Sleep -Milliseconds 300
        $again = Get-BarPixels $Shell "text-$renderer-bar-wrap-off-again"
        Write-Host "text-page-shot: $renderer Wrap: off after on and off the same as before: $($again -eq $wrapBar)"
        if ($again -ne $wrapBar) { $failures += "the bar with Wrap: off drew differently after Wrap went on and off" }
    }

    # Ctrl+F gives the page's Find the keys, and Esc there empties the search without closing the page
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return $failures + @("could not bring the window forward for real input") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return $failures + @("no visible page frame") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 300
    # keys typed while another window holds the foreground reach nothing, which would read as the page losing them
    if (-not ('AgtermForeground' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public static class AgtermForeground {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder name, int size);
    public static string Describe() {
        IntPtr window = GetForegroundWindow();
        if (window == IntPtr.Zero) return "no window";
        var name = new StringBuilder(128); GetClassName(window, name, 128);
        uint pid; GetWindowThreadProcessId(window, out pid);
        string process; try { process = Process.GetProcessById((int)pid).ProcessName; } catch { process = "pid " + pid; }
        return name + " of " + process;
    }
}
"@
    }
    if ([AgtermForeground]::GetForegroundWindow() -ne $window) {
        $failures += "after the click on the page the foreground is $([AgtermForeground]::Describe()), so Ctrl+F was not typed"
    } else {
        [AgtermInput]::Chord([byte]0x46, $false, $false)
        foreach ($key in [byte[]](0x50, 0x41, 0x47, 0x45)) { [AgtermInput]::Press($key) }
        if (-not (Wait-Until { (& $text).search.query -eq "page" } 10)) {
            $failures += "typing after Ctrl+F left the search $(& $text | ConvertTo-Json -Compress) (focus on '$([AgtermWin32]::ClassOf([AgtermInput]::FocusOf($window)))', foreground $([AgtermForeground]::Describe()))"
        }
    }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "text-$renderer-ctrl-f"
    Write-Parity $state $id $renderer "typed-page"
    [AgtermInput]::Press(0x1B)
    if (-not (Wait-Until { -not (& $text).search } 10)) { $failures += "Esc in Find left $(& $text | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "text-$renderer-find-esc"
    Write-Parity $state $id $renderer "find-esc"
    # the end of a file wider than the page: its last line scrolls clear of the horizontal bar
    [AgtermInput]::Drag($x, $y, $x, $y)
    [AgtermInput]::Chord([byte]0x23, $false, $false)
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "text-$renderer-end"
    if (-not (Get-Node $state $id).htmlOverlays) { $failures += "Esc in Find closed the page" }
    $failures
}

try { Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes } catch { }

# the native page as a screen reader reads it (#834): a pane named for its file whose document has the file's text,
# found by a whole-window walk in reasonable time
function Test-TextAccess($Shell) {
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $page = [AgtermWin32]::VisibleChildren($window, "agterm-text") | Select-Object -First 1
    if (-not $page) { return @("no native text page window") }
    $automation = [System.Windows.Automation.AutomationElement]
    $clock = [Diagnostics.Stopwatch]::StartNew()
    # RichEdit decides the document's control type, so the walk looks for what a reader uses: a TextPattern
    $document = $automation::FromHandle($window).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition ($automation::IsTextPatternAvailableProperty, $true)))
    Write-Host "text-page-shot: UI Automation walked the window in $([int]$clock.Elapsed.TotalMilliseconds) ms"
    $failures = @()
    $pane = $automation::FromHandle($page)
    if ($pane.Current.Name -ne "Text page: OverlayPage.swift") { $failures += "the page is named '$($pane.Current.Name)'" }
    $child = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetFirstChild($pane)
    Write-Host "text-page-shot: the page's child is $(if ($child) { "$($child.Current.ControlType.ProgrammaticName) '$($child.Current.Name)'" } else { 'none' })"
    if (-not $document) { return $failures + @("UI Automation found no element with a TextPattern") }
    $pattern = $null
    if (-not $document.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$pattern)) { return $failures + @("the document has no TextPattern") }
    $text = $pattern.DocumentRange.GetText(-1)
    if ($text -notmatch "protocol OverlayPage") { $failures += "the document reads $($text.Length) characters without the file's protocol" }
    $failures
}

# a following log shows what is appended and stays at its end; a control pause and a resume read back on the tree
function Test-TextFollow($Shell, $id, $renderer, $log) {
    $state = $Shell.State
    $failures = @()
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $log, "--tail", "200", "--follow-file", "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the following log never loaded: $($open | ConvertTo-Json -Compress)") }
    $text = { (Get-Node $state $id).htmlOverlays[0].text }
    if (-not (Wait-Until { (& $text).lines -eq 60 } 20)) { $failures += "the log read back $(& $text | ConvertTo-Json -Compress)" }
    Add-Content -Path $log -Encoding utf8 -Value (61..64 | % { "$(Get-Date -Format HH:mm:ss) step $($_): linking module $($_)" })
    if (-not (Wait-Until { (& $text).lines -eq 64 } 15)) { $failures += "the log did not follow an append: $(& $text | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 400
    Save-Snapshot $Shell "text-$renderer-follow"
    Write-Parity $state $id $renderer "log-followed"
    $followBar = Get-BarPixels $Shell "text-$renderer-bar-follow"
    $pause = Invoke-Ctl $state @("session", "overlay", "follow", "off", "--target", $id)
    if ($pause.result.text -ne "paused" -or (& $text).following) { $failures += "follow off replied $($pause | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 300
    Save-Snapshot $Shell "text-$renderer-paused"
    Write-Parity $state $id $renderer "log-paused"
    if ($followBar) {
        Invoke-Ctl $state @("session", "overlay", "follow", "on", "--target", $id) | Out-Null
        Start-Sleep -Milliseconds 300
        $again = Get-BarPixels $Shell "text-$renderer-bar-follow-again"
        Write-Host "text-page-shot: $renderer Follow: on after a pause the same as before: $($again -eq $followBar)"
        if ($again -ne $followBar) { $failures += "the bar with Follow: on drew differently after a pause and a resume" }
    }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    $failures
}

# the native page's own times from the app log: read, parse, set, first screen, whole text from the load's start, then
# the highlighter's tokens and how the colors went on
function Show-TextTimes($Shell, $label) {
    $log = Join-Path $Shell.Dir "state\agterm-win.log"
    if (Test-Path $log) { Select-String -Path $log -Pattern "native text page" | Select-Object -Last 4 | % { Write-Host "$label`: $($_.Line)" } }
}

# Ctrl+plus to 150%: how long the window stays deaf after each step, then a shot at 150%
function Measure-TextZoom($Shell, $id, $label) {
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not (Bring-Front $window)) { return @("could not bring the window forward for real input") }
    $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
    if (-not $frame) { return @("no visible page frame") }
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
    [AgtermInput]::Drag($x, $y, $x, $y)
    Start-Sleep -Milliseconds 500
    $zoom = { [double](Get-Node $state $id).htmlOverlays[0].zoom }
    $failures = @()
    $times = @()
    $log = Join-Path $Shell.Dir "state\agterm-win.log"
    $waits = { @(if (Test-Path $log) { Select-String -Path $log -Pattern "zoom key waited (\d+) ms" | % { [int]$_.Matches[0].Groups[1].Value } }) }
    $before = (& $waits).Count
    foreach ($step in 1.1, 1.25, 1.5) {
        # real keys go to the foreground window: one that lost it (a grey title bar, no key arrived) takes it back
        if ([AgtermInput]::GetForegroundWindow() -ne $window) {
            Write-Host "text-page-zoom: $label lost the foreground before the step to $step"
            if (-not (Bring-Front $window)) { $failures += "could not bring the window forward for the step to $step"; break }
            [AgtermInput]::Drag($x, $y, $x, $y)
            Start-Sleep -Milliseconds 300
        }
        [AgtermInput]::Chord([byte]0xBB, $false, $false)
        # a sent message waits for the UI thread, so the longest round trip over the next 1.5 s is how long the window
        # could not answer while the step laid the text out again
        $worst = 0
        $span = [Diagnostics.Stopwatch]::StartNew()
        while ($span.ElapsedMilliseconds -lt 1500) {
            $trip = [Diagnostics.Stopwatch]::StartNew()
            [AgtermWin32]::SendMessageW($window, 0, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
            $worst = [Math]::Max($worst, [int]$trip.Elapsed.TotalMilliseconds)
            Start-Sleep -Milliseconds 5
        }
        $times += $worst
        if (-not (Wait-Until { (& $zoom) -eq $step } 10)) { $failures += "Ctrl+plus toward $step left the zoom at $(& $zoom)"; break }
    }
    Write-Host "text-page-zoom: $label window deaf after each step: $($times -join ', ') ms"
    # each step after the first lands while the page colours the text again: a key waits for no slice of it
    $waited = @(& $waits | Select-Object -Skip $before)
    Write-Host "text-page-zoom: $label zoom keys waited $($waited -join ', ') ms in the queue"
    # every key the native page took is measured: a missing measure is a key that never reached it, not a fast one
    if ($label -like "native-*" -and $waited.Count -lt $times.Count) { $failures += "$($times.Count) zoom keys sent, $($waited.Count) measured by the page" }
    if (@($waited | Where-Object { $_ -gt 100 }).Count) { $failures += "a zoom key waited $(($waited | Measure-Object -Maximum).Maximum) ms behind the page's own work" }
    Save-Snapshot $Shell "text-$label-zoom-150"
    [AgtermInput]::Chord([byte]0x30, $false, $false)
    Wait-Until { (& $zoom) -eq 1 } 10 | Out-Null
    $failures
}

# a 4 MB text page and an ordinary source file: open to loaded, the native page's first screen and whole text, and
# Ctrl+plus to 150%, the numbers #862 must keep low
$shellCases["text-page-zoom"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $renderer = if ($env:AGTERM_TEXT_RENDERER) { $env:AGTERM_TEXT_RENDERER } else { "default" }
    $big = Join-Path $Shell.Dir "big.txt"
    $line = "the quick brown fox jumps over the lazy dog while the build compiles module after module"
    [IO.File]::WriteAllLines($big, [string[]](1..42000 | % { "$_ $line" }))
    $source = Join-Path $Shell.Dir "NativeText.cpp"
    Copy-Item (Join-Path $PSScriptRoot "..\..\Sources\NativeShim\NativeText.cpp") $source
    # a Swift file of the same size, so a grammar's cost shows beside the other's
    $swift = Join-Path $Shell.Dir "Same.swift"
    $parts = Get-ChildItem (Join-Path $PSScriptRoot "..\..\Sources\agterm") -Filter "Native*.swift" | Sort-Object Name
    $text = ""
    foreach ($part in $parts) { if ($text.Length -lt (Get-Item $source).Length) { $text += [IO.File]::ReadAllText($part.FullName) } }
    [IO.File]::WriteAllText($swift, $text.Substring(0, [Math]::Min($text.Length, (Get-Item $source).Length)))
    $failures = @()
    foreach ($page in @(@("4mb", $big), @("source", $source), @("swift", $swift))) {
        $name, $file = $page
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $file, "--target", $id)
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id 60)) { $failures += "the $name page never loaded: $($open | ConvertTo-Json -Compress)"; continue }
        Write-Host "text-page-zoom: $renderer $name ($((Get-Item $file).Length) bytes) loaded in $([int]$clock.Elapsed.TotalMilliseconds) ms"
        Start-Sleep -Seconds 2
        Show-TextTimes $Shell "text-page-zoom: $renderer $name"
        if ($renderer -eq "native") { Measure-TextAccess $Shell "text-page-zoom: $renderer $name" }
        $failures += Measure-TextZoom $Shell $id "$renderer-$name"
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# Measure-TextAccess times what a screen reader does first on a page: find the document by its TextPattern, read the
# text in view, and read the whole document
function Measure-TextAccess($Shell, $label) {
    $window = Get-ShellWindow $Shell
    if (-not $window) { return }
    $automation = [System.Windows.Automation.AutomationElement]
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $document = $automation::FromHandle($window).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition ($automation::IsTextPatternAvailableProperty, $true)))
    $found = [int]$clock.Elapsed.TotalMilliseconds
    $pattern = $null
    if (-not $document -or -not $document.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$pattern)) {
        Write-Host "$label`: UI Automation found no TextPattern in $found ms"
        return
    }
    $clock.Restart()
    $visible = ($pattern.GetVisibleRanges() | % { $_.GetText(-1) }) -join ""
    $inView = [int]$clock.Elapsed.TotalMilliseconds
    $clock.Restart()
    $whole = $pattern.DocumentRange.GetText(-1)
    Write-Host "$label`: UI Automation found the document in $found ms, read $($visible.Length) characters in view in $inView ms, the whole $($whole.Length) in $([int]$clock.Elapsed.TotalMilliseconds) ms"
}

# a CSV page lines its columns up on Expand, the gutter numbering file lines, and goes back to the file's own text
function Test-TextExpand($Shell, $id, $renderer) {
    $state = $Shell.State
    $csv = Join-Path $Shell.Dir "agents.csv"
    Set-Content $csv "agent,version,status`nClaude Code,2.1.354,completed`nCodex,0.179.0,active`nagy,1.6.1,`"blocked, waits`"" -Encoding utf8
    $open = Invoke-Ctl $state @("session", "overlay", "open", "--text", $csv, "--target", $id)
    if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { return @("the CSV page never loaded: $($open | ConvertTo-Json -Compress)") }
    $failures = @()
    $on = Invoke-Ctl $state @("session", "overlay", "expand", "on", "--target", $id)
    if ($on.result.text -ne "expanded") { $failures += "overlay expand on replied $($on | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 800
    Save-Snapshot $Shell "text-$renderer-columns"
    Write-Parity $state $id $renderer "columns"
    # the columns line up: the search finds the padded row
    Invoke-Ctl $state @("session", "overlay", "search", "Claude Code  2.1.354", "--target", $id) | Out-Null
    $found = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].text; if ($t.search.matches -gt 0) { $t.search } } 10
    if (-not $found) { $failures += "the expanded page has no padded row: $((Get-Node $state $id).htmlOverlays[0].text | ConvertTo-Json -Compress)" }
    Write-Parity $state $id $renderer "columns-search"
    Invoke-Ctl $state @("session", "overlay", "search", "--close", "--target", $id) | Out-Null
    $off = Invoke-Ctl $state @("session", "overlay", "expand", "off", "--target", $id)
    if ($off.result.text -ne "collapsed") { $failures += "overlay expand off replied $($off | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    $failures
}
