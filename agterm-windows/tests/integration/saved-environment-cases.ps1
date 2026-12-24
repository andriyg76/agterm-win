# The saved environment variables reaching a running agterm (#885). Dot-sourced by shell-cases.ps1.

# A user variable and a PATH folder saved while agterm runs, as an installer does, are in a session opened afterwards; the
# user's PATH is put back in the teardown.
$savedEnvironment = @{ Path = $null; Kind = $null }
function Restore-SavedEnvironment {
    if ($null -eq $savedEnvironment.Path) { return }
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Environment", $true)
    try {
        if ($savedEnvironment.Kind) { $key.SetValue("Path", $savedEnvironment.Path, $savedEnvironment.Kind) } else { $key.DeleteValue("Path", $false) }
    } finally { $key.Close() }
    $savedEnvironment.Path = $null
    # removing it also tells every window that the variables changed
    [Environment]::SetEnvironmentVariable("AGTERM_TEST_SAVED", $null, "User")
}
$shellTeardowns["saved-environment"] = { param($Shell) Restore-SavedEnvironment }
$shellCases["saved-environment"] = {
    param($Shell)
    $state = $Shell.State
    $tools = Join-Path (Split-Path $state) "new-tools"
    New-Item -ItemType Directory -Force $tools | Out-Null
    Set-Content (Join-Path $tools "agterm-new-tool.cmd") "@echo new-tool-%AGTERM_TEST_SAVED%"
    $before = Invoke-Ctl $state @("session", "new", "--command", "cmd.exe /d /k")
    if (-not $before.ok) { return @("session new replied $($before | ConvertTo-Json -Compress)") }
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Environment", $true)
    try {
        $path = $key.GetValue("Path", "", "DoNotExpandEnvironmentNames")
        $savedEnvironment.Kind = if ($key.GetValueNames() -contains "Path") { $key.GetValueKind("Path") } else { $null }
        $savedEnvironment.Path = $path
        $key.SetValue("Path", ($path.TrimEnd(";") + ";" + $tools).TrimStart(";"), $(if ($savedEnvironment.Kind) { $savedEnvironment.Kind } else { "ExpandString" }))
    } finally { $key.Close() }
    [Environment]::SetEnvironmentVariable("AGTERM_TEST_SAVED", "41", "User")
    $failures = @()
    $id = $null
    $ran = Wait-Until {
        $made = Invoke-Ctl $state @("session", "new", "--command", "cmd.exe /d /k agterm-new-tool")
        $id = $made.result.id
        $text = Wait-Until { $t = (Invoke-Ctl $state @("session", "text", "--target", $id)).result.text; if ($t -match "new-tool-41|not recognized|>") { $t } } 5
        if ($text -match "new-tool-41") { $true } else { Invoke-Ctl $state @("session", "close", "--target", $id, "--terminate") | Out-Null }
    } 20
    if (-not $ran) { $failures += "a session opened after the install does not find the new program" } else { Note "a new session finds a program and a variable saved while agterm runs" }
    Restore-SavedEnvironment
    $gone = Wait-Until {
        $made = Invoke-Ctl $state @("session", "new", "--command", "cmd.exe /d /k agterm-new-tool")
        [bool](Wait-Until { (Invoke-Ctl $state @("session", "text", "--target", $made.result.id)).result.text -match "not recognized" } 3)
    } 20
    if (-not $gone) { $failures += "a session opened after the removal still finds the program" } else { Note "and no longer once they are removed" }
    $failures
}
