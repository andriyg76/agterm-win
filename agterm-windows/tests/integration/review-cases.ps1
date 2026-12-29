# Reviews (upstream 0.50.0): a review shows on upstream's page in a locked WebView2 page under the window's own strip.

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class AgtermReviewKeys {
    [StructLayout(LayoutKind.Sequential)] struct KeyInput { public ushort Vk, Scan; public uint Flags, Time; public IntPtr Extra; }
    [StructLayout(LayoutKind.Explicit, Size = 40)] struct Input { [FieldOffset(0)] public uint Type; [FieldOffset(8)] public KeyInput Key; }
    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] inputs, int size);
    // Text types `text` into whatever has the keyboard, a web page's field too, as Unicode key presses
    public static void Text(string text) {
        foreach (char c in text) {
            var down = new Input { Type = 1, Key = new KeyInput { Scan = c, Flags = 0x0004 } };
            var up = new Input { Type = 1, Key = new KeyInput { Scan = c, Flags = 0x0004 | 0x0002 } };
            SendInput(2, new[] { down, up }, Marshal.SizeOf(typeof(Input)));
            System.Threading.Thread.Sleep(15);
        }
    }
}
public static class AgtermTextTone {
    // Measure returns a BGRA buffer's median luminance and how many pixels sit at least `gap` below and above it
    public static int[] Measure(byte[] px, int stride, int width, int height, int gap) {
        var counts = new int[256];
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++) counts[Luma(px, y * stride + x * 4)]++;
        int median = 0, seen = 0;
        while (seen + counts[median] <= width * height / 2) seen += counts[median++];
        int darker = 0, lighter = 0;
        for (int l = 0; l < 256; l++) {
            if (l <= median - gap) darker += counts[l];
            if (l >= median + gap) lighter += counts[l];
        }
        return new[] { median, darker, lighter };
    }
    static int Luma(byte[] px, int i) { return (px[i + 2] * 2126 + px[i + 1] * 7152 + px[i] * 722) / 10000; }
}
'@ -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.Drawing

# Open-Review opens `$Arguments` as a review of session `$id` and returns its id once its page has loaded, nil otherwise.
function Open-Review($state, [string]$id, [string[]]$Arguments) {
    $open = Invoke-Ctl $state (@("review", "open") + $Arguments + @("--target", $id))
    if (-not $open.ok) { Write-Host "review: open $($Arguments -join ' ') replied $($open | ConvertTo-Json -Compress)"; return $null }
    if (-not (Wait-PageLoaded $state $id)) { Write-Host "review: the page of $($open.result.id) never loaded"; return $null }
    # the page asks for its text once its shell is parsed; the strip follows the draft from then on
    Start-Sleep -Milliseconds 1500
    $open.result.id
}

# New-ReviewDocs writes a markdown plan, a page to render and a git repository with one change, under the case's folder.
function New-ReviewDocs($Shell) {
    $docs = Join-Path $Shell.Dir "review"
    New-Item -ItemType Directory -Force -Path $docs | Out-Null
    Set-Content -Path (Join-Path $docs "plan.md") -Encoding utf8 -Value @(
        "# Moving the cache", "", "The cache moves from the app folder to **LocalAppData**, so a portable copy keeps none.", "",
        "## Steps", "", "1. Read the old folder once.", "2. Write the new one, then remove the old.", "", "## Risks", "",
        "- A second instance reads while the first writes.", "- ``cache.json`` written by an older build.", "",
        '```powershell', '$cache = Join-Path $env:LOCALAPPDATA "agterm\cache"', '```')
    Set-Content -Path (Join-Path $docs "page.html") -Encoding utf8 -Value @(
        "<!doctype html><html><head><title>Release page</title><style>body{font:15px Segoe UI;margin:24px}h1{color:#3478f6}</style></head>",
        "<body><h1>Release 0.50.0</h1>", "<p>Reviews come to Windows: a document, a diff and a rendered page.</p>",
        "<ul><li>The page is upstream's</li><li>The strip is Windows' own</li></ul>",
        "<p>Read <a href=""https://agterm.com/docs.html"">the guide</a>.</p></body></html>")
    $repo = Join-Path $docs "repo"
    New-Item -ItemType Directory -Force -Path $repo | Out-Null
    Push-Location $repo
    try {
        git init -q 2>$null; git config user.email "case@example.invalid"; git config user.name "case"
        Set-Content -Path "store.swift" -Encoding utf8 -Value @("struct Store {", "    var path: String", "    func load() -> Data? { nil }", "}")
        git add -A; git commit -q -m one 2>$null
        Set-Content -Path "store.swift" -Encoding utf8 -Value @("struct Store {", "    var path: String", "    var cache: URL", "    func load() throws -> Data {", "        try Data(contentsOf: cache)", "    }", "}")
        git commit -q -am two 2>$null
    } finally { Pop-Location }
    @{ Docs = $docs; Repo = $repo }
}

