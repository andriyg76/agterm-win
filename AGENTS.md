# agterm-win upstream parity

Before implementing or changing an agterm-win option, command, or user-facing feature, check the corresponding behavior in [upstream agterm](https://github.com/umputun/agterm) (`upstream`). This applies to Windows behavior implemented in shared code as well as in `agterm-windows/`.

- Identify the upstream implementation, tests, or documentation and record the upstream revision or permalink. Check the relevant entry points, defaults, and observable behavior, including error cases where applicable.
- Verify that the Windows implementation matches that behavior. Record any Windows-specific differences and why they are needed. If upstream has no equivalent, record that finding and state the intended Windows behavior.
- A port of upstream behavior lists every UI surface upstream gives it (menu and context-menu items, palette entries,
  keymap actions, title-bar and sidebar controls, Settings controls, dialogs, notices) and says for each whether this
  PR draws it on Windows, a named issue with the same version label does, or Windows has no equivalent and why.
  A port that lands the core and control parts without its Windows UI is not done: the issue stays open, or its UI
  goes to a follow-up issue before it closes.
- Include the upstream reference and parity result in the PR’s `Summary`. Request changes when the comparison is missing or a behavioral difference is unexplained. Resolve those findings before merging.
- The features in [docs/upstream-divergences.md](docs/upstream-divergences.md) are deliberate divergences: keep them, and do not propose removing them for parity.

# Paths in protocols

The control, catalog and presentation protocols carry `/` paths only, so neither side guesses the other's platform.
A drive path travels as `/C:/Users/x`, the form `file:///C:/Users/x` uses; a POSIX path travels unchanged.
Windows code converts a path only at the protocol boundary: `/C:/x` to `C:\x` on receive, `C:\x` to `/C:/x` on send (#629).
Host transports (how to reach a remote) stay local configuration and never travel in a request (#628).

# Upstream version labels

Every issue and PR for an upstream sync, a port of upstream behavior, a fix or a feature carries the label
`agterm-v<major>.<minor>` of the line its base branch builds, `agterm-windows/VERSION` there when it is opened:
`windows-port` holds the next line, which upstream syncs merge into, and `release/v<major>.<minor>` its own line.
The release that opens a line moves `windows-port` on (`agterm-windows/packaging/README.md`); the first PR for the new
line creates its label.

# Shared host adapters in agtermCore

Host-free rules a terminal host applies to the model live in `agtermCore`, never as a Windows-only copy in `agterm-windows/`.
This covers what a pane reports (title, cwd, notifications, keystrokes that clear status) and how naming, notification and clipboard policy, background overlays, the session switcher, palette rows and pick status are decided.
macOS (upstream) and Linux ([agterm-linux](https://github.com/melonamin/agterm-linux)) call the same seams.

- New Windows code calls the core adapter when one exists. The Windows side only converts platform input (a ConPTY title, a Win32 key, a Windows path) and applies side effects (repaint, focus, taskbar).
- A fix or rewrite of Windows code that carries its own copy of such a rule switches to the core adapter and deletes the copy in the same change.
  If no adapter exists, add one to `agtermCore` with `agtermCore` tests instead of a Windows-only helper, starting from agterm-linux's implementation when it has one.
- Local and server sessions go through the same adapter. A change that wires only one of the two paths is incomplete.
- An adapter upstream does not ship yet is a fork delta: keep it under `agtermCore/Sources/agtermCore/HostAdapters/`, one concern per file, so an upstream PR can move it together with the macOS adoption.
- Name the adapter used, or the one added, in the PR's `Summary`.

# Paths on the wire

Control requests and replies, catalog and presentation frames carry `/` paths only: a drive path as `/C:/x`, a UNC path as `//server/share/x`, a POSIX path unchanged (#629).
Windows code converts with `WirePath` where it builds or reads one (`ControlRequest.localPaths`/`wirePaths` at the sockets and in `agtermctl`), keeps its own spelling everywhere else, and never guesses the peer's platform.
Paths typed into a shell (drops, the `paste receive` reply) are keystrokes, not wire paths.

# CI results

An agent watching a CI run reads that run's test results, not only its check states.

- A pull request into `windows-port` or `release/v*` runs every integration case on x64 in `windows.yml` ("Integration on a
  pull request" below). The merge repeats them only when its files differ from what the pull request tested; once the merge's
  run is green, `arm64.yml` runs them on arm64. Whoever merged reads that result; a case the change broke is fixed in a new PR.
- When the run ends, download its results (`integration-results-x64`: `cases.json` and each case's folder) and read
  the job log of the unit tests, then pick the tests and integration cases the change touches.
- Failures go on the PR: each failed test or case with its reason, the run id and the head commit. A passing run's
  touched tests and cases go on the PR or the issue's close-out, with the run id and head commit. A relevant case that
  skipped or is missing from the run counts as not run, even with every check green.
- A UI change also takes the run's screenshots of the cases it touches out of the results, looks at each, and attaches
  them to the same PR or issue comment.
- A failure in a test the change does not touch is still read before a rerun: `docs/ci-flakes.md` first, then the log.

# Manual Windows gate

Hosted CI skips the WSL and Docker cases. The agent working on a change runs them itself on the Windows box with
`agterm-windows/tests/integration/gate.ps1` (`docs/windows-gate.md`); there is no runner and no workflow for it.

- A PR touching WSL, the agterm-server install or start (`WSLServerEnsure`, `RemoteHost`, `NativeShell`'s server path),
  `remote.properties` remotes, Docker remotes, server panes, server overlays or presentation, or
  `tests/integration/{wsl,docker-remote,overlay,gate}*` needs a gate run on that PR's green `windows.yml` build.
  An issue fixed by such a change needs one before it is closed.
- Run it on the box, then post `gate-summary.md` on the PR and tick its test-plan line. A failure is fixed like red CI.
  A cloud session runs it with `scripts/azure-vm.sh gate` and stops the box after (`docs/windows-gate.md`).
  When the box is not attached to the session, say so on the PR once and ask the user to attach it.
- On the shared box, run every build and test run through `scripts/azure-vm/heavy.ps1`, and every console case or test app
  instance through its `-Lock console`
  (`docs/windows-gate.md`), one at a time; `azure-vm.sh gate` already does.
- A session's own clone on the box goes under the box user's profile, `%USERPROFILE%\src\<session>`, never in a drive
  root such as `C:\<name>` (`docs/windows-gate.md`).
- Run again after a later push changes those paths. The gate does not replace hosted CI: a red `windows.yml` is fixed first.

# Native Windows UI

Native Win32 work in `agterm-windows/` follows `.claude/rules/windows-native.md`, starting with its HiDPI audit: every change that creates, sizes or paints a window, control, font or icon is checked at the window's own DPI and across a monitor-scale change, and the PR states the audit's result.

# Test hooks

A seam a test or demo instance needs (a fixture path, a stand-in for a system file) is a `TestHook` in agtermCore,
turned on at run time by `AGTERM_TEST_HOOKS`, never `#if DEBUG`: CI tests the release portable zip (#670), which a
debug-only seam is missing from. A case checks `agtermctl test-hooks` before it relies on one.

# Onboarding

Every feature or setting that changes what the user can see, choose or turn on gets a decision on whether onboarding
announces or offers it: a new step in `OnboardingStep` (agtermCore) with its screen, or a line in the PR on why
Settings, the release notes or the site are enough. A change to an existing feature decides the same for the screens
that offer it: when what a screen offered changes enough that a profile which already answered should see it again,
the step moves to a new, higher ID (as the agents step moved from 1 to 2 in 0.49.2), which shows it once more to every
profile, new or updating. An ID is never reused for another step. A screen offers only what is not on yet, and passes
without a screen when nothing is left.

# Privacy policy and release notes

`agterm-windows/PRIVACY.md` describes what the code does, and the Store listing links to it. A PR that adds or changes a
network connection, what leaves the computer, or a file or registry key agterm-win writes updates PRIVACY.md in the
same PR. Every release's notes are written with PRIVACY.md open: the release PR checks it against what the release
changed, and updates it there or says it needs nothing.

The notes end with a `## Store` section, the Microsoft Store "What's new" entry in English, followed by a
`## Store uk-UA` section with the same entry in Ukrainian. Each fits Partner Center's 1500 characters.

# Before a PR enters CI

A PR is opened, and so enters CI, only once every feature in it has:

- been built and tested on a Windows VM (`win11` or Azure winx64);
- passed, on that VM, every integration case its change touches or adds (`agterm-windows/tests/integration/run.ps1 -Case`).
  The PR's own CI runs all the others, so the VM need not. The PR lists the cases, their results and the commit they ran on, or says that the
  change touches none and why. A later push that changes what a case covers runs it again;
- its onboarding decision (above): a new or renumbered step, or why none;
- for a port, its UI surfaces table (see the upstream parity section above), every surface drawn or given a named issue;
- its screenshots in its issue (below);
- been seen working by the user, with its screenshots, and confirmed. The issue carries `ui-review: waiting` from the
  moment the screenshots are posted and `ui-review: approved` once the user confirms; only the user's own confirmation
  sets it, never a peer's or an agent's. A change with nothing user-visible carries `ui-review: not needed` instead.

# Integration on a pull request

The cases run on the pull request so that what breaks shows before the merge. The result informs the merge and does not lock
it: GitHub allows merging a pull request whose integration is red, and these rules say when to.

- Merge the base branch in before the last push. The merge then has the files the run tested, and nothing runs twice.
- Green: merge.
- Red: read every failed case. The pull request may still go in when each failure is known: it fails on the base branch too,
  `docs/ci-flakes.md` has it, or an open issue does. Name each case with its reason and its issue in the pull request under
  "Known integration failures", and set the label `integration: known failures`.
- A case this change broke is fixed first. Merging with it broken needs the user's own word and an issue for the fix.
- The label `integration: skip`, set before the build ends, leaves the cases out of a pull request no case can see
  (documentation, comments, a workflow). The merge then runs them. A draft runs none either.
- A release is different: no case may be red on the commit it is built from, unless the user accepts that case by name.

# Screenshots in the issue

Whoever works on an issue and takes screenshots of what it changes (an experiment, a check that a feature works, an
integration case's `Save-Snapshot`s) puts them in that issue, with one line each on what it shows; work done without an
issue puts them in its PR. Screenshots left on a VM or in a scratch folder do not count.
GitHub's API cannot attach images to an issue, so they go to the `issue-assets` branch, one folder per issue or PR
(`issue-<N>-<topic>-<date>` or `pr-<N>-<topic>-<date>`), and the comment shows them by their
`https://raw.githubusercontent.com/andriyg76/agterm-win/issue-assets/...` URLs. Never merge `issue-assets` into a code branch.
A screenshot shows the feature, not the screen: take it from a small window rather than a maximized one, sized so what it
shows (a menu, a dialog, a button and its list) fills the shot, and crop to it when the window is still mostly empty.
A large terminal with one line at the top shows nothing.
