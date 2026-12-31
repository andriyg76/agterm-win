# Markdown pages (#862 step 2): the native renderer and the WebView2 one show the repository's own documents, as agents
# show them. The renderer is the one AGTERM_MARKDOWN_RENDERER names in the environment the case's app inherits, native when
# it names none.

# Get-MarkHeight is the height of the search mark: of the color most of the pixels that a search changed took, below the
# page's bar and left of its middle, where a heading starts.
function Get-MarkHeight([System.Drawing.Bitmap]$Plain, [System.Drawing.Bitmap]$Marked) {
    $colors = @{}
    for ($y = [int]($Marked.Height / 6); $y -lt $Marked.Height; $y++) {
        for ($x = 0; $x -lt $Marked.Width / 2; $x += 3) {
            $color = $Marked.GetPixel($x, $y).ToArgb()
            if ($color -eq $Plain.GetPixel($x, $y).ToArgb()) { continue }
            if (-not $colors.ContainsKey($color)) { $colors[$color] = [System.Collections.Generic.List[int]]::new() }
            $colors[$color].Add($y)
        }
    }
    $rows = ($colors.Values | Sort-Object Count -Descending | Select-Object -First 1) | Measure-Object -Minimum -Maximum
    if ($rows.Count) { $rows.Maximum - $rows.Minimum + 1 } else { 0 }
}

