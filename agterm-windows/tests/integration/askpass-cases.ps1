# docker-ssh-askpass (#588): a server window over Windows OpenSSH asks for what ssh asks: an unknown host key, then a
# password, in classic cards the case answers through the cards' own controls. Each way a login can end leaves no ssh.exe
# of agterm's (nor its conhost) within 5 s, and the strip names why: Don't Connect, Cancel, a wrong password three times,
# and Stop (the window closed after a working login). A one-shot command over ssh returns on its own and leaves no ssh.
# The container's sshd takes a password for agterm, reached through Host blocks in the user's ssh config with no key;
# agterm's own ssh asks, as `BatchMode=no` lets it. Dot-sourced by shell-cases.ps1 after docker-remote-cases.ps1.

$askpassHostKey = "agterm-588-hostkey"
$askpassPassword = "agterm-588-password"
$askpassKey = "agterm-588-key"
$askpassMarks = @("# agterm integration 588 begin", "# agterm integration 588 end")
$askpass = @{ Password = $null; Passphrase = $null; ConfigBefore = $null }
# the passphrase key lives in a short folder of its own, so the question's path names no account and ssh, which prints at
# most 100 characters of it, shows it whole in the shots; the case makes the folder and removes it, and never uses one it
# did not make
$askpassKeyFolder = "C:\agterm-askpass"
$askpassKeyFile = Join-Path $askpassKeyFolder "id_ed25519"

function Remove-AskpassHosts { Remove-SshBlock $askpassMarks }

# Remove-AskpassKeyFolder removes the key folder when it holds only this case's key (its public half says agterm-588),
# also one a run that died left behind.
function Remove-AskpassKeyFolder {
    if (-not (Test-Path -LiteralPath $askpassKeyFolder)) { return }
    $names = @(Get-ChildItem -LiteralPath $askpassKeyFolder -Force | % Name)
    $ours = (Test-Path -LiteralPath "$askpassKeyFile.pub") -and ((Get-Content -LiteralPath "$askpassKeyFile.pub" -Raw) -match 'agterm-588\s*$')
    if ($ours -and -not ($names | ? { $_ -notin @("id_ed25519", "id_ed25519.pub") })) { Remove-Item -LiteralPath $askpassKeyFolder -Recurse -Force }
}