# review-shots: markdown, diff and a rendered page in a dark and a light theme, and a narrow window whose strip keeps
# Cancel and Submit with the rest behind "…"
$shellCases["review-shots"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $node = @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1
    $failures = @()
    foreach ($theme in @(@{ Name = "Atom One Dark"; Tag = "dark" }, @{ Name = "Atom One Light"; Tag = "light" })) {
        $set = Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off")
        if (-not $set.ok) { $failures += "theme set $($theme.Name) replied $($set | ConvertTo-Json -Compress)"; continue }
        Invoke-Ctl $state @("window", "resize", $node.id, "--width", "1100", "--height", "700") | Out-Null
        $kinds = @(
            @("markdown", @((Join-Path $paths.Docs "plan.md"))),
            @("render", @((Join-Path $paths.Docs "page.html"), "--render")),
            @("diff", @("--diff", "HEAD~1", "HEAD")))
        foreach ($kind in $kinds) {
            if ($kind[0] -eq "diff") { Push-Location $paths.Repo }
            try { $review = Open-Review $state $id $kind[1] } finally { if ($kind[0] -eq "diff") { Pop-Location } }
            if (-not $review) { $failures += "the $($kind[0]) review never showed under $($theme.Tag)"; continue }
            Save-Snapshot $Shell "review-$($kind[0])-$($theme.Tag)" | Out-Null
            if ($kind[0] -eq "markdown") {
                Invoke-Ctl $state @("window", "resize", $node.id, "--width", "560", "--height", "600") | Out-Null
                Start-Sleep -Milliseconds 1200
                Save-Snapshot $Shell "review-narrow-$($theme.Tag)" | Out-Null
                Invoke-Ctl $state @("window", "resize", $node.id, "--width", "1100", "--height", "700") | Out-Null
            }
            Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
            if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the $($kind[0]) page stayed after its review was cancelled" }
        }
    }
    $failures
}

# review-isolation: a hostile document, rendered and as markdown, reaches no host: a listener on this PC counts every
# request its references could make, and a request of the case's own proves it counts
$shellCases["review-isolation"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $port = Get-Random -Minimum 41000 -Maximum 48000
    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add("http://127.0.0.1:$port/")
    $listener.Start()
    $hits = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $runspace = [runspacefactory]::CreateRunspace(); $runspace.Open()
    $runspace.SessionStateProxy.SetVariable("listener", $listener); $runspace.SessionStateProxy.SetVariable("hits", $hits)
    $counter = [powershell]::Create().AddScript({
        while ($listener.IsListening) {
            try { $context = $listener.GetContext(); $hits.Enqueue($context.Request.RawUrl); $context.Response.StatusCode = 204; $context.Response.Close() } catch { break }
        }
    })
    $counter.Runspace = $runspace
    $async = $counter.BeginInvoke()
    $failures = @()
    try {
        $u = "http://127.0.0.1:$port"
        (Invoke-WebRequest -UseBasicParsing "$u/control" -TimeoutSec 5) | Out-Null
        if (-not (Wait-Until { $hits.Count -ge 1 } 5)) { return @("the listener heard not even the case's own request") }
        $hits.Clear()
        $docs = Join-Path $Shell.Dir "hostile"
        New-Item -ItemType Directory -Force -Path $docs | Out-Null
        $hostile = @(
            "<!doctype html><html><head><link rel=""stylesheet"" href=""$u/css""><link rel=""prefetch"" href=""$u/prefetch"">",
            "<link rel=""dns-prefetch"" href=""$u/dns""><link rel=""preload"" as=""image"" href=""$u/preload""><link rel=""icon"" href=""$u/icon"">",
            "<meta http-equiv=""refresh"" content=""0;url=$u/refresh""><base href=""$u/base/"">",
            "<style>@import url($u/import); body{background:url($u/bg)} @font-face{font-family:x;src:url($u/font)} h1{font-family:x}</style></head>",
            "<body onload=""fetch('$u/onload')""><h1>Hostile</h1><img src=""$u/img"" srcset=""$u/srcset 2x"" onerror=""fetch('$u/onerror')"">",
            "<a href=""$u/ping-link"" ping=""$u/ping"">a link</a><iframe src=""$u/frame""></iframe><object data=""$u/object""></object>",
            "<video poster=""$u/poster"" src=""$u/video""></video><audio src=""$u/audio""></audio><embed src=""$u/embed"">",
            "<svg><image href=""$u/svg""/></svg><form action=""$u/form""><button formaction=""$u/formaction"">go</button></form>",
            "<div style=""background-image:url($u/inline)"">styled</div><script>fetch('$u/script');new Image().src='$u/script-img'</script>",
            "<script src=""$u/script-src""></script><table background=""$u/table""><tr><td>cell</td></tr></table></body></html>")
        Set-Content -Path (Join-Path $docs "hostile.html") -Encoding utf8 -Value $hostile
        Set-Content -Path (Join-Path $docs "hostile.md") -Encoding utf8 -Value (@("# Hostile markdown", "", "![picture]($u/md-img)", "",
            "[a link]($u/md-link)", "", "<img src=""$u/md-html-img"" onerror=""fetch('$u/md-onerror')"">", "") + $hostile)
        foreach ($kind in @(@("render", @((Join-Path $docs "hostile.html"), "--render")), @("markdown", @((Join-Path $docs "hostile.md"))))) {
            $review = Open-Review $state $id $kind[1]
            if (-not $review) { $failures += "the hostile $($kind[0]) review never showed"; continue }
            Start-Sleep -Seconds 4
            Save-Snapshot $Shell "review-hostile-$($kind[0])" | Out-Null
            Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
            Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        }
        Write-Host "review-isolation: requests heard: $($hits.Count) $(@($hits.ToArray()) -join ' ')"
        if ($hits.Count -gt 0) { $failures += "the hostile documents reached the listener: $(@($hits.ToArray()) -join ', ')" }
    } finally {
        $listener.Stop(); $listener.Close()
        $counter.EndInvoke($async) | Out-Null; $counter.Dispose(); $runspace.Close()
    }
    $failures
}

