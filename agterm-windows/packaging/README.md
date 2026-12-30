# agterm-win packaging

Running `.github/workflows/windows-release.yml` (Actions ▸ windows-release ▸ Run workflow, or
`gh workflow run windows-release.yml --ref windows-port -f kind=minor`) tags the next version, builds the x64 and
arm64 stages natively on `windows-2022` and `windows-11-arm` with `scripts\release.ps1 -Step stage`, has SignPath sign both stages' exes
in one request, builds the installers, portable zips and MSIX from them with `-Step package`, has SignPath sign the installers
in a second request once `SIGNPATH_ORGANIZATION_ID` is set (releases ship unsigned until then), and publishes the release. `scripts\release.ps1 -Version <version> [-Arch x64|arm64] [-Publish]` does the same locally for the
host's architecture; its header lists the tools and the signing variables.

**Versions** are agterm-win's own `<major>.<minor>.<patch>`, independent of `AGTERM_VERSION`, the upstream release
the build is locked to; the release title and About show both, as `agterm-win 0.44.1012 (agterm 0.44.1)`.
The workflow's `kind` bumps that part of the last release reachable from the branch (`scripts\release-version.ps1`
enforces it). The last 4-part tag, `v0.44.1.11`, counts as the Store's `0.44.1011.0`, so the next patch is `0.44.1012`.

| `kind` | Branch | Next |
|---|---|---|
| `minor` | `windows-port` | `0.48.1`; also creates `release/v0.48` at that release's commit and moves `windows-port` to `0.49.0` |
| `major` | `windows-port` | `1.1.1`; commits `VERSION` `1.1.0` to build it, creates `release/v1.1` and moves `windows-port` to `1.2.0` |
| `incremental` | `release/v<major>.<minor>` | `0.47.1` → `0.47.2` |

Moving `AGTERM_VERSION` to a new upstream release is a separate change (merge the upstream tag and bump the file in
one PR) and implies no release kind.
`agterm-windows/VERSION` holds the line a branch builds as `<major>.<minor>.0`, the version every unreleased build (CI,
`stage.ps1`) carries, so a line's first release is `.1`. `release/v<major>.<minor>` holds its own line; `windows-port` holds
the next one, which every upstream sync and feature merged there ships in. A `minor` release requires
`windows-port` to hold the line it opens; a `major` commits its own `<major>.1.0` over it first, as a major's first line is `.1`. Either then moves
`windows-port` to the line after the one released; an `incremental` leaves `VERSION` alone. Locally, set it by hand before and after `release.ps1 -Publish` of a new line.
A line's patches are released only from its `release/v<major>.<minor>` branch, which the line's first release creates
at the commit it built, with the same release-notes commit as `windows-port`. Fixes reach it as
cherry-picks or PRs into that branch, and each patch needs its own `docs/release-notes/next.md` there.
A patch takes GitHub's Latest while its line is the newest released one, and goes out without it once a newer line has
shipped.
Any other branch or kind/branch pairing fails before the build: `windows-port` releases no patch, and a `release/v*`
branch releases nothing but its own line's patches.
`windows-port` and `release/v*` take changes through a pull request only, so the workflow puts its own commits there with
`scripts\merge-through-pr.ps1`: it opens a pull request from `release-bot/...` and merges it at once. If that fails after the
release is out, the release, winget and Chocolatey are not affected: merge the pull request the `after` job names by hand.
MSIX takes the version with a `.0` fourth part, as the Store requires.

- **GitHub**: `-Publish` uploads the installer, the portable zip and their `.sha256` files to this fork's release
  `v<version>`, creating it for the first architecture and adding to it for the second.
- **Portable zip**: `agterm-win-<version>-<arch>-portable.zip` is the stage `release.ps1` signs, unpacked into any
  folder and started with `agterm.exe`; it skips the installer's Start menu entry and PATH change, so add the folder
  to PATH for `agtermctl`. Its exes are signed whenever the installer is.