$shellCases["markdown-page-shot"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    # native unless the variable names web: a screen reader's own choice is markdown-screen-reader's
    $renderer = if ($env:AGTERM_MARKDOWN_RENDERER -eq "web") { "web" } else { "native" }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes -ErrorAction SilentlyContinue
    $root = Resolve-Path (Join-Path $PSScriptRoot "..\..\..")
    $docs = Join-Path $Shell.Dir "md"
    New-Item -ItemType Directory -Force -Path $docs | Out-Null
    Copy-Item (Join-Path $root "README.md") (Join-Path $docs "README.md")
    # a released version's notes: next.md is gone from the release until the next notes are written
    Copy-Item (Join-Path $root "docs\release-notes\v0.50.1.md") (Join-Path $docs "notes.md")
    Copy-Item (Join-Path $root "docs\plans\2026-12-07-window-tint.md") (Join-Path $docs "plan.md")
    Copy-Item -Recurse (Join-Path $root "docs\screenshots\default-folder") (Join-Path $docs "default-folder")
    # what the real documents above lack: a quote, a rule, task and nested lists, a picture in a paragraph and a link
    Set-Content -Path (Join-Path $docs "default-folder\sink.md") -Encoding utf8 -Value @(
        "# Every block", "", "> A quote holds **bold** and ``code``.", ">", "> Its second paragraph.", "", "---", "",
        "## Lists", "", "- [x] done", "- [ ] open", "  - nested one", "  - nested two", "", "1. first", "2. second", "",
        "## Code", "", '```swift', 'let page = NativeTextPage(host: window)', '```', "",
        "## Picture", "", "![menu](default-folder-window-menu.png)", "", "![broken](broken.png)", "", "See [the heading list](#lists).")
    # a PNG whose header gives its size and whose body no decoder takes: it shows as its alt text
    [IO.File]::WriteAllBytes((Join-Path $docs "default-folder\broken.png"), [byte[]](@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 64, 0, 0, 0, 32, 8, 6, 0, 0, 0, 0xDE, 0xAD, 0xBE, 0xEF) + @(1..64 | % { 0x5A })))
    $pages = @(
        @("readme", (Join-Path $docs "README.md")),
        @("shots", (Join-Path $docs "default-folder\README.md")),
        @("notes", (Join-Path $docs "notes.md")),
        @("plan", (Join-Path $docs "plan.md")),
        @("sink", (Join-Path $docs "default-folder\sink.md")))
    $failures = @()
    $window = Get-ShellWindow $Shell
    foreach ($page in $pages) {
        $name, $file = $page
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $open = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $file, "--target", $id)
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the $name page never loaded: $($open | ConvertTo-Json -Compress)"; continue }
        Write-Host "markdown-page-shot: $renderer $name loaded in $([int]$clock.Elapsed.TotalMilliseconds) ms"
        Start-Sleep -Milliseconds 1200
        Save-Snapshot $Shell "md-$renderer-$name"
        if ($renderer -eq "native") {
            # every link of the document is a Hyperlink a screen reader can invoke (#834): sink.md has one, README many
            $automation = [System.Windows.Automation.AutomationElement]
            $links = $automation::FromHandle($window).FindAll([System.Windows.Automation.TreeScope]::Descendants,
                (New-Object System.Windows.Automation.PropertyCondition ($automation::ControlTypeProperty, [System.Windows.Automation.ControlType]::Hyperlink)))
            # a badge is a link around a picture: the picture's own "](" is no link
            $source = Get-Content $file -Raw
            $expected = ([regex]::Matches($source, '\]\((https?://|#)[^)]*\)')).Count - ([regex]::Matches($source, '!\[[^\]]*\]\((https?://|#)[^)]*\)')).Count
            Write-Host "markdown-page-shot: $renderer $name UI Automation Hyperlinks $($links.Count), links in the file $expected"
            # only real tables are tables to a screen reader: quotes, rules, code and headings are paragraphs
            $grids = 0
            foreach ($type in [System.Windows.Automation.ControlType]::Table, [System.Windows.Automation.ControlType]::DataGrid) {
                $grids += $automation::FromHandle($window).FindAll([System.Windows.Automation.TreeScope]::Descendants,
                    (New-Object System.Windows.Automation.PropertyCondition ($automation::ControlTypeProperty, $type))).Count
            }
            $tables = ([regex]::Matches($source, '(?m)^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$')).Count
            Write-Host "markdown-page-shot: $renderer $name UI Automation tables $grids, tables in the file $tables"
            if ($grids -ne $tables) { $failures += "$name has $tables tables and $grids tables in UI Automation" }
            if ($links.Count -ne $expected) { $failures += "$name has $expected links and $($links.Count) Hyperlinks in UI Automation" }
            if ($name -eq "sink") {
                $textual = $automation::FromHandle($window).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                    (New-Object System.Windows.Automation.PropertyCondition ($automation::IsTextPatternAvailableProperty, $true)))
                $words = if ($textual) { $textual.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1) } else { "" }
                Write-Host "markdown-page-shot: $renderer sink broken picture as its alt text: $($words.Contains('[image: broken]'))"
                if (-not $words.Contains("[image: broken]") -or $words.Contains([string][char]0xE000)) { $failures += "sink.md's undecodable picture is not its alt text" }
            }
            if ($name -eq "sink" -and $links.Count -eq 1) {
                $invoke = $null
                if (-not $links[0].TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) { $failures += "sink.md's Hyperlink has no Invoke" }
                else {
                    $invoke.Invoke()
                    if (-not (Wait-Until { (Get-Node $state $id).htmlOverlays[0].markdownView.files.current -eq 2 } 5)) {
                        $failures += "invoking the #lists link did not reach the Lists heading: $((Get-Node $state $id).htmlOverlays[0].markdownView | ConvertTo-Json -Compress)"
                    }
                    Save-Snapshot $Shell "md-$renderer-$name-invoked"
                }
            }
        }
        $search = Invoke-Ctl $state @("session", "overlay", "search", "the", "--target", $id)
        $found = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].markdownView; if ($t.search.matches -gt 0) { $t.search } } 15
        Write-Host "markdown-page-shot: $renderer $name search 'the': $(if ($found) { "$($found.current) of $($found.matches)" } else { "none ($($search | ConvertTo-Json -Compress))" })"
        Write-Parity $state $id "md-$renderer" "$name-search"
        if ($name -eq "sink") {
            # the page's marks (a paragraph mark's spacing, inline code's twip) are format, never text: search sees the file's words
            foreach ($needle in "Its second paragraph.", "NativeTextPage(host: window)", "holds bold and code.") {
                Invoke-Ctl $state @("session", "overlay", "search", $needle, "--target", $id) | Out-Null
                $hit = Wait-Until { $t = (Get-Node $state $id).htmlOverlays[0].markdownView; if ($t.search.matches -gt 0) { $t.search } } 5
                if (-not $hit -or $hit.matches -ne 1) { $failures += "sink.md: search '$needle' found $(if ($hit) { $hit.matches } else { 0 }), not 1" }
            }
            # the mark on a heading is as high as its letters, not as the space above its paragraph
            # the first search scrolls to the heading, so the shots without and with the mark stand at one place
            Invoke-Ctl $state @("session", "overlay", "search", "Lists", "--target", $id) | Out-Null
            Wait-Until { (Get-Node $state $id).htmlOverlays[0].markdownView.search.matches -ge 1 } 5 | Out-Null
            Invoke-Ctl $state @("session", "overlay", "search", "--close", "--target", $id) | Out-Null
            Start-Sleep -Milliseconds 400
            $plain = Get-Shot $window
            Invoke-Ctl $state @("session", "overlay", "search", "Lists", "--target", $id) | Out-Null
            Wait-Until { (Get-Node $state $id).htmlOverlays[0].markdownView.search.matches -ge 1 } 5 | Out-Null
            Start-Sleep -Milliseconds 400
            $marked = Get-Shot $window
            Save-Snapshot $Shell "md-$renderer-$name-heading-mark"
            $height = Get-MarkHeight $plain.Bitmap $marked.Bitmap
            $plain.Bitmap.Dispose(); $marked.Bitmap.Dispose()
            $most = [int](30 * [AgtermWin32]::GetDpiForWindow($window) / 96)
            Write-Host "markdown-page-shot: $renderer the mark on a heading is $height px high, at most $most"
            if ($height -lt 8 -or $height -gt $most) { $failures += "the mark on the heading Lists is $height px high, not up to $most" }
            Invoke-Ctl $state @("session", "overlay", "search", "the", "--target", $id) | Out-Null
        }
        Start-Sleep -Milliseconds 400
        Save-Snapshot $Shell "md-$renderer-$name-search"
        Invoke-Ctl $state @("session", "overlay", "search", "--close", "--target", $id) | Out-Null
        if ($name -eq "readme" -and (Bring-Front $window)) {
            # f lists the headings, Esc gives the keys back to the page
            $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
            if ($frame) {
                $bounds = New-Object AgtermSnapshot+Rect
                [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
                $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
                [AgtermInput]::Drag($x, $y, $x, $y)
                [AgtermInput]::Press(0x46)
                Start-Sleep -Milliseconds 600
                Save-Snapshot $Shell "md-$renderer-$name-headings"
                [AgtermInput]::Press(0x1B)
                Start-Sleep -Milliseconds 300
            }
        }
        if ($name -eq "shots" -and (Bring-Front $window)) {
            $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
            if ($frame) {
                $bounds = New-Object AgtermSnapshot+Rect
                [AgtermSnapshot]::GetWindowRect($frame, [ref]$bounds) | Out-Null
                $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int]($bounds.Bottom - ($bounds.Bottom - $bounds.Top) / 4)
                [AgtermInput]::Drag($x, $y, $x, $y)
                [AgtermInput]::Press(0x22)
                Start-Sleep -Milliseconds 500
                Save-Snapshot $Shell "md-$renderer-$name-pagedown"
                foreach ($step in 1..3) { [AgtermInput]::Chord([byte]0xBB, $false, $false); Start-Sleep -Milliseconds 300 }
                Start-Sleep -Milliseconds 600
                Save-Snapshot $Shell "md-$renderer-$name-zoom"
                [AgtermInput]::Chord([byte]0x30, $false, $false)
                Start-Sleep -Milliseconds 300
            }
        }
        Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# A screen reader keeps the WebView2 page: RichEdit's UI Automation gives no heading StyleId, so the native page would