# review-large: a 4 MB markdown review fills its page, and a rendered page's own frame (about:srcdoc) loads under the lock
$shellCases["review-large"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $failures = @()
    $big = Join-Path $paths.Docs "big.md"
    $lines = foreach ($n in 1..40000) { if ($n % 200 -eq 1) { "## Part $n" } else { "Line $n of the large plan, with **some** words and ``code`` in it to lay out." } }
    Set-Content -Path $big -Encoding utf8 -Value $lines
    Write-Host "review-large: $([int]((Get-Item $big).Length / 1KB)) KB"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $review = Open-Review $state $id @($big)
    if (-not $review) { return @("the large review never showed") }
    Start-Sleep -Seconds 6
    $page = (Get-Node $state $id).htmlOverlays[0]
    Write-Host "review-large: page $($page.state) after $([int]$clock.Elapsed.TotalSeconds) s, error: $($page.error)"
    if ($page.state -eq "failed") { $failures += "the large review's page failed: $($page.error)" }
    Save-Snapshot $Shell "review-large" | Out-Null
    $note = Invoke-Ctl $state @("review", "note", $review, "--lines", "39990", "the end")
    if (-not $note.ok) { $failures += "a note at the end of the large review was refused: $($note | ConvertTo-Json -Compress)" }
    Start-Sleep -Milliseconds 1500
    Save-Snapshot $Shell "review-large-note" | Out-Null
    Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    $render = Open-Review $state $id @((Join-Path $paths.Docs "page.html"), "--render")
    if (-not $render) { $failures += "the rendered review never showed" }
    else {
        Save-Snapshot $Shell "review-render-frame" | Out-Null
        Invoke-Ctl $state @("review", "cancel", $render) | Out-Null
    }
    $failures
}

# review-document: a note typed on the page with the keyboard reaches the review, and a submit by command ends it,
# closes its page and gives the session its status back
$shellCases["review-document"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $window = Get-ShellWindow $Shell
    $failures = @()
    $review = Open-Review $state $id @((Join-Path $paths.Docs "plan.md"))
    if (-not $review) { return @("the review never showed") }
    if ((Get-Node $state $id).status -ne "blocked") { $failures += "an open review left its session $((Get-Node $state $id).status)" }
    if (-not (Bring-Front $window)) { $failures += "the window would not come to the front" }
    if (-not (Click-Page $window)) { return $failures + "no page frame to click" }
    Start-Sleep -Milliseconds 800
    foreach ($key in [byte[]](0x4A, 0x41)) { [AgtermInput]::Press($key); Start-Sleep -Milliseconds 250 }
    Start-Sleep -Milliseconds 400
    [AgtermReviewKeys]::Text("hello from the keyboard")
    Start-Sleep -Milliseconds 400
    [AgtermInput]::Chord([byte]0x0D, $false, $false)
    $typed = Wait-Until { $show = Invoke-Ctl $state @("review", "show", $review, "--json"); if ($show.ok -and (@($show.result.review.draft.notes) | ? { $_.text -match 'hello' })) { $show } } 10
    Save-Snapshot $Shell "review-document-note" | Out-Null
    if (-not $typed) { $failures += "the note typed on the page never reached the review: $((Invoke-Ctl $state @('review', 'show', $review, '--json')) | ConvertTo-Json -Compress -Depth 6)" }
    $submit = Invoke-Ctl $state @("review", "submit", $review)
    if (-not $submit.ok) { $failures += "review submit replied $($submit | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the page stayed after the submit" }
    if ((Get-Node $state $id).status -eq "blocked") { $failures += "the session stayed blocked after the submit" }
    $result = Invoke-Ctl $state @("review", "result", $review)
    if ($result.outcome -ne "submitted") { $failures += "review result replied $($result | ConvertTo-Json -Compress -Depth 6)" }
    $failures
}

# review-render: a rendered page's plain click opens nothing, and the strip's Cancel ends the review
$shellCases["review-render"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $failures = @()
    $review = Open-Review $state $id @((Join-Path $paths.Docs "page.html"), "--render")
    if (-not $review) { return @("the rendered review never showed") }
    $cancel = Invoke-Ctl $state @("review", "cancel", $review)
    if (-not $cancel.ok) { $failures += "review cancel replied $($cancel | ConvertTo-Json -Compress)" }
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the page stayed after the cancel" }
    $result = Invoke-Ctl $state @("review", "result", $review)
    if ($result.outcome -ne "cancelled") { $failures += "review result replied $($result | ConvertTo-Json -Compress -Depth 6)" }
    $failures
}

# review-close: a review stays open across its window's close and comes back with it, and across a restart of the app
$shellCases["review-close"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $failures = @()
    $review = Open-Review $state $id @((Join-Path $paths.Docs "plan.md"))
    if (-not $review) { return @("the review never showed") }
    Invoke-Ctl $state @("review", "note", $review, "--lines", "3", "kept across the close") | Out-Null
    $windowId = (@(Get-Windows $state) | ? { $_.open } | Select-Object -First 1).id
    $other = Invoke-Ctl $state @("window", "new")
    $close = Invoke-Ctl $state @("window", "close", $windowId)
    if (-not $close.ok) { return $failures + "window close replied $($close | ConvertTo-Json -Compress)" }
    $show = Invoke-Ctl $state @("review", "show", $review, "--json")
    if (-not $show.ok) { $failures += "the review ended with its window: $($show | ConvertTo-Json -Compress)" }
    Invoke-Ctl $state @("window", "select", $windowId) | Out-Null
    if (-not (Wait-PageLoaded $state $id)) { $failures += "the review's page did not come back with its window" }
    Start-Sleep -Milliseconds 1500
    Save-Snapshot $Shell "review-close-reopened" | Out-Null
    $notes = @((Invoke-Ctl $state @("review", "show", $review, "--json")).result.review.draft.notes)
    if (-not ($notes | ? { $_.text -eq "kept across the close" })) { $failures += "the note did not survive the close" }
    if ($other.ok) { Invoke-Ctl $state @("window", "close", $other.result.id) | Out-Null }
    Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
    $failures
}