# Add-AskpassHosts names the container's sshd twice: once with a known_hosts that knows nothing, so ssh asks about the key,
# once with the key known, so it asks for the password. Both known_hosts files and the (absent) key are in the case's own
# folder and the passphrase key in its own (`$askpassKeyFolder`), so the account's known_hosts and keys are never read or
# written.
function Add-AskpassHosts([string]$Port, [string]$Dir) {
    $empty = Join-Path $Dir "askpass-known-empty"
    $known = Join-Path $Dir "askpass-known"
    Set-Content $empty "" -Encoding ascii
    $key = (Invoke-Docker @("exec", $dockerRemote.Container, "cat", "/etc/ssh/ssh_host_ed25519_key.pub")).Out.Trim() -replace '\s+\S+$', ''
    Set-Content $known "[127.0.0.1]:$Port $key" -Encoding ascii
    $common = @("    HostName 127.0.0.1", "    Port $Port", "    User agterm", "    PubkeyAuthentication no", "    IdentityAgent none",
                "    IdentityFile `"$(Join-Path $Dir 'askpass-no-key')`"", "    IdentitiesOnly yes", "    GlobalKnownHostsFile NUL",
                "    PreferredAuthentications password,keyboard-interactive", "    NumberOfPasswordPrompts 3")
    Add-SshBlock $askpassMarks (@("Host $askpassHostKey") + $common + @("    StrictHostKeyChecking ask", "    UserKnownHostsFile `"$empty`"",
        "Host $askpassPassword") + $common + @("    StrictHostKeyChecking yes", "    UserKnownHostsFile `"$known`"",
        "Host $askpassKey", "    HostName 127.0.0.1", "    Port $Port", "    User agterm", "    IdentityAgent none",
        "    IdentityFile `"$askpassKeyFile`"", "    IdentitiesOnly yes", "    GlobalKnownHostsFile NUL",
        "    PreferredAuthentications publickey", "    StrictHostKeyChecking yes", "    UserKnownHostsFile `"$known`""))
}

# Add-AskpassKey makes a key with a passphrase in `$askpassKeyFolder`, readable by this account only, as ssh wants a private
# key, and authorizes it on the container, for the passphrase question (`$askpassKey`).
function Add-AskpassKey {
    Remove-AskpassKeyFolder
    if (Test-Path -LiteralPath $askpassKeyFolder) { throw "$askpassKeyFolder exists and is not this case's: the case leaves it alone" }
    New-Item -ItemType Directory $askpassKeyFolder | Out-Null
    $granted = (& icacls.exe $askpassKeyFolder /inheritance:r /grant:r "$($env:USERNAME):(OI)(CI)F" "SYSTEM:(OI)(CI)F" 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE) { throw "icacls exited ${LASTEXITCODE}: $granted" }
    $key = $askpassKeyFile
    $askpass.Passphrase = [guid]::NewGuid().ToString("N").Substring(0, 12)
    $made = (& cmd.exe /d /c "ssh-keygen -q -t ed25519 -C agterm-588 -N $($askpass.Passphrase) -f `"$key`"" 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE) { throw "ssh-keygen exited ${LASTEXITCODE}: $made" }
    $public = (Get-Content "$key.pub" -Raw).Trim()
    $added = Invoke-InContainer "echo '$public' >> .ssh/authorized_keys"
    if ($added.Code -ne 0) { throw "authorizing the passphrase key failed: $($added.Out)" }
}

# Get-AgtermSsh is every ssh.exe under agterm-win that names `$Alias`, with the conhost each one owns.
function Get-AgtermSsh($Shell, [string]$Alias) {
    $all = @(Get-CimInstance Win32_Process)
    $tree = @(); $parents = @($Shell.Process.Id)
    while ($parents.Count) {
        $children = @($all | ? { $_.ParentProcessId -in $parents -and $_.ProcessId -notin $tree.ProcessId })
        $tree += $children; $parents = @($children | % ProcessId)
    }
    $ssh = @($tree | ? { $_.Name -eq "ssh.exe" -and $_.CommandLine -match [regex]::Escape($Alias) })
    $ssh + @($tree | ? { $_.Name -eq "conhost.exe" -and $_.ParentProcessId -in @($ssh | % ProcessId) })
}

# Test-NothingLeft waits up to 5 s for every ssh of `$Alias` to be gone and names what is left.
function Test-NothingLeft($Shell, [string]$Alias, [string]$After) {
    $gone = Wait-Until { if (@(Get-AgtermSsh $Shell $Alias).Count -eq 0) { $true } } 5
    if ($gone) { return @() }
    $left = Get-AgtermSsh $Shell $Alias | % { "$($_.Name) $($_.ProcessId)" }
    @("after $After, still running within 5 s: $($left -join ', ')")
}

# Get-AskCard is the visible card whose texts match `$Pattern`, as the window shows ssh's question.
function Get-AskCard($Shell, [string]$Pattern, [int]$Seconds = 30) {
    Wait-Until {
        [AgtermWin32]::Visible($Shell.Process.Id, "#32770") | ? {
            (([AgtermWin32]::VisibleChildren($_, "Static") | % { [AgtermWin32]::TextOf($_) }) -join "`n") -match $Pattern
        } | Select-Object -First 1
    } $Seconds
}

# Push-CardButton clicks the card's button labelled `$Label`, as a mouse click does (BM_CLICK).
function Push-CardButton([IntPtr]$Card, [string]$Label) {
    $button = [AgtermWin32]::VisibleChildren($Card, "Button") | ? { [AgtermWin32]::TextOf($_) -eq $Label } | Select-Object -First 1
    if (-not $button) { return "no '$Label' button on the card: $(([AgtermWin32]::VisibleChildren($Card, 'Button') | % { [AgtermWin32]::TextOf($_) }) -join ', ')" }
    [AgtermWin32]::SendMessageW($button, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    $null
}

# Set-CardField types `$Text` into the card's field (WM_SETTEXT, then EN_CHANGE as typing sends it).
function Set-CardField([IntPtr]$Card, [string]$Text) {
    $field = [AgtermWin32]::VisibleChildren($Card, "Edit") | Select-Object -First 1
    if (-not $field) { return "the card has no field" }
    [AgtermSettings]::SendMessageW($field, 0x000C, [IntPtr]::Zero, $Text) | Out-Null
    $null
}

function Get-NoticeText([IntPtr]$Window) {
    $bar = Get-NoticeBar $Window
    if ($bar) { (@([AgtermWin32]::TextOf($bar)) + @([AgtermWin32]::VisibleChildren($bar, "Static") | % { [AgtermWin32]::TextOf($_) })) -join " " }
}

function Wait-Notice([IntPtr]$Window, [string]$Pattern, [int]$Seconds = 15) {
    Wait-Until { $text = Get-NoticeText $Window; if ($text -match $Pattern) { $text } } $Seconds
}

$shellCaseLimits["docker-ssh-askpass"] = 480
$shellCaseLimits["docker-ssh-askpass-shots"] = 540
$shellCaseLimits["docker-ssh-askpass-waiting"] = 360
$askpassTeardown = {
    param($Shell)
    Remove-AskpassHosts
    Remove-SshDestination
    Remove-AskpassKeyFolder
    $after = Get-SshConfigHash
    Note "ssh config sha256 before $($askpass.ConfigBefore), after $after"
    Add-Content (Join-Path (Split-Path $Shell.State) "ssh-config-hash.txt") "before $($askpass.ConfigBefore)`r`nafter $after"
    Stop-DockerRemote $Shell
}
$shellTeardowns["docker-ssh-askpass"] = $askpassTeardown
$shellTeardowns["docker-ssh-askpass-shots"] = $askpassTeardown
$shellTeardowns["docker-ssh-askpass-waiting"] = $askpassTeardown
$askpassPreparation = {
    param($state)
    # a block a run that died left goes first, and the hash is taken of the file as the user has it
    Remove-AskpassHosts
    Remove-SshDestination
    $askpass.ConfigBefore = Get-SshConfigHash
    Start-DockerSshRemote $state
    if ($dockerRemote.Failure) { return }
    try {
        $askpass.Password = [guid]::NewGuid().ToString("N").Substring(0, 12)
        $set = Invoke-Docker @("exec", $dockerRemote.Container, "/bin/sh", "-c", "echo agterm:$($askpass.Password) | chpasswd")
        if ($set.Code -ne 0) { throw "chpasswd failed: $($set.Out)" }
        Add-AskpassKey
        Add-AskpassHosts $dockerSsh.Port (Split-Path $state)
    } catch {
        $dockerRemote.Failure = "preparation: $($_.Exception.Message)"
    }
}
$shellPreparations["docker-ssh-askpass"] = $askpassPreparation
$shellPreparations["docker-ssh-askpass-shots"] = $askpassPreparation
$shellPreparations["docker-ssh-askpass-waiting"] = $askpassPreparation
$shellCases["docker-ssh-askpass"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    Invoke-Ctl $state @("dialog", "style", "classic") | Out-Null
    $failures = @()

    Note "an unknown host key: Don't Connect"
    $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassHostKey)
    if (-not $opened.ok) { return @("window remote open $askpassHostKey replied $($opened | ConvertTo-Json -Compress)") }
    $window = Get-ServerShellWindow $Shell
    $card = Get-AskCard $Shell "has not seen"
    if (-not $card) { return @("no host key card for $askpassHostKey; strip: '$(Get-NoticeText $window)'") }
    Save-Snapshot $Shell "askpass-hostkey" $card
    if ($e = Push-CardButton $card "Don't Connect") { return @($e) }
    $notice = Wait-Notice $window "host key was not trusted"
    if (-not $notice) { $failures += "after Don't Connect the strip reads '$(Get-NoticeText $window)'" }
    else { Save-Snapshot $Shell "askpass-hostkey-refused" $window }
    $failures += Test-NothingLeft $Shell $askpassHostKey "Don't Connect"
    Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null

    Note "a password: Cancel"
    $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassPassword)
    if (-not $opened.ok) { return $failures + "window remote open $askpassPassword replied $($opened | ConvertTo-Json -Compress)" }
    $window = Wait-Until { [AgtermWin32]::Owned($Shell.Process.Id, "agterm-server", $false) | ? { [AgtermWin32]::TextOf($_) -match $askpassPassword } | Select-Object -First 1 } 30
    if (-not $window) { $window = Get-ServerShellWindow $Shell }
    $card = Get-AskCard $Shell "[Pp]assword"
    if (-not $card) { return $failures + "no password card for $askpassPassword; strip: '$(Get-NoticeText $window)'" }
    Save-Snapshot $Shell "askpass-password" $card
    if ($e = Push-CardButton $card "Cancel") { return $failures + $e }
    if (-not (Wait-Notice $window "cancelled")) { $failures += "after Cancel the strip reads '$(Get-NoticeText $window)'" }
    else { Save-Snapshot $Shell "askpass-cancelled" $window }
    $failures += Test-NothingLeft $Shell $askpassPassword "Cancel"

    Note "a wrong password three times"
    Invoke-Ctl $state @("window", "remote", "reconnect", $opened.result.id) | Out-Null
    foreach ($try in 1..3) {
        $card = Get-AskCard $Shell "[Pp]assword"
        if (-not $card) { $failures += "no password card for try $try; strip: '$(Get-NoticeText $window)'"; break }
        if ($try -eq 2) { Save-Snapshot $Shell "askpass-again" $card }
        if ($e = Set-CardField $card "wrong-$try") { $failures += $e; break }
        if ($e = Push-CardButton $card "Connect") { $failures += $e; break }
        Wait-Until { -not [AgtermSettings]::IsWindow($card) } 10 | Out-Null
    }
    # ssh gives up after its third prompt; a new login of the window may ask again, which the case cancels. On a slow machine
    # it asked 10 s and more after the third answer, and its ssh then read as one the wrong passwords left
    $card = Get-AskCard $Shell "[Pp]assword" 25
    $reason = Get-NoticeText $window
    Note "after three wrong passwords: strip '$reason', $(if ($card) { 'a new login asks' } else { 'no card' })"
    if ($card) { Push-CardButton $card "Cancel" | Out-Null; $reason = Wait-Notice $window "cancelled" }
    if (-not $reason) { $failures += "after three wrong passwords the strip names no reason" }
    $failures += Test-NothingLeft $Shell $askpassPassword "three wrong passwords"

    Note "the right password, then Stop"
    Invoke-Ctl $state @("window", "remote", "reconnect", $opened.result.id) | Out-Null
    $card = Get-AskCard $Shell "[Pp]assword"
    if (-not $card) { return $failures + "no password card after Retry; strip: '$(Get-NoticeText $window)'" }
    if ($e = Set-CardField $card $askpass.Password) { return $failures + $e }
    if ($e = Push-CardButton $card "Connect") { return $failures + $e }
    $connected = Wait-Until { $r = (Get-RemoteWindow $state $askpassPassword).remote; if ($r.state -eq "connected") { $r } } 60
    if (-not $connected) { return $failures + "the right password did not connect: $((Get-RemoteWindow $state $askpassPassword).remote | ConvertTo-Json -Compress); strip '$(Get-NoticeText $window)'" }
    Save-Snapshot $Shell "askpass-connected" $window
    $made = New-DockerSession $state $askpassPassword
    if ($made.Failure) { $failures += "a session over the password login: $($made.Failure)" }
    Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null
    $failures += Test-NothingLeft $Shell $askpassPassword "Stop"

    # a one-shot command (version, session new, the probe, zmx tree) ends on its own once its remote program ends: its ssh
    # has the same stderr pipe, against the Linux sshd here, and it is named by the key only `$dockerSshName` uses
    Note "one-shot commands over ssh end on their own"
    foreach ($run in 1..3) {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $tree = Invoke-Ctl $state @("zmx", "tree", $dockerSshName)
        $took = $clock.Elapsed.TotalSeconds
        Note "zmx tree $dockerSshName run $run`: ok=$($tree.ok) in $([math]::Round($took, 2)) s"
        if (-not $tree.ok) { $failures += "zmx tree $dockerSshName run $run replied $($tree | ConvertTo-Json -Compress -Depth 4)"; break }
        if ($took -gt 10) { $failures += "zmx tree $dockerSshName run $run took $([math]::Round($took, 1)) s: its ssh did not end with its remote program" }
        $failures += Test-NothingLeft $Shell $dockerSsh.Key "one-shot zmx tree run $run"
    }
    $failures
}

