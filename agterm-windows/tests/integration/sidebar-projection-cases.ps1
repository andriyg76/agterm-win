# sidebar-projection (upstream #1308): a projection narrows the sidebar to its sessions, and the flagged toggle leaves it.
$shellCases["sidebar-projection"] = {
    param($Shell)
    $state = $Shell.State
    $failures = @()
    $ids = @(1..3 | % { New-PowerShellSession $state })
    if ($ids -contains $null) { return @("a session was not created") }
    $ids | % { if (-not (Wait-Prompt $state $_)) { $failures += "session $_ never reached its prompt" } }
    Invoke-Ctl $state @("session", "rename", "alpha", "--target", $ids[0]) | Out-Null
    Invoke-Ctl $state @("session", "rename", "beta", "--target", $ids[1]) | Out-Null
    Invoke-Ctl $state @("session", "rename", "gamma", "--target", $ids[2]) | Out-Null
    $set = Invoke-Ctl $state @("sidebar", "projection", "set", "mine", $ids[0], $ids[2])
    if (-not $set.ok) { return $failures + @("projection set replied $($set | ConvertTo-Json -Compress)") }
    $unknown = Invoke-Ctl $state @("sidebar", "projection", "show", "nope")
    if ($unknown.ok -or $unknown.error -ne "unknown projection: nope") { $failures += "showing an unknown projection replied $($unknown | ConvertTo-Json -Compress)" }
    $show = Invoke-Ctl $state @("sidebar", "projection", "show", "mine")
    if (-not $show.ok) { $failures += "projection show replied $($show | ConvertTo-Json -Compress)" }
    $tree = (Invoke-Ctl $state @("tree")).result.tree
    if ($tree.activeProjection -ne "mine") { $failures += "activeProjection is '$($tree.activeProjection)'" }
    $members = @($tree.projections | ? { $_.name -eq "mine" } | % { $_.sessions })
    if (($members -join ",") -ne (@($ids[0], $ids[2]) -join ",")) { $failures += "projection members are $($members -join ',')" }
    Save-Snapshot $Shell "projection-shown"
    $toggle = Invoke-Ctl $state @("sidebar", "mode", "toggle")
    $tree = (Invoke-Ctl $state @("tree")).result.tree
    if (-not $toggle.ok -or $tree.activeProjection -or $tree.sidebarMode -ne "tree") {
        $failures += "the flagged toggle left mode '$($tree.sidebarMode)' projection '$($tree.activeProjection)'"
    }
    Save-Snapshot $Shell "projection-left"
    $delete = Invoke-Ctl $state @("sidebar", "projection", "delete", "mine")
    if (-not $delete.ok -or (Invoke-Ctl $state @("tree")).result.tree.projections) { $failures += "projection delete replied $($delete | ConvertTo-Json -Compress)" }
    $failures
}
