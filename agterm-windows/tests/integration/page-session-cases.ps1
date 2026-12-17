# session.page and session.companion.page (#125): a page session and a page companion are sidebar rows showing a page, read
# back as content "page", refuse what acts on a terminal, and close as a row when their page closes. Dot-sourced by shell-cases.ps1.

$shellCases["page-sessions"] = {
    param($Shell)
    $state = $Shell.State
    $page = Join-Path $PSScriptRoot "fixtures\overlay-page.html"
    if (-not (Test-Path $page)) { return @("missing fixture $page") }
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()

    Note "a page session after the session"
    $row = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--page", "--follow", "--target", $id)
    $rowID = $row.result.id
    if (-not $row.ok -or -not $rowID -or -not $row.result.pageID) { return @("session page replied $($row | ConvertTo-Json -Compress)") }
    $node = Wait-Until {
        $n = Get-Node $state $rowID
        if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n }
    } 45
    if (-not $node) { $failures += "the page row never loaded: $(Get-Node $state $rowID | ConvertTo-Json -Compress -Depth 4)" }
    elseif ($node.content -ne "page" -or $node.parent) { $failures += "the page row reads content '$($node.content)' parent '$($node.parent)'" }
    $order = @(Get-SessionNodes $state | % { $_.id })
    if ([array]::IndexOf($order, $rowID) -ne [array]::IndexOf($order, $id) + 1) { $failures += "the page row is not right after its anchor: $($order -join ',')" }
    Save-Snapshot $Shell "page-session"
    $typed = Invoke-Ctl $state @("session", "type", "dir", "--target", $rowID)
    if ($typed.error -ne "session.type: not available on a page session") { $failures += "typing into the page row replied $($typed | ConvertTo-Json -Compress)" }

    Note "a page companion under the session"
    $companion = Invoke-Ctl $state @("session", "overlay", "open", "--html", $page, "--companion", "--target", $id)
    $companionID = $companion.result.id
    if (-not $companion.ok -or $companion.result.parent -ne $id) { $failures += "session companion page replied $($companion | ConvertTo-Json -Compress)" }
    elseif ((Get-Node $state $companionID).content -ne "page") { $failures += "the page companion reads $(Get-Node $state $companionID | ConvertTo-Json -Compress)" }

    Note "closing a page row's page closes the row"
    Invoke-Ctl $state @("session", "overlay", "close", "--target", $rowID) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $rowID) } 10)) { $failures += "the page row outlived its page" }
    if (-not (Get-Node $state $id)) { $failures += "closing the page row closed its anchor" }
    $failures
}

# a markdown file as a page session and as a page companion (agterm #1244): each row loads the file and names it
$shellCases["page-sessions-markdown"] = {
    param($Shell)
    $state = $Shell.State
    $notes = Join-Path $Shell.Dir "page-notes.md"
    Set-Content -Path $notes -Encoding utf8 -Value @("# Page notes", "", "- **bold** and ``code``")
    $id = New-PowerShellSession $state
    if (-not $id -or -not (Wait-Prompt $state $id)) { return @("the session never reached its prompt") }
    $failures = @()
    foreach ($kind in @("--page", "--companion")) {
        Note "a markdown page row ($kind)"
        $row = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", $notes, $kind, "--target", $id)
        $rowID = $row.result.id
        if (-not $row.ok -or -not $rowID) { $failures += "$kind replied $($row | ConvertTo-Json -Compress)"; continue }
        $page = Wait-Until { $n = Get-Node $state $rowID; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n.htmlOverlays[0] } } 45
        if (-not $page) { $failures += "the $kind row never loaded: $(Get-Node $state $rowID | ConvertTo-Json -Compress -Depth 4)"; continue }
        if (-not $page.markdown) { $failures += "the $kind row does not name the markdown file: $($page | ConvertTo-Json -Compress)" }
        $node = Get-Node $state $rowID
        if ($node.content -ne "page") { $failures += "the $kind row reads content '$($node.content)'" }
        if ($kind -eq "--companion" -and $node.parent -ne $id) { $failures += "the companion's parent is '$($node.parent)', not $id" }
        if ($kind -eq "--page") { Save-Snapshot $Shell "page-session-markdown" }
    }
    Note "a missing markdown file as a page row"
    $absent = Invoke-Ctl $state @("session", "overlay", "open", "--markdown", (Join-Path $Shell.Dir "absent.md"), "--page", "--target", $id)
    if ($absent.ok) {
        $failed = Wait-Until { $n = Get-Node $state $absent.result.id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "failed") { $n.htmlOverlays[0] } } 20
        if (-not $failed) { $failures += "a missing file's page row neither refused nor failed: $(Get-Node $state $absent.result.id | ConvertTo-Json -Compress -Depth 4)" }
    }
    $failures
}