# docker-ssh-askpass-shots: every state of #588's approved mock-up, in both dialog styles and both themes, for the review
# against it: C an unknown host key, E its refusal on the strip; D a password, F the keyboard on Cancel (Tab), E
# cancelled; A a key passphrase, B the passphrase that did not work. The terminal style draws the question in the
# window (its panel), the classic one as a card; the shots are named askpass-<style>-<theme>-<state>.
function Get-AskpassWindow($Shell, [string]$Alias) {
    Wait-Until { [AgtermWin32]::Owned($Shell.Process.Id, "agterm-server", $false) | ? { [AgtermWin32]::TextOf($_) -match $Alias } | Select-Object -First 1 } 30
}
# Get-AskpassQuestion is the question showing `$Pattern`: the classic card, or the panel in `$Window`.
function Get-AskpassQuestion($Shell, [IntPtr]$Window, [string]$Style, [string]$Pattern) {
    if ($Style -eq "classic") { return Get-AskCard $Shell $Pattern }
    # the drawn panel carries no text of its own to match: the window asks one question at a time
    Wait-Until { Get-AskPanel $Window } 30
}
function Get-AskpassField([IntPtr]$Question) {
    [AgtermWin32]::VisibleChildren($Question, "Edit") | Select-Object -First 1
}
function Save-AskpassShot($Shell, [string]$Label, [IntPtr]$Window, [IntPtr]$Question, [string]$Style) {
    Start-Sleep -Milliseconds 400
    Save-Snapshot $Shell $Label $(if ($Style -eq "classic") { $Question } else { $Window })
}
# Close-AskpassQuestion answers Cancel (or Don't Connect): the card's button, or Esc in the panel.
function Close-AskpassQuestion([IntPtr]$Question, [string]$Style, [string]$Label = "Cancel") {
    if ($Style -eq "classic") { return Push-CardButton $Question $Label }
    Send-Key $Question 0x1B
    $null
}

