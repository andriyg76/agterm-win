# docker-server-click-file (#443): a path Ctrl+clicked in a server pane goes to the Linux agterm-server as `link.click`,
# which opens the page from its own files and hands it to this window; a path the server cannot find opens nothing. No
# local-server twin: agterm-server-win's link resolution reads POSIX paths only. Dot-sourced by shell-cases.ps1 after
# server-panes-cases.ps1 and link-open-cases.ps1, whose backend and click helpers it uses.

function Invoke-ServerClickFile($Shell, $Backend) {
    $state = $Shell.State
    $open = Open-ServerWindow $Shell $Backend.Name
    if ($open.Failure) { return @($open.Failure) }
    $window = $open.Window
    $session = New-ServerSession $state $Backend
    if ($session.Failure) { return @($session.Failure) }
    $id = $session.Id
    Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
    if (-not (Wait-Until { $n = Get-Node $state $id; $n.presentation.state -eq "connected" -and $n.presentation.mode -eq "presenter" } 30)) {
        return @("presentation is not a connected presenter: $((Get-Node $state $id).presentation | ConvertTo-Json -Compress)")
    }
    if (-not (Wait-Until { (Get-PaneText $state $id "left") -match $Backend.Prompt } 30)) { return @("the server pane never showed a prompt") }
    $path = & $Backend.Write "clicked.md" ([Text.Encoding]::UTF8.GetBytes("# Clicked on the server`n`nopened by **link.click**`n"))
    $terminal = Get-LargestTerminal $window
    if (-not $terminal) { return @("no terminal pane in the server window") }
    $failures = @()

    Note "a server path opens the server's page"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s\n' $path`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($path) } 15)) { return @("$path never printed on the first row") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    $node = Wait-Until { $n = Get-Node $state $id; if ($n.htmlOverlays -and $n.htmlOverlays[0].state -eq "loaded") { $n } } 30
    if (-not $node) {
        $failures += "a Ctrl+click on the server's $path showed no page: $((Get-Node $state $id).htmlOverlays | ConvertTo-Json -Compress -Depth 4)"
    } else {
        if ($node.htmlOverlays[0].markdown -ne $path) { $failures += "the server page is $($node.htmlOverlays[0] | ConvertTo-Json -Compress -Depth 4), not $path" }
        Start-Sleep -Milliseconds 800
        Save-Snapshot $Shell "server-click-markdown" $window
    }
    & $Backend.Ctl @("session", "overlay", "close", "--target", $id) | Out-Null
    if (-not (Wait-Until { -not (Get-Node $state $id).htmlOverlays } 15)) { $failures += "closing the clicked server page left it on Windows" }

    Note "a path the server does not have opens nothing"
    $missing = "/home/agterm/pages/missing.md"
    Invoke-Ctl $state @("session", "type", "--target", $id, "clear; printf '%s\n' $missing`r") | Out-Null
    if (-not (Wait-Until { (Get-PaneText $state $id "left").StartsWith($missing) } 15)) { return $failures + @("$missing never printed on the first row") }
    [AgtermLinkClick]::CtrlClick($terminal, 14, 10)
    Start-Sleep -Seconds 3
    if ((Get-Node $state $id).htmlOverlays) { $failures += "a click on a path the server does not have opened a page" }
    $failures
}

# no closures here: run.ps1 dot-sources the case files into its script scope, which a GetNewClosure module cannot see
$shellPreparations["docker-server-click-file"] = { param($state) Start-DockerRemote $state }
$shellCaseLimits["docker-server-click-file"] = 300
$shellTeardowns["docker-server-click-file"] = { param($Shell) Stop-DockerRemote $Shell }
$shellCases["docker-server-click-file"] = { param($Shell) if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }; Invoke-ServerClickFile $Shell $dockerServerBackend }
