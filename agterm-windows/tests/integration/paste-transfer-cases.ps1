# Pasting files and images (#504, upstream #1035): an image-only clipboard is saved as a PNG whose path is pasted, and
# files on the clipboard paste their paths, quoted when they need it. A server pane's copy is in server-panes.
# Dot-sourced by shell-cases.ps1.

# Set-ClipboardImage puts a 3x2 bitmap alone on the clipboard.
function Set-ClipboardImage {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $bitmap = New-Object System.Drawing.Bitmap 3, 2
    $bitmap.SetPixel(0, 0, [System.Drawing.Color]::Red)
    [System.Windows.Forms.Clipboard]::SetImage($bitmap)
    $bitmap.Dispose()
}

# Set-ClipboardFiles puts `$Paths` on the clipboard as Explorer's Copy does; PowerShell 7's Set-Clipboard has no -Path.
function Set-ClipboardFiles([string[]]$Paths) {
    Add-Type -AssemblyName System.Windows.Forms
    $list = New-Object System.Collections.Specialized.StringCollection
    $Paths | % { [void]$list.Add($_) }
    [System.Windows.Forms.Clipboard]::SetFileDropList($list)
}

# Paste-IntoPage clicks the middle of a page frame and presses Ctrl+V until `$Answered` returns something, up to three
# times: WebView2 takes focus from the click on its own thread, so under load a first Ctrl+V can land before it has it
# and never reach the page.
function Paste-IntoPage([IntPtr]$Frame, [scriptblock]$Answered) {
    $bounds = New-Object AgtermSnapshot+Rect
    [AgtermSnapshot]::GetWindowRect($Frame, [ref]$bounds) | Out-Null
    $x = [int](($bounds.Left + $bounds.Right) / 2); $y = [int](($bounds.Top + $bounds.Bottom) / 2)
    foreach ($attempt in 1..3) {
        [AgtermInput]::Drag($x, $y, $x, $y)
        Start-Sleep -Milliseconds 500
        [AgtermInput]::Stroke(0x56, $true)
        $answer = Wait-Until $Answered 10
        if ($answer) { return $answer }
        Note "Ctrl+V $attempt reached no page answer"
    }
    $null
}