$shellCases["docker-ssh-askpass-shots"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    $failures = @()
    foreach ($theme in @(@{ Name = "Atom One Dark"; Tag = "dark" }, @{ Name = "Atom One Light"; Tag = "light" })) {
        Invoke-Ctl $state @("theme", "set", $theme.Name, "--always-dark", "off") | Out-Null
        foreach ($style in "terminal", "classic") {
            $set = Invoke-Ctl $state @("dialog", "style", $style)
            if ($set.result.text -ne $style) { $failures += "dialog style $style answered $($set | ConvertTo-Json -Compress)"; continue }
            $tag = "askpass-$style-$($theme.Tag)"
            Note "$tag"

            # C, then E: an unknown host key, refused
            $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassHostKey)
            $window = Get-AskpassWindow $Shell $askpassHostKey
            $q = if ($window) { Get-AskpassQuestion $Shell $window $style "has not seen" }
            if (-not $q) { $failures += "${tag}: no host key question; strip '$(if ($window) { Get-NoticeText $window })'" }
            else {
                Save-AskpassShot $Shell "$tag-C-hostkey" $window $q $style
                if ($e = Close-AskpassQuestion $q $style "Don't Connect") { $failures += "${tag}: $e" }
                if (Wait-Notice $window "not trusted") { Save-AskpassShot $Shell "$tag-E-hostkey-refused" $window $window "terminal" }
                else { $failures += "${tag}: after Don't Connect the strip reads '$(Get-NoticeText $window)'" }
            }
            if ($opened.ok) { Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null }
            $failures += Test-NothingLeft $Shell $askpassHostKey "$tag host key"

            # D, F, then E: a password, the keyboard on Cancel, cancelled
            $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassPassword)
            $window = Get-AskpassWindow $Shell $askpassPassword
            $q = if ($window) { Get-AskpassQuestion $Shell $window $style "[Pp]assword" }
            if (-not $q) { $failures += "${tag}: no password question; strip '$(if ($window) { Get-NoticeText $window })'" }
            else {
                $field = Get-AskpassField $q
                if ($field) { [AgtermSettings]::SendMessageW($field, 0x000C, [IntPtr]::Zero, "secret") | Out-Null }
                Save-AskpassShot $Shell "$tag-D-password" $window $q $style
                if ($field) { Send-Key $field 0x09; Start-Sleep -Milliseconds 200; Send-Key ([AgtermInput]::FocusOf($q)) 0x09 }
                Save-AskpassShot $Shell "$tag-F-keyboard-on-cancel" $window $q $style
                if ($e = Close-AskpassQuestion $q $style) { $failures += "${tag}: $e" }
                if (Wait-Notice $window "cancelled") { Save-AskpassShot $Shell "$tag-E-cancelled" $window $window "terminal" }
                else { $failures += "${tag}: after Cancel the strip reads '$(Get-NoticeText $window)'" }
            }
            if ($opened.ok) { Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null }
            $failures += Test-NothingLeft $Shell $askpassPassword "$tag password"

            # A, then B: a key passphrase, then one that did not work
            $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassKey)
            $window = Get-AskpassWindow $Shell $askpassKey
            $q = if ($window) { Get-AskpassQuestion $Shell $window $style "passphrase" }
            if (-not $q) { $failures += "${tag}: no passphrase question; strip '$(if ($window) { Get-NoticeText $window })'" }
            else {
                $field = Get-AskpassField $q
                if ($field) { [AgtermSettings]::SendMessageW($field, 0x000C, [IntPtr]::Zero, "wrong-passphrase") | Out-Null }
                Save-AskpassShot $Shell "$tag-A-passphrase" $window $q $style
                if ($style -eq "classic") { Push-CardButton $q "Connect" | Out-Null } elseif ($field) { Send-Key $field 0x0D }
                Wait-Until { -not [AgtermSettings]::IsWindow($q) -or -not [AgtermWin32]::IsWindowVisible($q) } 10 | Out-Null
                Start-Sleep -Milliseconds 1500
                $again = Get-AskpassQuestion $Shell $window $style "passphrase"
                if (-not $again) { $failures += "${tag}: no second passphrase question; strip '$(Get-NoticeText $window)'" }
                else {
                    Save-AskpassShot $Shell "$tag-B-passphrase-again" $window $again $style
                    Close-AskpassQuestion $again $style | Out-Null
                }
            }
            if ($opened.ok) { Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null }
            $failures += Test-NothingLeft $Shell $askpassKey "$tag passphrase"
        }
    }
    $failures
}

