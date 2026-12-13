# fzf-insert.ps1 files|dirs <session-id> - pick a path under the configured roots with fzf,
# then type it into the session the keybinding was pressed in.
#
# Meant to run inside an agterm overlay. The session id has to be passed in: the keybinding's
# $env:AGT_* values live in the custom command's own process, not in the overlay's fresh pty, so the
# `session type` at the end needs an explicit --target.

$AgtermCtl = if ($env:AGTERMCTL) { $env:AGTERMCTL } else { 'agtermctl' }
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8

$mode = $args[0]
$session = $args[1]
$usage = "`n  usage: fzf-insert.ps1 files|dirs <session-id>`n"

if (-not $mode -or -not $session) {
    [Console]::Out.WriteLine($usage)
    exit 2
}

# search roots, semicolon-separated: a Windows path carries its own colon
$rootList = if ($env:AGT_FZF_ROOTS) { $env:AGT_FZF_ROOTS } else { Join-Path $HOME 'src' }
$roots = @($rootList.Split(';') | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) })
if ($roots.Count -eq 0) {
    [Console]::Out.WriteLine("`n  no search roots exist. Set AGT_FZF_ROOTS to a semicolon-separated list of directories.`n")
    exit 1
}

switch ($mode) {
    'files' { $sel = fd --type f . @roots | fzf --header 'Files (Enter: insert path, Esc: cancel)' }
    'dirs' { $sel = fd --type d . @roots | fzf --header 'Directories (Enter: insert path, Esc: cancel)' }
    default {
        [Console]::Out.WriteLine($usage)
        exit 2
    }
}

# Esc or no pick leaves nothing to insert
if (-not $sel) { exit 0 }
$sel = [string]$sel

# Windows PowerShell quotes an argument with a space without escaping a trailing backslash, which
# would then escape the closing quote; a doubled one reaches agtermctl as one
if ($sel -match '\s' -and $sel.EndsWith('\')) { $sel += '\' }

# type the path into the session's main pane, without a Return so the shell does not run it
& $AgtermCtl session type $sel --target $session
