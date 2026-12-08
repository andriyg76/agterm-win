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