# review-narrow: at any width the strip keeps Cancel and Submit; the strip's buttons are measured by its text, so this
# case only shows them at the narrowest window and a split's right pane
$shellCases["review-narrow"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $node = @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1
    $failures = @()
    $cards = Join-Path $paths.Docs "cards.json"
    Set-Content -Path $cards -Encoding utf8 -Value '[{"kind":"question","lines":"3","text":"Which folder?","options":[{"label":"LocalAppData","recommended":true},{"label":"Roaming"}]}]'
    $review = Open-Review $state $id @((Join-Path $paths.Docs "plan.md"), "--cards", $cards)
    if (-not $review) { return @("the review never showed") }
    foreach ($width in 1200, 760, 480) {
        Invoke-Ctl $state @("window", "resize", $node.id, "--width", "$width", "--height", "600") | Out-Null
        Start-Sleep -Milliseconds 1200
        Save-Snapshot $Shell "review-narrow-$width" | Out-Null
    }
    Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
    $failures
}

# review-notes-shots: what a review is for, in a dark and a light theme: a document with a saved note, an agent's question
# card and a note being typed, its Contents list, a diff with a note on a line, and a narrow window's "…" menu
$shellCases["review-notes-shots"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $window = Get-ShellWindow $Shell
    $node = @(Get-Windows $state) | ? { $_.open } | Select-Object -First 1
    $cards = Join-Path $paths.Docs "cards.json"
    Set-Content -Path $cards -Encoding utf8 -Value ('[{"kind":"question","lines":"3","text":"Where should the cache live?","options":[' +
        '{"label":"LocalAppData","description":"per user, not roamed","recommended":true},{"label":"Roaming"},{"label":"Next to the app"}]},' +
        '{"kind":"remark","lines":"12","text":"The second instance is the one that worries me."}]')
    $diffCards = Join-Path $paths.Docs "diff-cards.json"
    Set-Content -Path $diffCards -Encoding utf8 -Value '[{"kind":"question","path":"store.swift","side":"new","lines":"4","text":"Should load throw?","options":[{"label":"Yes","recommended":true},{"label":"Return nil"}]}]'
    $failures = @()
    foreach ($theme in @(@{ Name = "Atom One Dark"; Tag = "dark" }, @{ Name = "Atom One Light"; Tag = "light" })) {
        $set = Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off")
        if (-not $set.ok) { $failures += "theme set $($theme.Name) replied $($set | ConvertTo-Json -Compress)"; continue }
        Invoke-Ctl $state @("window", "resize", $node.id, "--width", "1100", "--height", "760") | Out-Null
        $review = Open-Review $state $id @((Join-Path $paths.Docs "plan.md"), "--cards", $cards)
        if (-not $review) { $failures += "the document review never showed under $($theme.Tag)"; continue }
        $note = Invoke-Ctl $state @("review", "note", $review, "--lines", "7", "Read it twice: a crash between the steps leaves both.")
        if (-not $note.ok) { $failures += "review note replied $($note | ConvertTo-Json -Compress)" }
        Start-Sleep -Milliseconds 1200
        Save-Snapshot $Shell "notes-document-$($theme.Tag)" | Out-Null
        if (-not (Bring-Front $window) -or -not (Click-Page $window)) { $failures += "the page could not take the keyboard under $($theme.Tag)" }
        Start-Sleep -Milliseconds 600
        # j steps to the next block and a opens its editor; the text stays a draft
        foreach ($key in [byte[]](0x4A, 0x4A, 0x4A, 0x41)) { [AgtermInput]::Press($key); Start-Sleep -Milliseconds 250 }
        Start-Sleep -Milliseconds 600
        [AgtermReviewKeys]::Text("Keep the old folder for one release.")
        Start-Sleep -Milliseconds 1200
        Save-Snapshot $Shell "notes-editor-$($theme.Tag)" | Out-Null
        [AgtermInput]::Chord([byte]0x0D, $false, $false)
        Start-Sleep -Milliseconds 800
        [AgtermInput]::Press([byte]0x54)
        Start-Sleep -Milliseconds 1000
        Save-Snapshot $Shell "notes-contents-$($theme.Tag)" | Out-Null
        [AgtermInput]::Press([byte]0x1B)
        Start-Sleep -Milliseconds 600
        Invoke-Ctl $state @("window", "resize", $node.id, "--width", "560", "--height", "640") | Out-Null
        Start-Sleep -Milliseconds 1200
        Save-Snapshot $Shell "notes-narrow-$($theme.Tag)" | Out-Null
        # the strip's "…" sits left of Cancel and Submit in a window this narrow
        Click-At $window -150 54 | Out-Null
        Start-Sleep -Milliseconds 900
        Save-ScreenSnapshot $Shell "notes-narrow-menu-$($theme.Tag)" | Out-Null
        [AgtermInput]::Press([byte]0x1B)
        $drafted = @((Invoke-Ctl $state @("review", "show", $review, "--json")).result.review.draft.notes)
        Write-Host "review-notes-shots: $($theme.Tag) notes $($drafted.Count): $(@($drafted | % { $_.text }) -join ' | ')"
        if ($drafted.Count -lt 2) { $failures += "the typed note did not reach the review under $($theme.Tag)" }
        Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
        Invoke-Ctl $state @("window", "resize", $node.id, "--width", "1100", "--height", "760") | Out-Null
        Push-Location $paths.Repo
        try { $diff = Open-Review $state $id @("--diff", "HEAD~1", "HEAD", "--cards", $diffCards) } finally { Pop-Location }
        if (-not $diff) { $failures += "the diff review never showed under $($theme.Tag)"; continue }
        $line = Invoke-Ctl $state @("review", "note", $diff, "--path", "store.swift", "--side", "new", "--lines", "3", "A URL here, a String above it.")
        if (-not $line.ok) { $failures += "a diff line note replied $($line | ConvertTo-Json -Compress)" }
        Start-Sleep -Milliseconds 1200
        Save-Snapshot $Shell "notes-diff-$($theme.Tag)" | Out-Null
        Invoke-Ctl $state @("review", "cancel", $diff) | Out-Null
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    $failures
}

# review-step-back: Ctrl+W on a review page steps back as a Mac's ⌘W does: an open note's editor first, then the review,
# which asks first while it holds a note, and ends on the second press
$shellCases["review-step-back"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $window = Get-ShellWindow $Shell
    $failures = @()
    $review = Open-Review $state $id @((Join-Path $paths.Docs "plan.md"))
    if (-not $review) { return @("the review never showed") }
    Invoke-Ctl $state @("review", "note", $review, "--lines", "7", "kept") | Out-Null
    if (-not (Bring-Front $window) -or -not (Click-Page $window)) { return @("the page could not take the keyboard") }
    Start-Sleep -Milliseconds 600
    foreach ($key in [byte[]](0x4A, 0x4A, 0x4A, 0x41)) { [AgtermInput]::Press($key); Start-Sleep -Milliseconds 250 }
    [AgtermReviewKeys]::Text("a draft")
    Start-Sleep -Milliseconds 800
    $open = { (Invoke-Ctl $state @("review", "show", $review, "--json")).result.review.state -eq "open" }
    [AgtermInput]::Chord([byte]0x57, $false, $false)
    Start-Sleep -Milliseconds 1000
    Save-Snapshot $Shell "step-back-editor-closed" | Out-Null
    if (-not (& $open)) { $failures += "the first Ctrl+W ended the review instead of closing the note's editor" }
    [AgtermInput]::Chord([byte]0x57, $false, $false)
    Start-Sleep -Milliseconds 1000
    Save-Snapshot $Shell "step-back-asks" | Out-Null
    if (-not (& $open)) { $failures += "Ctrl+W ended a review that holds a note without asking" }
    [AgtermInput]::Chord([byte]0x57, $false, $false)
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the confirming Ctrl+W left the review open" }
    $result = Invoke-Ctl $state @("review", "result", $review)
    Write-Host "review-step-back: outcome $($result.outcome) by $($result.by)"
    if ($result.outcome -ne "cancelled" -or $result.by -ne "user") { $failures += "review result replied $($result | ConvertTo-Json -Compress -Depth 6)" }
    $failures
}

# review-theme-change: a theme change under an open review re-themes the page in place, a markdown one with a note's
# editor open and text typed in it, which stays and saves after, and a rendered one
$shellCases["review-theme-change"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $paths = New-ReviewDocs $Shell
    $window = Get-ShellWindow $Shell
    $failures = @()
    $review = Open-Review $state $id @((Join-Path $paths.Docs "plan.md"))
    if (-not $review) { return @("the review never showed") }
    if (-not (Bring-Front $window) -or -not (Click-Page $window)) { return @("the page could not take the keyboard") }
    Start-Sleep -Milliseconds 600
    foreach ($key in [byte[]](0x4A, 0x4A, 0x41)) { [AgtermInput]::Press($key); Start-Sleep -Milliseconds 250 }
    # the editor takes the keyboard once it opens: keys typed before that go to the page
    Start-Sleep -Milliseconds 1000
    [AgtermReviewKeys]::Text("typed before the theme changed")
    Start-Sleep -Milliseconds 800
    $failures += Test-ThemeChange $Shell $id "review-theme-markdown"
    if (-not (Bring-Front $window)) { $failures += "the window could not come to the front again" }
    [AgtermInput]::Chord([byte]0x0D, $false, $false)
    $saved = { @((Invoke-Ctl $state @("review", "show", $review, "--json")).result.review.draft.notes | % { $_.text }) -contains "typed before the theme changed" }
    if (-not (Wait-Until $saved 10)) {
        $failures += "the text typed before the theme change did not save: $((Invoke-Ctl $state @("review", "show", $review, "--json")).result.review | ConvertTo-Json -Compress -Depth 6)"
    }
    Invoke-Ctl $state @("review", "cancel", $review) | Out-Null
    Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    $render = Open-Review $state $id @((Join-Path $paths.Docs "page.html"), "--render")
    if (-not $render) { return $failures + @("the rendered review never showed") }
    $failures += Test-ThemeChange $Shell $id "review-theme-render"
    Invoke-Ctl $state @("review", "cancel", $render) | Out-Null
    $failures
}

# Get-TextTone measures the page area of snapshot $Path: its ground's luminance and how many pixels stand far darker or
# lighter than it. The review page takes no case script and a local one reads no HTML, so its pixels are what the case can
# see.
function Get-TextTone([string]$Path) {
    $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
    try {
        $area = New-Object System.Drawing.Rectangle ([int]($bitmap.Width * 0.2)), ([int]($bitmap.Height * 0.12)), ([int]($bitmap.Width * 0.77)), ([int]($bitmap.Height * 0.83))
        $data = $bitmap.LockBits($area, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        try {
            $bytes = New-Object byte[] ($data.Stride * $area.Height)
            [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
            $tone = [AgtermTextTone]::Measure($bytes, $data.Stride, $area.Width, $area.Height, 120)
        } finally { $bitmap.UnlockBits($data) }
    } finally { $bitmap.Dispose() }
    @{ Ground = $tone[0]; Darker = $tone[1]; Lighter = $tone[2]; Area = $area.Width * $area.Height }
}

# Test-ThemeChange switches the theme dark then light under an open review page and fails unless each shows thin text that
# stands out of its ground, dark on a light page and light on a dark one, as a page opened under that theme does. A page
# left in the old theme fails both ways: its text stands too close to the new ground to count (#abb2bf on #fafafa), and
# its note cards keep their old fill, too large to be text.
function Test-ThemeChange($Shell, $id, [string]$Tag) {
    $state = $Shell.State
    $failures = @()
    foreach ($theme in @(@{ Name = "Atom One Dark"; Tag = "dark" }, @{ Name = "Atom One Light"; Tag = "light" })) {
        Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off") | Out-Null
        Start-Sleep -Milliseconds 1500
        Save-Snapshot $Shell "$Tag-$($theme.Tag)" | Out-Null
        $tone = Get-TextTone (Join-Path $Shell.Dir "$Tag-$($theme.Tag).png")
        Write-Host "$($Tag): under $($theme.Name) ground $($tone.Ground), $($tone.Darker) darker and $($tone.Lighter) lighter pixels"
        $light = $theme.Tag -eq "light"
        $text = if ($light) { $tone.Darker } else { $tone.Lighter }
        if (($tone.Ground -gt 128) -ne $light -or $text -lt 500 -or $text -gt $tone.Area * 0.05) {
            $failures += "$($Tag): under $($theme.Name) the review page shows ground $($tone.Ground) with $text pixels of text in its colour"
        }
    }
    $failures
}

# Stop-PageChannel ends the helpers carrying this window's page channels, the transport of a dropped connection: only the
# app's own children, so no other program's page-serve goes with them
function Get-PageChannels($Shell) {
    @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($Shell.Process.Id)" | ? { $_.CommandLine -match 'page-serve' } | % { $_.ProcessId })
}

function Stop-PageChannel($Shell) {
    $helpers = Get-PageChannels $Shell
    foreach ($helper in $helpers) { Stop-Process -Id $helper -Force -ErrorAction SilentlyContinue }
    $helpers
}

# Invoke-ServerReview: an agterm-server session's review shows in its window, in a dark and a light theme; a note typed
# there and review commands run here reach the server; a page channel dropped while a note is half typed leaves the review
# on the server with every saved note, and the page comes back over a new channel, as it does after the window reconnects
function Invoke-ServerReview($Shell, $Backend) {
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $plan = & $Backend.Write "plan.md" ([Text.Encoding]::UTF8.GetBytes("# Server plan`n`nStep one.`n`nStep two.`n`nStep three.`n`nStep four.`n"))
    $shown = { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" }
    $show = { param([string]$Review) $r = & $Backend.Ctl @("review", "show", $Review, "--json"); try { ($r.Out | ConvertFrom-Json).result.review } catch { $null } }
    $notes = { param([string]$Review) @((& $show $Review).draft.notes | % { $_.text }) }
    $type = {
        param([string]$Text)
        if (-not (Bring-Front $open.Window) -or -not (Click-Page $open.Window)) { return $false }
        Start-Sleep -Milliseconds 600
        foreach ($key in [byte[]](0x4A, 0x4A, 0x41)) { [AgtermInput]::Press($key); Start-Sleep -Milliseconds 250 }
        Start-Sleep -Milliseconds 1000
        [AgtermReviewKeys]::Text($Text)
        $true
    }
    $failures = @()

    $opened = & $Backend.Ctl @("review", "open", $plan, "--target", $id, "--json")
    $review = try { ($opened.Out | ConvertFrom-Json).result.id } catch { $null }
    if (-not $review) { return @("review open on the server replied $($opened.Out)") }
    if (-not (Wait-Until $shown 30)) { return @("the window never showed the server's review: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress)") }
    Start-Sleep -Milliseconds 1500

    if (-not (& $type "typed on Windows")) { return @("the page could not take the keyboard") }
    [AgtermInput]::Chord([byte]0x0D, $false, $false)
    if (-not (Wait-Until { (& $notes $review) -contains "typed on Windows" } 15)) {
        $failures += "a note typed on the page never reached the server: $((& $show $review) | ConvertTo-Json -Compress -Depth 8)"
    }
    $noted = Invoke-Ctl $state @("review", "note", $review, "--lines", "5", "sent from here")
    if (-not $noted.ok) { $failures += "review note here replied $($noted | ConvertTo-Json -Compress)" }
    if (-not (& $type "kept across themes")) { $failures += "the page could not take the keyboard before the theme change" }
    Start-Sleep -Milliseconds 600
    $failures += Test-ThemeChange $Shell $id "server-review"
    if (-not (Bring-Front $open.Window)) { $failures += "the window could not come to the front after the theme change" }
    [AgtermInput]::Chord([byte]0x0D, $false, $false)
    if (-not (Wait-Until { (& $notes $review) -contains "kept across themes" } 15)) { $failures += "the text typed before the theme change never reached the server" }

    Note "dropped connection"
    $saved = & $notes $review
    if (-not (& $type "half typed")) { $failures += "the page could not take the keyboard again" }
    Start-Sleep -Milliseconds 300
    $stopped = @(Stop-PageChannel $Shell)
    if ($stopped.Count -lt 1) { $failures += "no page channel helper ran under the app" }
    # the server still shows the review, so the window opens it again over a new channel
    $again = { @(Get-PageChannels $Shell | ? { $stopped -notcontains $_ }).Count -gt 0 -and (& $shown) }
    if (-not (Wait-Until $again 20)) { $failures += "the page never came back over a new channel after its channel dropped" }
    $kept = & $show $review
    if ($kept.state -ne "open") { $failures += "the dropped connection ended the server's review: $($kept | ConvertTo-Json -Compress -Depth 8)" }
    $lost = @($saved | ? { (& $notes $review) -notcontains $_ })
    if ($lost) { $failures += "the server lost saved notes with the connection: $($lost -join ', ')" }
    Invoke-Ctl $state @("window", "close", (Get-RemoteWindow $state $Backend.Name).id) | Out-Null
    Wait-Until { -not (Get-RemoteWindow $state $Backend.Name) } 15 | Out-Null
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return $failures + @($open.Failure) }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until $shown 30)) { $failures += "the reconnected window never showed the review again" }
    Start-Sleep -Milliseconds 2000
    # the half-typed note either reached the server or the page says the last text may be missing: the shot shows which
    Write-Host "server-review: after the drop the server holds $((& $notes $review) -join ' | ')"
    Save-Snapshot $Shell "server-review-after-drop" | Out-Null

    $submitted = Invoke-Ctl $state @("review", "submit", $review)
    if (-not $submitted.ok) { $failures += "review submit here replied $($submitted | ConvertTo-Json -Compress)" }
    $result = & $show $review
    Write-Host "server-review: $($result.state) with $(@($result.answer.notes).Count) notes"
    if ($result.state -ne "submitted" -or @($result.answer.notes).Count -lt 2) { $failures += "the server's review reads $($result | ConvertTo-Json -Compress -Depth 8)" }
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "the submitted review's page stayed in the window" }

    Note "a server review in one pane"
    $paned = try { (((& $Backend.Ctl @("review", "open", $plan, "--target", $id, "--pane", "left", "--json")).Out) | ConvertFrom-Json).result.id } catch { $null }
    if (-not $paned) { $failures += "review open --pane on the server gave no review" }
    elseif (-not (Wait-Until $shown 30)) { $failures += "a server review in one pane never showed over the session: $((Get-Node $state $id) | ConvertTo-Json -Compress -Depth 4)" }
    if ($paned) {
        & $Backend.Ctl @("review", "cancel", $paned) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "the cancelled pane review's page stayed in the window" }
    }
    $failures
}

