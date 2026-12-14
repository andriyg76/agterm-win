# remote-list (#660, umputun/agterm#1231): `agtermctl remote list` lists remotes.conf's records in file order by name,
# marks an ssh record that reaches this PC's own sshd as `self` (loopback on port 22, which `ssh -G` resolves without
# connecting), and leaves another host, a forwarded loopback port and a non-ssh record unmarked; a target or --window is
# refused. Dot-sourced by shell-cases.ps1; needs ssh.exe, which Windows ships.
$shellPreparations["remote-list"] = {
    param($state)
    $config = Join-Path $state "config"
    New-Item -ItemType Directory -Force $config | Out-Null
    [IO.File]::WriteAllText((Join-Path $config "remotes.conf"), @"
[remote.this-pc]
ssh = 'agterm@127.0.0.1'

[remote.elsewhere]
ssh = 'agterm@192.0.2.10'

[remote.forwarded]
ssh = 'ssh://agterm@127.0.0.1:2222'

[remote.a-command]
cmd = 'cmd.exe /d /c'
"@)
}
$shellCases["remote-list"] = {
    param($Shell)
    $state = $Shell.State
    if (-not (Get-Command ssh.exe -ErrorAction SilentlyContinue)) { Note "no ssh.exe: self is not checked" }
    $failures = @()
    $reply = Invoke-Ctl $state @("remote", "list")
    if (-not $reply.ok) { return @("remote list replied $($reply | ConvertTo-Json -Compress -Depth 5)") }
    $entries = @($reply.result.remotes.entries)
    $names = ($entries | % { $_.destination }) -join ","
    if ($names -ne "this-pc,elsewhere,forwarded,a-command") { $failures += "remote list names '$names', not the file's order" }
    $marked = ($entries | ? { $_.self } | % { $_.destination }) -join ","
    if ((Get-Command ssh.exe -ErrorAction SilentlyContinue) -and $marked -ne "this-pc") { $failures += "self marks '$marked', not this-pc" }
    if ($entries | ? { $_.label -ne $_.destination }) { $failures += "a label differs from its record's name" }
    $refused = Invoke-Ctl $state @("remote", "list", "--window", "active")
    if ($refused.ok -or $refused.error -ne "remote.list takes no target or --window") {
        $failures += "remote list --window replied $($refused | ConvertTo-Json -Compress)"
    }
    $failures
}