- **winget / Chocolatey**: `scripts\package-managers.ps1 -Version <version>` renders `winget/` and `chocolatey/` for
  that release's two installers into `build\package-managers\<version>`. The winget folder goes to a `microsoft/winget-pkgs` PR as
  `manifests/a/andriyg76/agterm-win/<version>`; the `winget.yml` workflow submits it with `wingetcreate submit` and
  `WINGET_CREATE_GITHUB_TOKEN` (classic PAT with `public_repo` and `workflow`, which syncing the fork needs), and a manual
  run on `version-winget/v<version>` resubmits that version from the branch. Until the package is in winget-pkgs, it
  replaces the version on the token owner's open new-package PR instead of opening another.
  The `chocolatey.yml` workflow runs it, attaches the `.nupkg` to the
  release and pushes it with `CHOCOLATEY_API_KEY`; `windows-release.yml` calls it. Moderation wants a rejected version
  resubmitted as the same version: branch `version-choco/v<version>` from the tag, fix the packaging there, run `chocolatey`
  by hand on that branch, which pushes to Chocolatey only, and merge the branch back into its line.
  Both identifiers are `agterm-win`, leaving `agterm` to upstream.
- **Install channel**: Check for Updates follows the channel the app was installed from. The installer writes
  `{app}\channel` from `/CHANNEL=` (`github` without it); the winget manifest passes `/CHANNEL=winget`, the Chocolatey
  script `/CHANNEL=choco`, the portable zip carries a `channel` file reading `zip` (which the Scoop manifest's
  `post_install` rewrites to `scoop`), and a packaged (Store) app asks the
  Store. A copy with no channel file, such as a dev stage, has no Check for Updates.
