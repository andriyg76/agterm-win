# Puts the checked-out commit on a protected branch: pushes it to release-bot/<Name>-<run>, opens a pull request into -Branch and
# merges it. windows-port and release/** take changes through a pull request only, the release workflow's own included. A pull
# request made with the workflow's token starts no CI, as its push did not; its content is generated, so there is nothing to
# wait for. When the merge does not go through the pull request stays open and the script throws its address.
param(
    [Parameter(Mandatory)][string]$Branch,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$Title,
    [Parameter(Mandatory)][string]$Body
)
$ErrorActionPreference = "Stop"
# a run of its own names the branch, so one an earlier failed run left never stands in the way
$head = "release-bot/$Name-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
git push origin "HEAD:refs/heads/$head"
if ($LASTEXITCODE) { throw "pushing $head failed" }
$url = gh pr create --base $Branch --head $head --title $Title --body $Body | Select-Object -Last 1
if ($LASTEXITCODE -or -not $url) { throw "opening a pull request from $head into $Branch failed; open and merge it by hand" }
"opened $url"
# GitHub works out whether a new pull request can be merged in the background
foreach ($try in 1..10) {
    gh pr merge $url --merge
    if (-not $LASTEXITCODE) { "merged $url into $Branch"; return }
    Start-Sleep -Seconds 6
}
throw "$url did not merge into $Branch; merge it by hand"
