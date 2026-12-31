# Cases with the interface in another language (#549): `app language <tag>` switches the running app, and each case
# photographs what it draws, so a review sees texts cut short or crowded where a language runs longer than English.
# The checks stay language-free: a tab opens its menu under itself, Settings and the palettes open, every shot is saved.
# They run on request only, named in full (when a catalog or the drawn parts change, and before a release), never in
# CI's run of every case. AGTERM_WIN_TEST_LANGUAGE picks the language, uk when unset; any tag manifest.json lists works.
$localizedLanguage = if ($env:AGTERM_WIN_TEST_LANGUAGE) { $env:AGTERM_WIN_TEST_LANGUAGE } else { "uk" }

# Use-Language switches the app to `$Tag` and checks every read side agrees; it returns the failures.
function Use-Language($Shell, [string]$Tag) {
    $reply = Invoke-Ctl $Shell.State @("app", "language", $Tag)
    if (-not $reply.ok -or $reply.result.text -ne $Tag) { return @("app language $Tag answered $($reply | ConvertTo-Json -Compress)") }
    $failures = @()
    $tree = (Invoke-Ctl $Shell.State @("tree")).result.tree
    if ($tree.language -ne $Tag) { $failures += "tree reads language '$($tree.language)', not $Tag" }
    $shown = @((Invoke-Ctl $Shell.State @("locale", "list")).result.locales | ? { $_.active } | % { $_.tag })
    if (($shown -join ",") -ne $Tag) { $failures += "locale list marks '$($shown -join ",")' shown, not $Tag" }
    $saved = (Get-Saved $Shell.State).general.language
    if ($saved -ne $Tag) { $failures += "native.json keeps language '$saved', not $Tag" }
    $failures
}

# Get-CatalogSection is one section of a bundled catalog, as the app reads it.
function Get-CatalogSection([string]$Tag, [string]$Section) {
    $file = Join-Path $PSScriptRoot "..\..\Resources\locales\$Tag.json"
    (Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json).$Section
}

# Get-UntranslatedEnglish is every English text whose translation in the language reads otherwise: seen on screen in
# that language, such a text did not come from the catalog
function Get-UntranslatedEnglish([string]$Tag) {
    $flat = {
        param($Node, [hashtable]$Into, [string]$Prefix)
        foreach ($p in $Node.PSObject.Properties) {
            if ($p.Value -is [string]) { $Into["$Prefix$($p.Name)"] = $p.Value } else { & $flat $p.Value $Into "$Prefix$($p.Name)." }
        }
    }
    $folder = Join-Path $PSScriptRoot "..\..\Resources\locales"
    $en = @{}; $other = @{}
    & $flat (Get-Content (Join-Path $folder "en.json") -Raw -Encoding UTF8 | ConvertFrom-Json) $en ""
    & $flat (Get-Content (Join-Path $folder "$Tag.json") -Raw -Encoding UTF8 | ConvertFrom-Json) $other ""
    $set = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($key in $en.Keys) {
        if ($en[$key] -notmatch "\{\{" -and $other.ContainsKey($key) -and $other[$key] -ne $en[$key]) { [void]$set.Add($en[$key]) }
    }
    $set
}

# the title bar's tabs keep the names the language gives them: each opens its own menu right under it, the tabs that do
# not fit go under "…", and every menu is photographed
$shellCases["localized-title-bar"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @(Use-Language $Shell $localizedLanguage)
    if ($failures.Count) { return $failures }
    $names = @{}
    (Get-CatalogSection $localizedLanguage "menuBar").PSObject.Properties | % { $names[$_.Name] = $_.Value }
    $processId = $Shell.Process.Id
    $sidebarPts = (Invoke-Ctl $Shell.State @("tree")).result.tree.sidebarWidth
    if (-not $sidebarPts) { $sidebarPts = 220 }
    # the bar is drawn again for the new names
    Start-Sleep -Milliseconds 500
    $bar = Get-Bar $window $sidebarPts -Names $names
    Save-Snapshot $Shell "$localizedLanguage-title-bar"
    foreach ($key in @("session", "edit", "view", "navigate", "window", "help")) {
        if ($bar.Hidden -contains (Get-Culture).TextInfo.ToTitleCase($key)) { continue }
        if (-not $bar.Spans[$key]) { $failures += "no $key tab in the layout"; continue }
        Send-Click $window (Get-Centre $bar $key) $bar.MenuMiddle
        $menu = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
        if (-not $menu) { $failures += "$($names[$key]) ($key) opened no menu"; continue }
        $under = Get-ScreenPoint $window $bar.Spans[$key][0] $bar.ContentTop
        $rect = New-Object AgtermWin32+Rect
        [AgtermWin32]::GetWindowRect($menu, [ref]$rect) | Out-Null
        if ([Math]::Abs($rect.Left - $under.X) -gt 12) {
            $failures += "$($names[$key]) ($key) opened its menu at x $($rect.Left), not under the tab at $($under.X): the tabs are measured wrong"
        }
        Save-ScreenSnapshot $Shell "$localizedLanguage-$key-menu"
        Send-Escape $menu
        if (-not (Wait-Until { [AgtermWin32]::Visible($processId, "#32768").Count -eq 0 } 5)) { $failures += "Escape did not close $key's menu" }
    }
    if ($bar.Spans["more"]) {
        Send-Click $window (Get-Centre $bar "more") $bar.MenuMiddle
        $more = Wait-Until { [AgtermWin32]::Visible($processId, "#32768") | Select-Object -First 1 } 5
        if (-not $more) { $failures += "… opened no menu" } else {
            Save-ScreenSnapshot $Shell "$localizedLanguage-more-menu"
            Send-Escape $more
        }
    }
    $failures
}