# lose the reader's moves between headings. The case raises the flag NVDA and JAWS raise (SPI_SETSCREENREADER) for one
# page and lowers it for the next, then puts it back as it found it; the app logs the renderer it chose for each.
$shellCases["markdown-screen-reader"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    if (-not ('AgtermScreenReader' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AgtermScreenReader {
    [DllImport("user32.dll", SetLastError = true)] static extern bool SystemParametersInfo(uint action, uint param, ref int value, uint flags);
    [DllImport("user32.dll", SetLastError = true)] static extern bool SystemParametersInfo(uint action, uint param, IntPtr value, uint flags);
    public static bool Get() { int value = 0; SystemParametersInfo(0x0046, 0, ref value, 0); return value != 0; }
    // SPI_SETSCREENREADER with SPIF_SENDCHANGE only: the flag lives until the next sign-in, never written to the profile
    public static bool Set(bool on) { return SystemParametersInfo(0x0047, on ? 1u : 0u, IntPtr.Zero, 2); }
}
"@
    }
    $named = "$env:AGTERM_MARKDOWN_RENDERER".Trim().ToLower()
    $file = Join-Path $Shell.Dir "reader.md"
    Set-Content -Path $file -Encoding utf8 -Value @("# Heading", "", "Body.")
    $log = Join-Path $Shell.Dir "state\agterm-win.log"
    $was = [AgtermScreenReader]::Get()
    Write-Host "markdown-screen-reader: flag was $was, AGTERM_MARKDOWN_RENDERER '$named'"
    $failures = @()
    try {
        foreach ($on in $true, $false) {
            if (-not [AgtermScreenReader]::Set($on) -or [AgtermScreenReader]::Get() -ne $on) { $failures += "could not set the screen reader flag to $on"; continue }
            $before = @(Select-String -Path $log -Pattern "markdown renderer (\w+)" -ErrorAction SilentlyContinue).Count
            $open = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $file, "--target", $id)
            if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the page never loaded with the flag $on"; continue }
            $chosen = @(Select-String -Path $log -Pattern "markdown renderer (\w+)" -ErrorAction SilentlyContinue | Select-Object -Skip $before |
                % { $_.Matches[0].Groups[1].Value }) | Select-Object -Last 1
            $expected = if ($named -in "native", "web") { $named } elseif ($on) { "web" } else { "native" }
            Write-Host "markdown-screen-reader: flag $on, renderer $chosen (expected $expected)"
            if ($chosen -ne $expected) { $failures += "with the screen reader flag $on the page went to '$chosen', not $expected" }
            Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
            Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        }
    } finally {
        [AgtermScreenReader]::Set($was) | Out-Null
    }
    $failures
}

