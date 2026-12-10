# Codex SessionStart hook for codex-session-resume, Windows PowerShell 5.1 port of codex-resume-hook.zsh:
# record which conversation this agterm tab shows.
#
# Codex runs it at a conversation's first turn, with the event as JSON on stdin, and again after /clear.
# It acts only when CODEX_AGTERM_TAB is set, which the codex function sets for the codex it starts and
# blanks for that codex's tool commands, so every other codex on the machine leaves the mapping alone.
Set-StrictMode -Version 2

$tab = [string]$env:CODEX_AGTERM_TAB
if (-not $tab) { exit 0 }
# The tab id names a file, so anything but a lowercase UUID is refused rather than written.
$uuid = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
if ($tab -cnotmatch ('^' + $uuid + '$')) {
    [Console]::Error.WriteLine("codex-resume-hook: CODEX_AGTERM_TAB is not a tab id: $tab")
    exit 1
}

$payload = [Console]::In.ReadToEnd()
# Codex's background memory session fires SessionStart with a transcript_path of null and a session
# id that has no rollout; recording it would point the tab at a conversation codex cannot resume.
if (-not [regex]::IsMatch($payload, '"transcript_path"\s*:\s*"[^"]')) { exit 0 }
# The first `"session_id": "<uuid>"` pair in the event, whitespace around the colon allowed.
$found = [regex]::Match($payload, '"session_id"\s*:\s*"(' + $uuid + ')"')
if (-not $found.Success) {
    [Console]::Error.WriteLine('codex-resume-hook: no session id in the SessionStart event')
    exit 1
}
$id = $found.Groups[1].Value

$dir = [System.IO.Path]::Combine($HOME, '.codex', 'agterm')
$mapf = [System.IO.Path]::Combine($dir, $tab)
[void][System.IO.Directory]::CreateDirectory($dir)
[System.IO.File]::WriteAllText("$mapf.tmp", $id + "`n")
Move-Item -LiteralPath "$mapf.tmp" -Destination $mapf -Force
