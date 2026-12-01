# Builds GitHub release notes for agterm-win from the pull requests merged between the previous release tag and HEAD.
# A curated docs/release-notes/v<Version>.md wins verbatim. With OPENAI_API_KEY set, the API writes Features, Fixes
# and a functional test per item; otherwise PRs are grouped by branch and title.
#   scripts\release-notes.ps1 -Version 0.44.1012 [-BaseTag v0.44.1.11] [-OutFile notes.md]
# -BaseBranch is accepted for the release workflow and no longer used: the tag range selects the PRs.
param(
    [Parameter(Mandatory)][string]$Version,
    [string]$BaseTag = "",
    [string]$BaseBranch = "",
    [string]$OutFile = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $root
$agterm = Get-Content (Join-Path $root "AGTERM_VERSION") -TotalCount 1
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "VERSION must be a.b.c, got $Version" }

function Write-Notes([string]$notes) {
    if ($OutFile) {
        [IO.File]::WriteAllText($OutFile, $notes, [Text.UTF8Encoding]::new($false))
    } else {
        $notes
    }
}

$curated = Join-Path $repoRoot "docs/release-notes/v$Version.md"
if (Test-Path $curated) {
    Write-Notes ((Get-Content $curated -Raw -Encoding utf8).TrimEnd() + "`n")
    return
}

$prevTag = if ($BaseTag) { $BaseTag } else { git -C $root describe --tags --abbrev=0 --match "v[0-9]*" HEAD 2>$null }

$range = if (git -C $root rev-parse --verify "${prevTag}^{commit}" 2>$null) { "$prevTag..HEAD" } else { "HEAD" }
$commits = @(git -C $root log $range --no-merges --pretty=format:"%h %s" 2>$null)
$merges = @(git -C $root log $range --merges --pretty=format:"%h %s" 2>$null)

# A merge date cannot place a PR: one merged after the tagged commit but before the tag was cut belongs to the next
# release. The range's own merge commits and squash subjects can.
$numbers = [System.Collections.Generic.List[int]]::new()
foreach ($line in @(git -C $root log $range --first-parent --pretty=format:"%s" 2>$null)) {
    $n = if ($line -match '^Merge pull request #(\d+) ') { $Matches[1] } elseif ($line -match '\(#(\d+)\)$') { $Matches[1] } else { $null }
    if ($n -and -not $numbers.Contains([int]$n)) { $numbers.Add([int]$n) }
}
$repo = (git -C $root remote get-url origin) -replace '^https?://[^/]+/', '' -replace '^git@[^:]+:', '' -replace '\.git$', ''
$repo = $repo -replace '^git/', ''
$prs = @()
if ($numbers.Count -and (Get-Command gh -ErrorAction SilentlyContinue)) {
    $prs = @(foreach ($n in $numbers) {
        $pr = gh api "repos/$repo/pulls/$n" 2>$null | ConvertFrom-Json
        if ($pr -and $pr.merged_at) {
            [pscustomobject]@{ number = $pr.number; title = $pr.title; body = $pr.body; url = $pr.html_url
                branch = $pr.head.ref; mergedAt = $pr.merged_at }
        }
    })
}

$header = @"
agterm-win $Version (agterm $agterm)

"@

# Get-PrKind sorts a PR by its branch and title; anything unmatched is a feature.
function Get-PrKind($pr) {
    if ($pr.branch -match '^feature/') { return "feature" }
    if ($pr.title -match '^(ci|test|tests|docs|build|chore|refactor)(\(|:)' -or $pr.title -cmatch '\b(CI|gate)\b') { return "infra" }
    if ($pr.branch -match '^fix/' -or $pr.title -match '^(?i)(fix|revert)\b') { return "fix" }
    "feature"
}

function Format-Fallback {
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($prs.Count) {
        foreach ($group in @(@("feature", "### New features"), @("fix", "### Fixes"), @("infra", "### Infrastructure"))) {
            $items = @($prs | Where-Object { (Get-PrKind $_) -eq $group[0] })
            if (-not $items.Count) { continue }
            if ($lines.Count) { $lines.Add("") }
            $lines.Add($group[1])
            foreach ($pr in $items) {
                $title = $pr.title -replace '^agterm-windows:\s*', ''
                $lines.Add("- $title ([#$($pr.number)]($($pr.url)))")
            }
        }
    } elseif ($commits.Count) {
        $lines.Add("### Commits")
        foreach ($line in $commits) { $lines.Add("- $line") }
    }
    $lines -join "`n"
}

function Invoke-OpenAiNotes {
    param([string]$ApiKey, [string]$Model)
    $payload = @{
        commits = $commits
        merge_commits = $merges
        merged_pull_requests = $prs | ForEach-Object { @{ number = $_.number; title = $_.title; body = $_.body; url = $_.url; branch = $_.branch } }
        version = $Version
        previous_tag = $prevTag
        range = $range
    } | ConvertTo-Json -Depth 6 -Compress
    $system = @"
You write GitHub release notes for agterm-win (Windows port of agterm) for users and testers.
Describe what changed for users; do not list commits. Base each item on the merged pull requests (title and body), using commits only for work no PR covers.
Group changes under Markdown headings, omitting empty ones:
- ``## New features``: one ``###`` subsection per user-visible feature, titled with the feature and its PR links (#NN); one or two sentences on what it does and where (menu, Settings tab, shortcut, ``agtermctl`` command); then ``Functional test:`` and 2-5 numbered steps a tester follows in the running app, each with the expected result.
- ``## Fixes``: one bullet per user-visible bug: bold summary with PR links, what was wrong and is now right, then ``Test:`` with the steps that showed the bug and the now-correct result.
- ``## Infrastructure``: one short bullet per area with no user-facing change (CI, gate, packaging, tests, agtermCore), no tests.
Merge related PRs and commits into one item. Take steps only from what the PR bodies state (their test plans, integration cases, menu names); never invent menus, keys or commands. Skip merge commits and duplicates. Do not invent issue numbers. Do not repeat the version line (it is added separately).
"@
    $user = "Summarize this release payload as release notes body (Markdown only, no top-level H1):`n$payload"
    $body = @{
        model = $Model
        messages = @(
            @{ role = "system"; content = $system }
            @{ role = "user"; content = $user }
        )
        temperature = 0.2
    } | ConvertTo-Json -Depth 5
    $response = Invoke-RestMethod -Method Post -Uri "https://api.openai.com/v1/chat/completions" `
        -Headers @{ Authorization = "Bearer $ApiKey" } `
        -ContentType "application/json; charset=utf-8" `
        -Body ([Text.Encoding]::UTF8.GetBytes($body))
    $text = $response.choices[0].message.content.Trim()
    if ($text -match '^```') { $text = ($text -replace '^```(?:markdown)?\s*', '' -replace '\s*```$', '').Trim() }
    $text
}

$body = if ($env:OPENAI_API_KEY) {
    $model = if ($env:OPENAI_MODEL) { $env:OPENAI_MODEL } else { "gpt-6.1-terra" }
  try {
      Invoke-OpenAiNotes -ApiKey $env:OPENAI_API_KEY -Model $model
  } catch {
      Write-Warning "OpenAI release notes failed: $_; using fallback"
      Format-Fallback
  }
} else {
    Format-Fallback
}

Write-Notes ($header + $body)