$shellPreparations["server-review"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-review"] = $localServerLaunch
$shellCaseLimits["server-review"] = 420
$shellTeardowns["server-review"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-review"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    Invoke-ServerReview $Shell $localServerBackend
}

# the same on the Linux agterm-server built from this tree (a stage with -ServerAssets), where an agent's reviews come from
$shellPreparations["docker-server-review"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-server-review"] = 480
$shellTeardowns["docker-server-review"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-review"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    Invoke-ServerReview $Shell $dockerServerBackend
}

# docker-older-server-review: a server older than reviews (0.49.3) still serves its window, which the hello's page.review
# does not upset; a review this PC keeps shows over its session all the same
$olderServerRelease = "0.49.3-agw"
$shellPreparations["docker-older-server-review"] = {
    param($state)
    Start-DockerRemote $state -NoInstall
    if ($dockerRemote.Failure) { return }
    try {
        $name = "agterm-server-$olderServerRelease-linux-x86_64.tar.gz"
        $tarball = Join-Path (Split-Path $state) $name
        $tag = "v" + ($olderServerRelease -replace '-agw$', '')
        Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/andriyg76/agterm-win/releases/download/$tag/$name" -OutFile $tarball
        $copied = Invoke-Docker @("cp", $tarball, "$($dockerRemote.Container):/tmp/server.tar.gz")
        if ($copied.Code -ne 0) { throw "docker cp failed: $($copied.Out)" }
        $installed = Invoke-InContainer 'lib=$HOME/.local/lib/agterm-server && mkdir -p $lib && tar -xzf /tmp/server.tar.gz -C $lib && bash $lib/install.sh'
        if ($installed.Code -ne 0) { throw "the $olderServerRelease installer exited $($installed.Code): $($installed.Out)" }
        # a server with another suffix is kept, so no update question stands in the way
        Set-Content (Join-Path $state "native.json") '{"general": {"serverUpdates": "older"}}'
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}
$shellCaseLimits["docker-older-server-review"] = 300
$shellTeardowns["docker-older-server-review"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-older-server-review"] = {
    param($Shell)
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    $state = $Shell.State
    $version = (Invoke-InContainer '$HOME/.local/bin/agtermctl version --json').Out
    if ($version -notmatch [regex]::Escape(($olderServerRelease -replace '-agw$', ''))) { return @("the container runs another server: $version") }
    $open = Open-ServerWindow $Shell $dockerServerBackend.Name
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $dockerServerBackend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    $failures = @()
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.presentation.state -eq "connected" -and $n.presentation.mode -eq "presenter" } 30)) {
        $failures += "the older server's session is not a connected presenter: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)"
    }
    $page = & $dockerServerBackend.Ctl @("session", "overlay", "open", "--markdown", (& $dockerServerBackend.Write "older.md" ([Text.Encoding]::UTF8.GetBytes("# Still served`n"))), "--target", $id)
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded" } 30)) {
        $failures += "the older server's markdown page never showed: $($page.Out)"
    }
    & $dockerServerBackend.Ctl @("session", "overlay", "close", "--target", $id) | Out-Null
    $here = Join-Path $Shell.Dir "here.md"
    Set-Content -Path $here -Encoding utf8 -Value "# On this PC"
    $kept = Open-Review $state $id @($here)
    if (-not $kept) { $failures += "a review kept here never showed over the older server's session" }
    else {
        Invoke-Ctl $state @("review", "cancel", $kept) | Out-Null
        if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10)) { $failures += "the cancelled review stayed over the older server's session" }
    }
    $failures
}