$shellCases["paste-files-image"] = {
    param($Shell)
    $state = $Shell.State
    if (-not (Get-ShellWindow $Shell)) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id) { return @("session new failed") }
    if (-not (Wait-Prompt $state $id)) { return @("the shell never reached its prompt") }
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    $failures = @()
    # a long path wraps, so the pane's lines are joined first
    $screen = { ((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text) -replace "`r?`n", "" }

    Note "an image-only clipboard pastes the path of a PNG saved here"
    Set-ClipboardImage
    $pasted = Invoke-Ctl $state @("session", "paste", "--target", $id)
    $image = { if ((& $screen) -match '([A-Za-z]:\\[^"\s>]*clipboard-\d{8}-\d{6}\.png)') { $Matches[1] } }
    if (-not $pasted.ok) { $failures += "session paste of an image replied $($pasted | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { & $image } 15)) { $failures += "no saved image's path showed: $(& $screen)" }
    else {
        $path = & $image
        $bytes = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllBytes($path) } else { @() }
        if ($bytes.Count -lt 8 -or $bytes[1] -ne 0x50 -or $bytes[2] -ne 0x4E -or $bytes[3] -ne 0x47) { $failures += "$path is not a PNG" }
        Save-Snapshot $Shell "paste-image"
    }
    # Esc clears the prompt line for the next paste
    Invoke-Ctl $state @("session", "type", "--target", $id, [string][char]27) | Out-Null

    Note "files on the clipboard paste their paths, a path with a space quoted"
    $folder = Join-Path ([IO.Path]::GetTempPath()) "paste 504 $([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Force $folder | Out-Null
    $files = @("one-504.txt", "two 504.txt") | % { $f = Join-Path $folder $_; Set-Content -LiteralPath $f "x"; $f }
    Set-ClipboardFiles $files
    $pasted = Invoke-Ctl $state @("session", "paste", "--target", $id)
    $quoted = [regex]::Escape("`"$($files[0])`" `"$($files[1])`"")
    if (-not $pasted.ok) { $failures += "session paste of files replied $($pasted | ConvertTo-Json -Compress)" }
    elseif (-not (Wait-Until { (& $screen) -match $quoted } 15)) { $failures += "the files' paths never showed: $(& $screen)" }
    else { Save-Snapshot $Shell "paste-files" }
    Remove-Item -Recurse -Force $folder -ErrorAction SilentlyContinue
    $failures
}

# an --accept-files page takes a real Ctrl+V of files or an image as paths in its agterm:files event, never their
# contents (#408, upstream #1144); the page writes what came and submits it a moment later
$shellCases["page-accept-files"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $page = Join-Path $Shell.Dir "accept.html"
    Set-Content -Path $page -Encoding utf8 -Value ('<!doctype html><title>accept</title><body style="font:20px sans-serif">' +
        '<p>Paste files here</p><pre id="got"></pre><script>addEventListener("agterm:files", (e) => {' +
        'const v = e.detail.kind + "|" + e.detail.paths.join("|"); document.getElementById("got").textContent = e.detail.paths.join("\n");' +
        'setTimeout(() => agterm.request("session.overlay.submit", {args: {value: v}}), 1500); });</script></body>')
    $failures = @()
    $folder = Join-Path ([IO.Path]::GetTempPath()) "accept 408 $([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Force $folder | Out-Null
    $files = @("one-408.txt", "two 408.txt") | % { $f = Join-Path $folder $_; Set-Content -LiteralPath $f "x"; $f }
    foreach ($round in @(@{ Name = "files"; Set = { Set-ClipboardFiles $files } }, @{ Name = "image"; Set = { Set-ClipboardImage } })) {
        $open = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--js", "--accept-files", "--target", $id)
        if (-not $open.ok -or -not (Wait-PageLoaded $state $id)) { $failures += "the accepting page never loaded: $($open | ConvertTo-Json -Compress)$(Get-PageFault $state $id)"; break }
        if ((Get-Node $state $id).htmlOverlays[0].acceptFiles -ne $true) { $failures += "the tree does not read back acceptFiles" }
        & $round.Set
        if (-not (Bring-Front $window)) { $failures += "could not bring the window forward for real input"; break }
        $frame = [AgtermWin32]::VisibleChildren($window, "agterm-page-overlay") | Select-Object -First 1
        if (-not $frame) { $failures += "no visible page frame"; break }
        $pageID = $open.result.pageID
        $answer = Paste-IntoPage $frame { $o = (Invoke-Ctl $state @("session", "overlay", "result", "--page", $pageID)).result.pageOutcome; if ($o.outcome -eq "submitted") { $o } }
        Save-Snapshot $Shell "page-accept-$($round.Name)"
        if (-not $answer) { $failures += "the page never got the pasted $($round.Name)"; Invoke-Ctl $state @("session", "overlay", "close", "--target", $id) | Out-Null; continue }
        $kind, $paths = "$($answer.value)".Split("|")
        if ($kind -ne "paste") { $failures += "the $($round.Name) paste came as '$kind'" }
        if ($round.Name -eq "files") {
            if ((@($paths) -join "|") -ne ($files -join "|")) { $failures += "the page got '$($answer.value)', not the clipboard's files" }
        } elseif (@($paths).Count -ne 1 -or $paths -notmatch 'clipboard-\d{8}-\d{6}\.png$' -or -not (Test-Path -LiteralPath $paths)) {
            $failures += "the page got '$($answer.value)', not one saved PNG"
        }
        Wait-Until { -not (Get-Node $state $id).htmlOverlays } 10 | Out-Null
    }
    Remove-Item -Recurse -Force $folder -ErrorAction SilentlyContinue
    $failures
}