# the pages a person compares the two renderers by, in a small window and both themes: each shot is the page frame alone
$shellCases["markdown-show-shot"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $renderer = if ($env:AGTERM_MARKDOWN_RENDERER -eq "web") { "web" } else { "native" }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes -ErrorAction SilentlyContinue
    $root = Resolve-Path (Join-Path $PSScriptRoot "..\..\..")
    $docs = Join-Path $Shell.Dir "show"
    New-Item -ItemType Directory -Force -Path $docs | Out-Null
    Copy-Item (Join-Path $root "README.md") (Join-Path $docs "README.md")
    Copy-Item (Join-Path $root "docs\screenshots\default-folder\default-folder-window-menu.png") (Join-Path $docs "menu.png")
    # a two-frame GIF: the native page shows its first frame still
    Add-Type -AssemblyName PresentationCore, WindowsBase
    $encoder = New-Object System.Windows.Media.Imaging.GifBitmapEncoder
    foreach ($colour in [System.Windows.Media.Colors]::SteelBlue, [System.Windows.Media.Colors]::Orange) {
        $pixels = New-Object byte[] (160 * 60 * 4)
        for ($at = 0; $at -lt $pixels.Length; $at += 4) { $pixels[$at] = $colour.B; $pixels[$at + 1] = $colour.G; $pixels[$at + 2] = $colour.R; $pixels[$at + 3] = 255 }
        $frame = [System.Windows.Media.Imaging.BitmapSource]::Create(160, 60, 96, 96, [System.Windows.Media.PixelFormats]::Bgra32, $null, $pixels, 160 * 4)
        $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($frame))
    }
    $stream = [IO.File]::Create((Join-Path $docs "blink.gif")); $encoder.Save($stream); $stream.Close()
    Set-Content -Path (Join-Path $docs "show.md") -Encoding utf8 -Value @(
        "## Code and a table", "", '```powershell', '$sessions = agtermctl tree --json | ConvertFrom-Json',
        'foreach ($s in $sessions.workspaces.sessions) { "{0,-12} {1}" -f $s.name, $s.status }', '```', "",
        "| Key | Does | Where |", "|:---|:---|---:|", "| Ctrl+F | Find in the page | every page |", "| F | Headings list | markdown |",
        "| Esc | Close the page | every page |", "",
        "A wide table comes next; this paragraph starts with its words, and the headings list still lands on the heading.", "",
        "## A wide table", "",
        "| Agent | Version | Status | Folder | Log | Hook | Notes |", "|---|---|---|---|---|---|---|",
        "| Claude Code | 2.1.355 | completed | C:\Users\me\src\agterm-win\agterm-windows | %LOCALAPPDATA%\agterm\logs\agterm-win.log | agtermctl agent-hook claude stop | a long note that wraps inside its cell |",
        "| Codex | 0.179.0 | active | C:\Users\me\src\agterm-win | ~\.codex\log\codex-tui.log | agtermctl agent-hook codex notify | approvals in its last message |", "",
        "## Picture and GIF", "", "[![menu](menu.png)](https://agterm.com)", "", "![blink](blink.gif)")
    $window = Get-ShellWindow $Shell
    $node = @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1
    Invoke-Ctl $state @("window", "resize", $node.id, "--width", "900", "--height", "640") | Out-Null
    Start-Sleep -Milliseconds 600
    $failures = @()
    $shot = {
        param($label)
        Start-Sleep -Milliseconds 1200
        $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
        if (-not $frame) { return "no page frame for $label" }
        $outer = New-Object AgtermSnapshot+Rect; $inner = New-Object AgtermSnapshot+Rect
        [AgtermSnapshot]::GetWindowRect($window, [ref]$outer) | Out-Null; [AgtermSnapshot]::GetWindowRect($frame, [ref]$inner) | Out-Null
        Write-Host "markdown-show-shot: show-$label-$renderer page at $($inner.Left - $outer.Left),$($inner.Top - $outer.Top) $($inner.Right - $inner.Left)x$($inner.Bottom - $inner.Top)"
        Save-Snapshot $Shell "show-$label-$renderer" | Out-Null
    }
    foreach ($theme in @(@{ Name = "Atom One Dark"; Tag = "dark" }, @{ Name = "Atom One Light"; Tag = "light" })) {
        $set = Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off")
        if (-not $set.ok) { $failures += "theme set $($theme.Name) replied $($set | ConvertTo-Json -Compress)"; continue }
        foreach ($page in @(@("readme", "README.md"), @("show", "show.md"))) {
            $open = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", (Join-Path $docs $page[1]), "--target", $id)
            if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "$($page[0]) never loaded under $($theme.Tag)"; continue }
            if ($page[0] -eq "readme") {
                $failures += & $shot "readme-$($theme.Tag)"
                Invoke-Ctl $state @("session", "overlay", "search", "agent", "--target", $id) | Out-Null
                $failures += & $shot "search-$($theme.Tag)"
                Invoke-Ctl $state @("session", "overlay", "search", "--close", "--target", $id) | Out-Null
            } else {
                if ($renderer -eq "native") {
                    # every picture went in at its own place, the one inside a link too. That link is no Hyperlink: RichEdit
                    # drops a field whose only text gives way to a picture (md3, md4, 862y), a limit while a screen reader
                    # opens markdown in the browser page anyway
                    Start-Sleep -Milliseconds 1200
                    $automation = [System.Windows.Automation.AutomationElement]
                    $links = $automation::FromHandle($window).FindAll([System.Windows.Automation.TreeScope]::Descendants,
                        (New-Object System.Windows.Automation.PropertyCondition ($automation::ControlTypeProperty, [System.Windows.Automation.ControlType]::Hyperlink)))
                    $textual = $automation::FromHandle($window).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                        (New-Object System.Windows.Automation.PropertyCondition ($automation::IsTextPatternAvailableProperty, $true)))
                    $left = if ($textual) { ([regex]::Matches($textual.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1), [string][char]0xE000)).Count } else { -1 }
                    Write-Host "markdown-show-shot: native show.md UI Automation Hyperlinks $($links.Count), picture places left $left"
                    if ($left -ne 0) { $failures += "show.md has $left picture places left in its text" }
                }
                $failures += & $shot "code-table-$($theme.Tag)"
                $firstBar = Get-BarPixels $Shell "bar-first-$($theme.Tag)-$renderer"
                foreach ($heading in @(@(2, "wide-table"), @(3, "picture-gif"))) {
                    $go = Invoke-Ctl $state @("session", "overlay", "files", "--go", "$($heading[0])", "--target", $id)
                    Write-Host "markdown-show-shot: $renderer files --go $($heading[0]): $($go.result.text)"
                    $failures += & $shot "$($heading[1])-$($theme.Tag)"
                    if ($renderer -eq "native" -and $heading[1] -eq "wide-table") {
                        # at the end of the page's sideways scroll the table's last column is whole, clear of the bar
                        $text = [AgtermWin32]::VisibleChildren($window, "agterm-text") | Select-Object -First 1
                        if ($text) {
                            [AgtermWin32]::SendMessageW($text, 0x0114, [IntPtr]7, [IntPtr]::Zero) | Out-Null
                            $failures += & $shot "wide-table-end-$($theme.Tag)"
                            [AgtermWin32]::SendMessageW($text, 0x0114, [IntPtr]6, [IntPtr]::Zero) | Out-Null
                        } else { $failures += "no native page window for the sideways scroll" }
                    }
                }
                if ($firstBar) {
                    # the first heading's button, drawn again after two changes, matches its first drawing
                    Invoke-Ctl $state @("session", "overlay", "files", "--go", "1", "--target", $id) | Out-Null
                    Start-Sleep -Milliseconds 800
                    $againBar = Get-BarPixels $Shell "bar-again-$($theme.Tag)-$renderer"
                    Write-Host "markdown-show-shot: $renderer headings button after two changes the same as first: $($againBar -eq $firstBar)"
                    if ($againBar -ne $firstBar) { $failures += "the headings button for the first heading drew differently after two heading changes ($($theme.Tag))" }
                }
            }
            Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null
            Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        }
    }
    $failures
}
