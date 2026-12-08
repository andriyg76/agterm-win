# A remote's agterm-server of another version is replaced only after the question (#333): the docker remote's agtermctl
# answers `version` with a made-up release, so its server reads older with the same suffix (Update is the default) or
# carries another suffix (no default). Dot-sourced by shell-cases.ps1 after docker-remote-cases.ps1, whose remote it uses;
# CI skips it with the other docker cases.

# the card's controls (NativeCard.cpp): buttons from 100 in AppDialog order, the radio list from 0xFF00
$versionUpdateButton = 100; $versionKeepButton = 101; $versionFirstChoice = 0xFF00
# the made-up version the remote answers with, and the one this build ships
$versionFake = [pscustomobject]@{ Fake = $null; Shipped = $null }

function Get-ShippedServerVersion {
    $line = Get-Content (Join-Path (Split-Path $ctl) "SERVER_RELEASE") -TotalCount 1 -ErrorAction SilentlyContinue
    if ($line) { ($line.Trim() -split '\s+')[1] }
}

# Set-FakeServerVersion wraps the server's own agtermctl, which the probe asks for the running server's version (#431):
# `version` answers $Version, anything else runs the real one, moved beside it. The next install unpacks the real one back.
function Set-FakeServerVersion([string]$Version) {
    $reply = '{"ok":true,"result":{"versions":{"server":"' + $Version + '","protocol":1,"catalog":1}}}'
    $script = "#!/bin/sh`nif [ `"`$1`" = version ]; then printf '%s\n' '$reply'; exit 0; fi`nexec `"`$HOME/.local/lib/agterm-server/agtermctl.real`" `"`$@`"`n"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script))
    Invoke-InContainer ('lib=$HOME/.local/lib/agterm-server && mv $lib/agtermctl $lib/agtermctl.real && echo ' + $encoded + ' | base64 -d > $lib/agtermctl && chmod +x $lib/agtermctl')
}

function Get-RemoteServerVersion {
    $out = (Invoke-InContainer '$HOME/.local/bin/agtermctl version --json').Out
    try { ($out | ConvertFrom-Json).result.versions.server } catch { $null }
}

# Prepare-VersionQuestion starts the docker remote with a fake server version; the classic card keeps the question a
# #32770 window, and a chosen launch keeps the first-start question out
function Prepare-VersionQuestion([string]$State, [scriptblock]$Fake) {
    Start-DockerRemote $State
    $shipped = Get-ShippedServerVersion
    if (-not $dockerRemote.Failure -and -not $shipped) { $dockerRemote.Failure = "no SERVER_RELEASE beside agtermctl" }
    if (-not $dockerRemote.Failure) {
        $made = & $Fake $shipped  # PowerShell names ignore case, so $fake would be the [scriptblock] parameter
        $set = Set-FakeServerVersion $made
        if ($set.Code -ne 0) { $dockerRemote.Failure = "could not fake the server version: $($set.Out)" }
        $versionFake.Fake = $made
        $versionFake.Shipped = $shipped
    }
    Set-Content (Join-Path $State "native.json") "{`"serverLaunch`": {`"$dockerRemoteName`": `"manual`"}, `"general`": {`"serverUpdates`": `"ask`"}}"
}

