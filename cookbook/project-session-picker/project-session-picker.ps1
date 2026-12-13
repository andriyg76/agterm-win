# project-session-picker.ps1 <window-id> - pick an agterm session or zoxide folder with Television.
param(
    [Parameter(Position = 0)][string]$Window,
    [switch]$List
)

$AgtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
if ($env:AGT_BIN_PATH) { $env:PATH = "$env:AGT_BIN_PATH;$env:PATH" }
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$stateHome = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local\state' }
$stateFile = Join-Path $stateHome 'agterm\project-session-picker.json'

function Invoke-Agt {
    $socket = if ($env:AGT_SOCKET) { $env:AGT_SOCKET } else { $env:AGTERM_SOCKET }
    if ($socket) {
        & $AgtermCtl @args --socket $socket
    } else {
        & $AgtermCtl @args
    }
}

function Get-Tree([string]$WindowId) {
    $json = Invoke-Agt tree --json --window $WindowId | Out-String
    if ($LASTEXITCODE -ne 0) { return $null }
    try { return $json | ConvertFrom-Json } catch { return $null }
}

function Get-Session($Tree) {
    foreach ($ws in $Tree.result.tree.workspaces) {
        foreach ($s in $ws.sessions) {
            if ($s.content -ne 'page') {
                $s | Add-Member -NotePropertyName workspace -NotePropertyValue $ws.name -Force
                $s
            }
        }
    }
}

function ConvertTo-Field([string]$Text) {
    return ($Text -replace "[|`t`r`n]", ' ')
}

function Get-Origin {
    if (Test-Path -LiteralPath $stateFile) {
        try { return [IO.File]::ReadAllText($stateFile) | ConvertFrom-Json } catch { return $null }
    }
    return New-Object PSObject
}

function Save-Origin([string]$SessionId, [string]$ProjectDir) {
    $stateDir = Split-Path -Parent $stateFile
    $null = New-Item -ItemType Directory -Force -Path $stateDir
    $origins = Get-Origin
    if ($null -eq $origins) { return $false }
    $origins | Add-Member -NotePropertyName $SessionId -NotePropertyValue $ProjectDir -Force
    $temp = Join-Path $stateDir (".project-session-picker." + [IO.Path]::GetRandomFileName())
    [IO.File]::WriteAllText($temp, ($origins | ConvertTo-Json), $utf8)
    Move-Item -LiteralPath $temp -Destination $stateFile -Force
    return $true
}

if ($List) {
    $tree = Get-Tree $Window
    if ($null -eq $tree) { exit 1 }
    $sessions = @(Get-Session $tree | Where-Object { $null -ne $_.cwd } |
        Sort-Object -Property @{ Expression = { if ($_.lastSelectedAt) { [double]$_.lastSelectedAt } else { 0 } }; Descending = $true })
    $dot = [char]0x00B7
    foreach ($s in $sessions) {
        [Console]::Out.WriteLine(('S:{0}|{1} {2}  {3}  {4}  {3}  {5}' -f $s.id, [char]0x25CF, (ConvertTo-Field $s.name),
                $dot, (ConvertTo-Field $s.workspace), (ConvertTo-Field $s.cwd)))
    }
    foreach ($dir in @(zoxide query -l)) {
        if (-not $dir) { continue }
        $encoded = [Convert]::ToBase64String($utf8.GetBytes($dir))
        [Console]::Out.WriteLine(('D:{0}|Folder  {1}  {2}' -f $encoded, $dot, (ConvertTo-Field $dir)))
    }
    exit 0
}

if (-not $Window) { exit 1 }

# tv runs --source-command in the shell $env:SHELL names; pin it to PowerShell for this call,
# since a Git or MSYS SHELL in the environment would otherwise win
$quotedScript = "'" + $PSCommandPath.Replace("'", "''") + "'"
$quotedWindow = "'" + $Window.Replace("'", "''") + "'"
$savedShell = $env:SHELL
$env:SHELL = 'powershell'
$selection = tv --source-command "& $quotedScript -List -Window $quotedWindow" `
    --source-display '{split:|:1}' `
    --source-output '{split:|:0}' `
    --no-sort
$tvStatus = $LASTEXITCODE
$env:SHELL = $savedShell
if ($tvStatus -ne 0 -or -not $selection) { exit 0 }
$selection = ([string]$selection).Trim()

if ($selection.StartsWith('S:')) {
    Invoke-Agt session select --target $selection.Substring(2) --window $Window
    exit $LASTEXITCODE
}
if (-not $selection.StartsWith('D:')) { exit 0 }

try {
    $projectDir = $utf8.GetString([Convert]::FromBase64String($selection.Substring(2)))
} catch {
    exit 1
}
if (-not (Test-Path -LiteralPath $projectDir -PathType Container)) { exit 1 }

$origins = Get-Origin
if ($null -eq $origins) { exit 1 }
$tree = Get-Tree $Window
if ($null -eq $tree) { exit 1 }

$match = Get-Session $tree | Where-Object {
    $origin = $origins.PSObject.Properties[$_.id]
    $dir = if ($null -ne $origin) { $origin.Value } else { $_.cwd }
    $dir -eq $projectDir
} | Sort-Object -Descending -Property @{ Expression = { if ($_.lastSelectedAt) { [double]$_.lastSelectedAt } else { 0 } } },
    @{ Expression = { [bool]$_.active } } | Select-Object -First 1

if ($null -ne $match) {
    $sessionId = [string]$match.id
} else {
    $sessionId = (Invoke-Agt session new --cwd $projectDir --workspace-name (Split-Path -Leaf $projectDir) `
            --create-workspace --no-select --window $Window | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $sessionId) { exit 1 }
}

$saved = $false
try { $saved = Save-Origin $sessionId $projectDir } catch { $saved = $false }
if (-not $saved) { [Console]::Error.WriteLine('Could not save the session origin') }
Invoke-Agt session select --target $sessionId --window $Window
