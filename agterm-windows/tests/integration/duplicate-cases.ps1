# Duplicate Session and Duplicate as Companion: a copy in the source's folder with its launch program, after it or as its
# companion, from File, a session row's menu and agtermctl. Dot-sourced by shell-cases.ps1 after palette-cases.ps1 and
# sidebar-menu-cases.ps1, whose Run-Command, Open-RowMenu and Choose-MenuItem it uses.

function Wait-Copy([string]$State, [string[]]$Before, [string]$Cwd) {
    Wait-Until {
        Get-SessionNodes $State | ? { $Before -notcontains $_.id -and $_.cwd -eq (ConvertTo-WirePath $Cwd) } | Select-Object -First 1
    } 20
}

$shellCases["duplicate-session"] = {
    param($Shell)
    $state = $Shell.State
    $window = Get-ShellWindow $Shell
    if (-not $window) { return @("no visible agterm-shell window") }
    $folder = Join-Path $state "dup-src"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $source = New-PowerShellSession $state @("--name", "src")
    if (-not $source -or -not (Wait-Prompt $state $source)) { return @("the source session never reached its prompt") }
    Get-SessionNodes $state | ? { $_.id -ne $source } | % { Invoke-Ctl $state @("session", "close", "--target", $_.id) | Out-Null }
    Invoke-Ctl $state @("session", "type", "--target", $source, "cd '$folder'`r") | Out-Null
    if (-not (Wait-Until { (Get-Node $state $source).cwd -eq (ConvertTo-WirePath $folder) } 15)) { return @("the source never reported $folder") }
    $failures = @()

    Note "Session > Duplicate Session"
    Invoke-Ctl $state @("session", "select", "--target", $source) | Out-Null
    $before = @(Get-SessionNodes $state | % { $_.id })
    if (-not (Run-Command $window "duplicate session" "Duplicate Session")) { return @("the command palette has no Duplicate Session") }
    $copy = Wait-Copy $state $before $folder
    if (-not $copy) { $failures += "Duplicate Session made no session in $folder" }
    else {
        $ids = @(Get-SessionNodes $state | % { $_.id })
        if ($ids.IndexOf($copy.id) -ne $ids.IndexOf($source) + 1) { $failures += "the duplicate is not right after its source" }
        if ($copy.parent) { $failures += "Duplicate Session made a companion" }
        if (-not $copy.active) { $failures += "the duplicate is not selected" }
        if (-not (Wait-Prompt $state $copy.id)) { $failures += "the duplicate never reached a PowerShell prompt" }
        Invoke-Ctl $state @("session", "close", "--target", $copy.id) | Out-Null
    }

    Note "row menu > Duplicate as Companion"
    $before = @(Get-SessionNodes $state | % { $_.id })
    $menu = Open-RowMenu $Shell $window 0
    if (-not $menu) { return $failures + "a right click on the session row opened no menu" }
    if (-not (Choose-MenuItem $Shell $menu "Duplicate as Companion")) { return $failures + "the session row's menu has no Duplicate as Companion" }
    $companion = Wait-Copy $state $before $folder
    if (-not $companion) { $failures += "Duplicate as Companion made no session in $folder" }
    elseif ($companion.parent -ne $source) { $failures += "the companion's parent is '$($companion.parent)', not the source" }

    Note "agtermctl"
    $duplicate = Invoke-Ctl $state @("session", "duplicate", "--target", $source)
    if (-not $duplicate.ok -or -not (Wait-Until { Get-Node $state $duplicate.result.id } 10)) { $failures += "session duplicate failed: $($duplicate.error)" }
    $nested = Invoke-Ctl $state @("session", "duplicate", "--companion", "--target", $source)
    if (-not $nested.ok -or $nested.result.parent -ne $source) { $failures += "session duplicate --companion answered parent '$($nested.result.parent)': $($nested.error)" }
    $failures
}