- **Scoop**: the same script renders `scoop\agterm-win.json`, a manifest for the two portable zips. It lives as
  `bucket/agterm-win.json` in [andriyg76/scoop-bucket](https://github.com/andriyg76/scoop-bucket), whose Excavator
  workflow picks up each new release through the manifest's `checkver` and `autoupdate`, so a release needs no
  bucket commit; re-render it only when the manifest's shape changes. Users install with
  `scoop bucket add agterm https://github.com/andriyg76/scoop-bucket` and `scoop install agterm/agterm-win`.
  `scoop update` refuses while a process runs from the app folder, Live sessions' zmx daemons included; the
  manifest's notes say so.
- **CI (`windows.yml`)**: after tests, `scripts\package-ci.ps1` builds an unsigned Inno installer, a portable zip and a
  Store MSIX (plus a registerable layout) and uploads `ci-installer-*`, `ci-portable-*`, `ci-msix-*`, and
  `msix-store-layout-*` on every run.
- **Coverage (`windows.yml`)**: the x64 unit tests run with coverage, `scripts\export-lcov.ps1` turns each package's result
  into lcov, and the `coverage` job sends them to [Coveralls](https://coveralls.io/github/andriyg76/agterm-win) as `app`
  (`agterm-windows/Sources`) and `core` (`agtermCore/Sources`). A pull request that skips the core tests carries `core`
  over from the previous build. Only code linked into a test binary counts: the `agterm` window and `NativeShim` do not,
  nor what the integration cases reach. A failed export or upload only warns, so check the job log after changing this path.
- **Microsoft Store**: one MSIX per architecture from `scripts\msix.ps1`, which `windows-release.yml` uploads as the
  `msix-x64` and `msix-arm64` artifacts; both go into the same Partner Center submission, and the Store signs them. Its identity comes from the repository variables `MSIX_IDENTITY_NAME`,
  `MSIX_PUBLISHER` and `MSIX_PUBLISHER_DISPLAY_NAME`, as Partner Center's Product identity page shows them.
  Store submission notes: `packaging/msix/STORE-SUBMISSION.md`. MSIX smoke test: `packaging/msix/TESTING-VIRTUALIZED.md`
  and sideload `packaging/msix/sideload/*.bat` (copied into each layout by `msix.ps1`). Production manifest uses
  default Store virtualization (no `unvirtualizedResources`); `msix.ps1 -Unvirtualized` is local/winget parity only.
  The package needs Windows 10 1903, puts `agtermctl` on PATH as its one execution alias; `agterm-win` starts from the Start menu.
  A Store update ends the package's processes, local zmx sessions included; WSL sessions live in the distribution.

**agterm-server** ships with every release. `windows-release.yml` calls `server.yml` on the release commit, which runs
the server tests and builds the aarch64 and x86_64 tarballs on Linux (`scripts/server-package.sh`, with the
`xterm-ghostty` terminfo compiled from `scripts/terminfo`) stamped `<version>-agw`, so it is told apart from upstream's, and the release carries both tarballs and
`agterm-server.sha256`. The installers are built with that file and `SERVER_RELEASE` naming this repository and
version, so `--install-server` and `agtermctl server install` download from this release and check against it.
The release's Windows server zips (`agterm-server-<version>-agw-windows-*.zip`) are signed in the stages' SignPath request,
and `agterm-server.sha256` names the signed zips.
Every other build carries the agterm-server of its own commit too (#903), versioned `<major>.<minor>.0-agw.g<commit>`
(`.i<task>` before the commit for `stage.ps1 -Task`): a line's first release is `.1`, so `.0` never names a release, and
the commit keeps two builds from sharing a version. No release carries it: it exists only in its build, in
`server-assets` beside agtermctl, from which `agtermctl server install` takes it. `scripts\own-server.ps1` puts it in
`vendor\server` and writes `SERVER_RELEASE`, which is not committed: CI hands it the tarballs its server job built and the
zip it packed; `stage.ps1` runs it for a local build whose server does not name its commit, building the Windows zip and
taking the Linux tarballs from `-ServerAssets` (built on Linux with `scripts/server-package.sh <arch> <version>`), and
without them the build carries the Windows zip only. The intermediate `server-v*-agw.pre<N>` releases of earlier lines
stay published, and their servers are still read as versions. A release staged by hand with `release.ps1` needs its own
server in place first: `scripts\own-server.ps1 -Version <version>-agw -ServerAssets <dir>`, the folder holding both Linux
tarballs and the other architecture's Windows zip, since `release.ps1` refuses a release whose `agterm-server.sha256`
lacks any of the four.
`release.ps1` checks the sha256 against an upstream DMG only while `SERVER_RELEASE` names `umputun/agterm`.
`server.yml` also gates pull requests into `windows-port` and `release/v*` that change `agtermCore`,
the server's resources or its packaging: the server tests always, the packaging when a packaging script changed.
The package job restores each architecture's staged zmx and the static Linux SDK from the Actions cache, so it fetches
zmx's dependencies (one lives on codeberg.org) only when `ZMX_REV`, the Zig version or `scripts/zmx-patches` change.
`server.yml` also runs on pushes to those branches, which saves the caches where pull requests and releases read them.

## Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

- Committers and reviewers: [andriyg76](https://github.com/andriyg76)
- Approvers: [andriyg76](https://github.com/andriyg76)

Only the exes and installers built by `windows-release.yml` on GitHub-hosted runners in this repository are signed,
and every signing request is approved by hand.

Privacy: this program will not transfer any information to other networked systems unless specifically requested by
the user or the person installing or operating it. `--install-server` downloads agterm-server from GitHub only when run. The full policy,
for the Store listing's privacy policy URL, is [PRIVACY.md](../PRIVACY.md).

### Setting SignPath up

1. Publish one unsigned release first (run the workflow with no SignPath variables set): SignPath signs only projects
   already released in the form to be signed. Link this section from the repository's home page and its releases.
2. Apply at https://signpath.org/apply. A release build links the Swift runtime statically, so the installer carries only
   Microsoft's `msvcp140.dll` and `vcruntime140*.dll` from System32; ask whether those count as system libraries.
3. In SignPath: project `agterm-win`, signing policy `release-signing`, artifact configurations `stages` and `installers`
   (the workflow's `package` job comment has both), GitHub as the trusted build system.
4. In this repository: secret `SIGNPATH_API_TOKEN`, variable `SIGNPATH_ORGANIZATION_ID`. MFA on GitHub and SignPath
   for every member.

**Release notes (`scripts/release-notes.ps1`):** every release is written for users (New features, Fixes, Infrastructure) from its PRs before it runs, in `docs/release-notes/next.md` without the version line, or in `docs/release-notes/v<version>.md` verbatim. The release fails in its first job, before building anything, when neither exists. It publishes `next.md` under the version line, then renames it to `v<version>.md` in the commit that updates `SERVER_RELEASE`. The notes end with a `## Store` section, the release's short Microsoft Store "What's new" entry, then `## Store uk-UA` with the same entry in Ukrainian (each up to 1500 characters): both are left out of the GitHub notes, and the Store submission takes them from `v<version>.md`. A missing Store section fails the first job too.