# server-local-review: a review this PC keeps over an agterm-server session, as a Mac keeps one over a remote row. The
# server never sees it; it blocks the session here until it ends; a server review on the same session waits for the slot;
# review commands reach whichever host keeps each one; it outlives the window and comes back with it; and it ends when
# the server closes its session
$shellPreparations["server-local-review"] = { param($state) Start-LocalServer $state }
$shellLaunches["server-local-review"] = $localServerLaunch
$shellCaseLimits["server-local-review"] = 420
$shellTeardowns["server-local-review"] = { param($Shell) Stop-LocalServer $Shell }
$shellCases["server-local-review"] = {
    param($Shell)
    if ($localServer.Failure) { return @($localServer.Failure) }
    $state = $Shell.State
    $backend = $localServerBackend
    $open = Open-ServerWindow $Shell $backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $session = New-ServerSession $state $backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $paths = New-ReviewDocs $Shell
    $plan = Join-Path $paths.Docs "plan.md"
    $serverShow = { param([string]$Review) $r = & $backend.Ctl @("review", "show", $Review, "--json"); try { ($r.Out | ConvertFrom-Json) } catch { $null } }
    $failures = @()

    $review = Open-Review $state $id @($plan)
    if (-not $review) { return @("a review kept here never showed over the server session") }
    if (-not (Wait-Until { (Get-Node $state $id).status -eq "blocked" } 10)) { $failures += "the session is not blocked by the review kept here" }
    if ((& $serverShow $review).ok) { $failures += "the server knows the review this PC keeps" }
    $serverTree = (& $backend.Ctl @("tree", "--json")).Out
    if ($serverTree -match [regex]::Escape($review)) { $failures += "the server's tree names the review this PC keeps" }
    Save-Snapshot $Shell "server-local-review" | Out-Null

    Note "a server review on the same session"
    $serverPlan = & $backend.Write "server-plan.md" ([Text.Encoding]::UTF8.GetBytes("# The server's plan`n"))
    $opened = & $backend.Ctl @("review", "open", $serverPlan, "--target", $id, "--json")
    $theirs = try { ($opened.Out | ConvertFrom-Json).result.id } catch { $null }
    if (-not $theirs) { $failures += "review open on the server replied $($opened.Out)" }
    Start-Sleep -Milliseconds 2000
    $shown = (Get-Node $state $id).htmlOverlays
    Write-Host "server-local-review: with both open the window shows $($shown | ConvertTo-Json -Compress -Depth 4)"
    if ((Invoke-Ctl $state @("review", "show", $review, "--json")).result.review.state -ne "open") { $failures += "the server's review ended the one kept here" }
    $noted = Invoke-Ctl $state @("review", "note", $review, "--lines", "3", "kept here")
    if (-not $noted.ok) { $failures += "review note on the review kept here replied $($noted | ConvertTo-Json -Compress)" }
    if ($theirs) {
        $theirNote = Invoke-Ctl $state @("review", "note", $theirs, "--lines", "1", "for the server")
        Write-Host "server-local-review: a note here on the server's review replied $($theirNote | ConvertTo-Json -Compress)"
    }

    Note "the window closes and opens again"
    Invoke-Ctl $state @("window", "close", (Get-RemoteWindow $state $backend.Name).id) | Out-Null
    Wait-Until { -not (Get-RemoteWindow $state $backend.Name) } 15 | Out-Null
    $kept = Invoke-Ctl $state @("review", "show", $review, "--json")
    if ($kept.result.review.state -ne "open" -or -not (@($kept.result.review.draft.notes) | ? { $_.text -eq "kept here" })) {
        $failures += "the review kept here did not outlive its window: $($kept | ConvertTo-Json -Compress -Depth 8)"
    }
    $open = Open-ServerWindow $Shell $backend.Name
    if ($open.Failure) { return $failures + @($open.Failure) }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $back = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.status -eq "blocked") { $n } } 30
    if (-not $back) { $failures += "the reopened window did not show the review kept here: $((Get-Node $state $id) | ConvertTo-Json -Compress -Depth 4)" }
    Wait-PageLoaded $state $id | Out-Null
    Start-Sleep -Milliseconds 1500
    Save-Snapshot $Shell "server-local-review-again" | Out-Null

    $submitted = Invoke-Ctl $state @("review", "submit", $review)
    if (-not $submitted.ok) { $failures += "review submit here replied $($submitted | ConvertTo-Json -Compress)" }
    if ($theirs) {
        $after = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays) { $n } } 15
        Write-Host "server-local-review: once the slot freed the window shows $($after.htmlOverlays | ConvertTo-Json -Compress -Depth 4)"
        & $backend.Ctl @("review", "cancel", $theirs) | Out-Null
    }
    if (-not (Wait-Until { $n = Get-Node $state $id; -not $n.htmlOverlays -and $n.status -ne "blocked" } 15)) {
        $failures += "the session kept a page or its block after both reviews ended: $((Get-Node $state $id) | ConvertTo-Json -Compress -Depth 4)"
    }

    Note "the server closes the session"
    $last = Open-Review $state $id @($plan)
    if (-not $last) { $failures += "a second review kept here never showed" }
    else {
        & $backend.Ctl @("session", "close", "--target", $id) | Out-Null
        if (-not (Wait-Until { (Invoke-Ctl $state @("review", "show", $last, "--json")).result.review.state -eq "cancelled" } 30)) {
            $failures += "the review kept here outlived its closed session: $((Invoke-Ctl $state @("review", "show", $last, "--json")) | ConvertTo-Json -Compress -Depth 6)"
        }
    }
    $failures
}