# docker-ssh-askpass-waiting: one question however many connections need it, answered once for all (the mock-up's A). A
# window over the passphrase key gets three sessions; closed, it forgets the passphrase, so opened again its catalog
# stream asks: one card shows, and one answer brings the window and all three sessions back with no second question, as
# the sessions attach once the stream is back and are answered from the kept passphrase. The footnote's count of
# connections waiting at once is AskpassTests' (AskpassWaiting). Classic style.
function Get-CardText([IntPtr]$Card) { ([AgtermWin32]::VisibleChildren($Card, "Static") | % { [AgtermWin32]::TextOf($_) }) -join "`n" }

$shellCases["docker-ssh-askpass-waiting"] = {
    param($Shell)
    $state = $Shell.State
    if ($dockerRemote.Failure) { return @($dockerRemote.Failure) }
    [AgtermWin32]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
    Invoke-Ctl $state @("dialog", "style", "classic") | Out-Null
    $failures = @()

    Note "the window over the passphrase key, three sessions"
    $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassKey)
    if (-not $opened.ok) { return @("window remote open $askpassKey replied $($opened | ConvertTo-Json -Compress)") }
    $card = Get-AskCard $Shell "passphrase"
    if (-not $card) { return @("no passphrase card for $askpassKey") }
    if ($e = Set-CardField $card $askpass.Passphrase) { return @($e) }
    if ($e = Push-CardButton $card "Connect") { return @($e) }
    if (-not (Wait-Until { (Get-RemoteWindow $state $askpassKey).remote.state -eq "connected" } 60)) {
        return @("the passphrase did not connect: $((Get-RemoteWindow $state $askpassKey).remote | ConvertTo-Json -Compress)")
    }
    $ids = @()
    foreach ($n in 1..3) {
        $made = New-DockerSession $state $askpassKey
        if ($made.Failure) { return @("session $n over the key: $($made.Failure)") }
        $ids += $made.Id
    }
    if ($extra = Get-AskCard $Shell "passphrase" 3) { $failures += "a session asked again while the passphrase was kept: '$(Get-CardText $extra)'" }

    Note "closed and opened again: everything asks at once"
    Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null
    Test-NothingLeft $Shell $askpassKey "the window closed" | Out-Null
    $opened = Invoke-Ctl $state @("window", "remote", "open", $askpassKey)
    if (-not $opened.ok) { return $failures + "the second window remote open replied $($opened | ConvertTo-Json -Compress)" }
    $card = Get-AskCard $Shell "passphrase"
    if (-not $card) { return $failures + "no passphrase card after the window opened again" }
    # whatever asks meanwhile waits for this card: a second one within 10 s would be a second question
    Start-Sleep -Seconds 10
    $cards = @([AgtermWin32]::Visible($Shell.Process.Id, "#32770") | ? { (Get-CardText $_) -match "passphrase" })
    Note "one card of $($cards.Count): '$(Get-CardText $card)'"
    Save-Snapshot $Shell "askpass-waiting-one" $card
    if ($cards.Count -ne 1) { $failures += "$($cards.Count) passphrase cards at once, not one" }

    Note "one answer for all"
    if ($e = Set-CardField $card $askpass.Passphrase) { return $failures + $e }
    if ($e = Push-CardButton $card "Connect") { return $failures + $e }
    if (-not (Wait-Until { (Get-RemoteWindow $state $askpassKey).remote.state -eq "connected" } 60)) {
        $failures += "one answer did not connect the window: $((Get-RemoteWindow $state $askpassKey).remote | ConvertTo-Json -Compress)"
    }
    foreach ($id in $ids) {
        Invoke-Ctl $state @("session", "select", "--target", $id) | Out-Null
        if (-not (Wait-SessionText $state $id $dockerPrompt 30)) { $failures += "session $id did not come back after one answer: $((Invoke-Ctl $state @("session", "text", "--target", $id)).result.text)" }
        if ($again = Get-AskCard $Shell "passphrase" 2) { $failures += "a second question came for session ${id}: '$(Get-CardText $again)'"; Push-CardButton $again "Cancel" | Out-Null }
    }
    $window = Get-AskpassWindow $Shell $askpassKey
    if ($window) { Save-Snapshot $Shell "askpass-waiting-all-back" $window }
    Invoke-Ctl $state @("window", "close", $opened.result.id) | Out-Null
    $failures += Test-NothingLeft $Shell $askpassKey "the window closed after one answer"
    $failures
}