# Read-VersionQuestion waits for the card and returns its handle, text, default button id and the checked radio item
function Read-VersionQuestion($Shell) {
    $card = Wait-Until { [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | Select-Object -First 1 } 60
    if (-not $card) { return $null }
    Start-Sleep -Milliseconds 500
    $text = [AgtermWin32]::TextOf([AgtermSettings]::GetDlgItem($card, 0xFFFE)) + "`n" + [AgtermWin32]::TextOf([AgtermSettings]::GetDlgItem($card, 0xFFFF))
    $defid = [int64][AgtermSettings]::SendMessageW($card, 0x0400, [IntPtr]::Zero, [IntPtr]::Zero)  # DM_GETDEFID
    $default = if (($defid -shr 16) -eq 0x534B) { [int]($defid -band 0xFFFF) } else { 0 }  # DC_HASDEFID
    $checked = @(0..2 | ? { [int][AgtermSettings]::SendMessageW([AgtermSettings]::GetDlgItem($card, $versionFirstChoice + $_), 0x00F0, [IntPtr]::Zero, [IntPtr]::Zero) -eq 1 })  # BM_GETCHECK
    [pscustomobject]@{ Card = $card; Text = $text; Default = $default; Checked = $checked }
}

# Get-TreeFields names a tree reply's top-level fields, or its error, for a failure message
function Get-TreeFields($Reply) {
    if (-not $Reply.ok) { return "error $($Reply.error)" }
    ($Reply.result.tree.PSObject.Properties | ? { $_.Name -ne "workspaces" } | % { "$($_.Name)=$($_.Value)" }) -join " "
}

function Answer-VersionQuestion($Question, [int]$Button) {
    [AgtermWin32]::SendMessageW($Question.Card, 0x0466, [IntPtr]$Button, [IntPtr]::Zero) | Out-Null  # the card's click message
    Wait-Until { -not [AgtermSettings]::IsWindow($Question.Card) } 10
}

# A version backend names the remote and reads its server: `Failure` its preparation's failure, `Version` the version its
# agtermctl reports, `CtlEnv` what agtermctl.exe needs to address it, and `RunsUpdate` whether Update may install there;
# where it may not, the older case dismisses the question with Esc instead.
$dockerVersionBackend = [pscustomobject]@{
    Name = $dockerRemoteName
    Failure = { $dockerRemote.Failure }
    Version = { Get-RemoteServerVersion }
    CtlEnv = { @{} }
    RunsUpdate = $true
}

function Invoke-OlderAsks($Shell, $Backend) {
    $state = $Shell.State
    $failure = & $Backend.Failure
    if ($failure) { return @($failure) }
    $failures = @()
    $question = Read-VersionQuestion $Shell
    if (-not $question) { return @("no question for agterm-server $($versionFake.Fake) against $($versionFake.Shipped)") }
    Save-Snapshot $Shell "older-question" $question.Card
    if (-not $question.Text.Contains("agterm-server $($versionFake.Fake) installed; this agterm-win ships $($versionFake.Shipped)")) {
        $failures += "the question reads '$($question.Text)'"
    }
    if (-not $question.Text.Contains("The installed server is older.")) { $failures += "the question does not say the server is older" }
    if ($question.Default -ne $versionUpdateButton) { $failures += "the default button is $($question.Default), not Update" }
    if (($question.Checked -join ",") -ne "0") { $failures += "the from-now-on list starts with item(s) $($question.Checked -join ',') checked, not Keep asking" }
    if ($Backend.RunsUpdate) {
        if (-not (Answer-VersionQuestion $question $versionUpdateButton)) { return $failures + @("the question stayed up after Update") }
        if (-not (Wait-Until { (Get-AgtermWinLog $state) -match "server install exited [03]\b" } 180)) {
            $failures += "the install did not finish: $(((Get-AgtermWinLog $state) -split "`n" | Select-String 'server install' | Select-Object -Last 3) -join ' | ')"
        }
        $version = & $Backend.Version
        if ($version -ne $versionFake.Shipped) { $failures += "the remote's server reads $version after Update, not $($versionFake.Shipped)" }
    } else {
        # Esc dismisses the question, which keeps the installed server even where Update is the default (#498)
        [AgtermSettings]::SendMessageW($question.Card, 0x0111, [IntPtr]2, [IntPtr]::Zero) | Out-Null  # WM_COMMAND IDCANCEL
        if (-not (Wait-Until { -not [AgtermSettings]::IsWindow($question.Card) } 10)) { return $failures + @("Esc left the question up") }
        Start-Sleep 3
        if ((Get-AgtermWinLog $state) -match "server install exited") { $failures += "Esc still ran the install" }
        if ((& $Backend.Version) -ne $versionFake.Fake) { $failures += "the installed server changed after Esc" }
    }
    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the control socket did not answer after the question") }
    $tree = Invoke-Ctl $state @("tree")
    if ($tree.result.tree.serverUpdates -ne "ask") { $failures += "tree's serverUpdates reads '$($tree.result.tree.serverUpdates)', not ask after Keep asking; top-level fields: $(Get-TreeFields $tree)" }
    $failures
}

function Invoke-SuffixAsks($Shell, $Backend) {
    $state = $Shell.State
    $failure = & $Backend.Failure
    if ($failure) { return @($failure) }
    $failures = @()
    $question = Read-VersionQuestion $Shell
    if (-not $question) { return @("no question for agterm-server $($versionFake.Fake) against $($versionFake.Shipped)") }
    Save-Snapshot $Shell "suffix-question" $question.Card
    if (-not $question.Text.Contains("They are different builds (-agw.pre999 and ")) { $failures += "the question reads '$($question.Text)'" }
    if ($question.Default -eq $versionUpdateButton -or $question.Default -eq $versionKeepButton) {
        $failures += "button $($question.Default) is the default where none should be"
    }
    # Update older from now on, then keep the installed server
    [AgtermSettings]::SendMessageW([AgtermSettings]::GetDlgItem($question.Card, $versionFirstChoice + 2), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null  # BM_CLICK
    Save-Snapshot $Shell "suffix-question-older" $question.Card
    if (-not (Answer-VersionQuestion $question $versionKeepButton)) { return $failures + @("the question stayed up after Keep installed") }

    if (-not (Wait-Until { (Invoke-Ctl $state @("tree")).ok } 30)) { return $failures + @("the control socket did not answer after the question") }
    $tree = Invoke-Ctl $state @("tree")
    if ($tree.result.tree.serverUpdates -ne "older") { $failures += "tree's serverUpdates reads '$($tree.result.tree.serverUpdates)', not older; top-level fields: $(Get-TreeFields $tree)" }
    if ((Get-Saved $state).general.serverUpdates -ne "older") { $failures += "native.json does not keep serverUpdates older" }
    if (-not (Wait-Until { (Get-AgtermWinLog $state).Contains("keep, from now on older") } 10)) { $failures += "the log does not record the answer" }
    if ((Get-AgtermWinLog $state) -match "server install exited") { $failures += "Keep installed still ran the install" }
    if ((& $Backend.Version) -ne $versionFake.Fake) { $failures += "the installed server changed after Keep installed" }

    Note "agtermctl server install refuses another version without --if-different, and keeps it with keep"
    $ErrorActionPreference = "Continue"
    $variables = @{ AGTERM_STATE_DIR = $state } + (& $Backend.CtlEnv)
    foreach ($key in $variables.Keys) { [Environment]::SetEnvironmentVariable($key, $variables[$key]) }
    try {
        $refused = (& $ctl server install $Backend.Name 2>&1 | Out-String).Trim(); $refusedCode = $LASTEXITCODE
        $kept = (& $ctl server install $Backend.Name --if-different keep 2>&1 | Out-String).Trim(); $keptCode = $LASTEXITCODE
    } finally { foreach ($key in $variables.Keys) { [Environment]::SetEnvironmentVariable($key, $null) } }
    if ($refusedCode -ne 5 -or -not $refused.Contains("Pass --if-different")) { $failures += "server install without the flag exited $refusedCode`: $refused" }
    if ($keptCode -ne 0 -or -not $kept.Contains("kept agterm-server $($versionFake.Fake)")) { $failures += "server install --if-different keep exited $keptCode`: $kept" }
    $failures
}

$olderFake = { param($shipped) "0.0.1" + ($(if ($shipped.Contains("-")) { $shipped.Substring($shipped.IndexOf("-")) } else { "" })) }
$suffixFake = { param($shipped) ($shipped -split "-")[0] + "-agw.pre999" }

$shellPreparations["docker-server-older-asks"] = {
    param($state)
    # 0.0.1 is below any release, with the shipped version's own suffix
    Prepare-VersionQuestion $state $olderFake
}
$shellLaunches["docker-server-older-asks"] = @{ Arguments = "--wsl $dockerRemoteName"; CaseWaits = $true }
$shellCaseLimits["docker-server-older-asks"] = 300
$shellTeardowns["docker-server-older-asks"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-older-asks"] = { param($Shell) Invoke-OlderAsks $Shell $dockerVersionBackend }

$shellPreparations["docker-server-suffix-asks"] = {
    param($state)
    # the shipped x.y.z with a suffix no release carries
    Prepare-VersionQuestion $state $suffixFake
}
$shellLaunches["docker-server-suffix-asks"] = @{ Arguments = "--wsl $dockerRemoteName"; CaseWaits = $true }
$shellCaseLimits["docker-server-suffix-asks"] = 240
$shellTeardowns["docker-server-suffix-asks"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-suffix-asks"] = { param($Shell) Invoke-SuffixAsks $Shell $dockerVersionBackend }