# every Settings tab in the language, photographed in turn; the Language tab lists the language by its own name
$shellCases["localized-settings"] = {
    param($Shell)
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @(Use-Language $Shell $localizedLanguage)
    if ($failures.Count) { return $failures }
    $settings = Open-Settings $Shell $window "general"
    if (-not $settings) { return @("Settings did not open") }
    $title = [AgtermWin32]::TextOf($settings)
    $expected = (Get-CatalogSection $localizedLanguage "settings").title
    if ($title -ne $expected) { $failures += "Settings is titled '$title', not '$expected'" }
    $tabs = @("general", "appearance", "interface", "language", "notifications", "agentStatus", "keyMapping", "phones", "ssh", "system")
    for ($i = 0; $i -lt $tabs.Count; $i++) {
        Start-Sleep -Milliseconds 300
        Save-Snapshot $Shell "$localizedLanguage-settings-$($i + 1)-$($tabs[$i])" $settings
        if ($tabs[$i] -eq "language") {
            $endonym = (Get-Content (Join-Path $PSScriptRoot "..\..\Resources\locales\manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json).locales |
                ? { $_.tag -eq $localizedLanguage } | % { $_.endonym }
            $row = Find-ComboRow $settings "language" $endonym
            if ($row -lt 1) { $failures += "the Language list has no '$endonym' row" }
        }
        Next-Tab $settings
    }
    if (-not (Close-Settings $settings $false)) { $failures += "Cancel did not close Settings" }
    $failures
}

# the session and command palettes in the language
$shellCases["localized-palette"] = {
    param($Shell)
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $failures = @(Use-Language $Shell $localizedLanguage)
    if ($failures.Count) { return $failures }
    foreach ($name in @("alpha-api", "beta-web")) {
        $reply = Invoke-Ctl $Shell.State @("session", "new", "--name", $name, "--command", "cmd.exe /d /k")
        if (-not $reply.ok) { return $failures + @("session new $name failed: $($reply | ConvertTo-Json -Compress)") }
    }
    $script:InFront = Bring-Front $window
    if (-not $script:InFront) { [AgtermInput]::FocusOn(([AgtermWin32]::VisibleChildren($window, "agterm-native") | Select-Object -First 1)) }
    foreach ($shift in @($false, $true)) {
        $label = if ($shift) { "command" } else { "session" }
        $palette = Open-Palette $window $shift
        if (-not $palette) { $failures += "the $label palette did not open"; continue }
        Wait-Until { @(Get-Rows $palette).Count -ge 2 } 5 | Out-Null
        Save-Snapshot $Shell "$localizedLanguage-$label-palette"
        # every row of the list, not only those on screen, kept beside the shots; a part of a row that is still the
        # English of a text the language translates otherwise came from somewhere other than the catalog
        $rows = @(Get-Rows $palette)
        Set-Content (Join-Path $Shell.Dir "$localizedLanguage-$label-palette.txt") $rows -Encoding UTF8
        $english = Get-UntranslatedEnglish $localizedLanguage
        foreach ($row in $rows) {
            foreach ($part in ($row -split "`t")[0] -split " \u203A ") {
                if ($english.Contains($part.Trim())) { $failures += "the $label palette shows English: $row" }
            }
        }
        Send-Key $palette.Edit 0x1B
        if (-not (Wait-Until { -not (Get-Palette $window) } 5)) { $failures += "Escape left the $label palette open" }
    }
    $failures
}

foreach ($name in @("localized-title-bar", "localized-settings", "localized-palette")) { [void]$shellOnRequest.Add($name) }
