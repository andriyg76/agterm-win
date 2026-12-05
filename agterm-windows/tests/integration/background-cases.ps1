# session.background (#126): image, text and color backgrounds, a pane override over the session's, clear, the tree read-back
# and the Mac's refusals. Dot-sourced by shell-cases.ps1.

$shellCases["session-background"] = {
    param($Shell)
    $state = $Shell.State
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    Invoke-Ctl $state @("session", "select", $id) | Out-Null
    $failures = @()
    $log = Join-Path $state "agterm-win.log"
    $set = { param([string[]]$Arguments) Invoke-Ctl $state (@("session", "background") + $Arguments + @("--target", $id)) }

    Add-Type -AssemblyName System.Drawing
    $image = Join-Path $Shell.Dir "background.png"
    $bitmap = New-Object System.Drawing.Bitmap 320, 200
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.Clear([System.Drawing.Color]::FromArgb(255, 40, 90, 160))
    $graphics.FillEllipse([System.Drawing.Brushes]::Orange, 60, 20, 200, 160)
    $graphics.Dispose()
    $bitmap.Save($image, [System.Drawing.Imaging.ImageFormat]::Png)
    $bitmap.Dispose()

    Note "image"
    $reply = & $set @("image", $image, "--opacity", "0.5", "--fit", "cover", "--position", "top-left", "--repeat")
    if (-not $reply.ok) { $failures += "image replied $($reply | ConvertTo-Json -Compress)" }
    $node = Get-Node $state $id
    if ($node.background.kind -ne "image" -or $node.background.imagePath -ne $image -or $node.background.fit -ne "cover" -or
        $node.background.position -ne "top-left" -or $node.background.repeats -ne $true -or $node.background.opacity -ne 0.5) {
        $failures += "the image reads back $($node.background | ConvertTo-Json -Compress)"
    }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "background-image"

    Note "text"
    $reply = & $set @("text", "PROD", "--color", "#ff5050", "--opacity", "0.35")
    if (-not $reply.ok) { $failures += "text replied $($reply | ConvertTo-Json -Compress)" }
    $node = Get-Node $state $id
    if ($node.background.kind -ne "text" -or $node.background.text -ne "PROD" -or $node.background.colorHex -ne "#ff5050") {
        $failures += "the text reads back $($node.background | ConvertTo-Json -Compress)"
    }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "background-text"

    Note "a split pane's own color over the session's text"
    Invoke-Ctl $state @("session", "split", "on", "--target", $id) | Out-Null
    if (-not (Wait-Until { (Get-Node $state $id).hasSplit } 10)) { $failures += "the split never opened" }
    $reply = & $set @("color", "#203040", "--pane", "right")
    if (-not $reply.ok) { $failures += "a pane color replied $($reply | ConvertTo-Json -Compress)" }
    $node = Get-Node $state $id
    if ($node.paneBackgrounds.right.kind -ne "color" -or $node.paneBackgrounds.right.colorHex -ne "#203040" -or $node.background.kind -ne "text") {
        $failures += "the pane override reads back $($node.paneBackgrounds | ConvertTo-Json -Compress) over $($node.background | ConvertTo-Json -Compress)"
    }
    Start-Sleep -Milliseconds 500
    Save-Snapshot $Shell "background-pane"

    Note "refusals"
    $gif = & $set @("image", (Join-Path $Shell.Dir "wall.gif"))
    if ($gif.error -notlike "unsupported image (PNG or JPEG only):*") { $failures += "a GIF replied $($gif | ConvertTo-Json -Compress)" }
    $missing = & $set @("image", (Join-Path $Shell.Dir "missing.png"))
    if ($missing.error -notlike "no such image file:*") { $failures += "a missing file replied $($missing | ConvertTo-Json -Compress)" }
    $scratch = & $set @("color", "#ffffff", "--pane", "scratch")
    if ($scratch.error -ne "session has no scratch terminal") { $failures += "a scratch with none replied $($scratch | ConvertTo-Json -Compress)" }

    Note "clear"
    & $set @("clear") | Out-Null
    & $set @("clear", "--pane", "right") | Out-Null
    $node = Get-Node $state $id
    if ($node.background -or $node.paneBackgrounds) { $failures += "clear left $($node.background | ConvertTo-Json -Compress) $($node.paneBackgrounds | ConvertTo-Json -Compress)" }
    if (Test-Path $log) {
        $undrawn = @(Get-Content $log -Encoding UTF8 | ? { $_ -match "session background .* could not be drawn" })
        if ($undrawn) { $failures += "the renderer logged: $($undrawn -join ' | ')" }
    }
    $failures
}
