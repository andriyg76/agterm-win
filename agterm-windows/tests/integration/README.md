# agterm-win integration tests

The cases launch the real window and read the terminal's text back, so they need an interactive desktop.
Build, fetch, and stage a self-contained app folder first (`stage.ps1` builds agterm-sh, which needs Go):

```powershell
cd agterm-windows
powershell -ExecutionPolicy Bypass -File scripts\fetch-server.ps1
powershell -ExecutionPolicy Bypass -File scripts\fetch-ghostty-vt.ps1
swift build
powershell -ExecutionPolicy Bypass -File scripts\stage.ps1 -Output $env:TEMP\agterm-win-stage
```

Run on the current desktop (windows open and close on their own; leave them be):

```powershell
powershell -ExecutionPolicy Bypass -File tests\integration\run.ps1 -App $env:TEMP\agterm-win-stage -Results $env:TEMP\agterm-results
```

Overlay cases live in `overlay-cases.ps1` (local program/html, WSL catalog program/html). `overlay-escape` presses Esc and Ctrl+. on a text page
as real keys: the first Esc clears its search, the second closes it, and Ctrl+. closes a page with no search (#223). Run them with
`-Case overlay*` (legacy names `overlay` and `overlay-html` still match). `-StepSeconds 2` pauses after every step that changes
the window, to watch a case run. (`run.ps1` keeps the filter in `$casePatterns`; do not name a loop variable `$case`
while `-Case` is set — PowerShell treats `$Case` and `$case` as the same variable.)

CI runs the same cases on the runner desktop through `ci-run.ps1` (`integration.yml`), always on a portable zip, the
build a release ships: `windows.yml` on its own x64 zip (after a merge into `windows-port` or `release/v*` and on manual runs), and the informational `arm64.yml` on the arm64 zip of the
latest build of the same branch, with that build's cases.
`arm64.yml` also runs the latest aarch64 agterm-server tarball on `ubuntu-24.04-arm` (`scripts/server-smoke.sh`).
`ci-run.ps1` turns on WER LocalDumps into the results' `dumps\agterm-server` (full) and `dumps\agtermctl` (mini),
after a fail-fast probe whose log line says whether the runner's job lets a dump through (#511).
For #818 it installs the WSL package when only the inbox stub is there, logs every process start with its parent chain to `procs.log`, closes any visible `wsl.exe` console and the image's open System Properties, minimizes the runner's `hosted-compute-agent` console, logs each change of the foreground window to `focus.log` and, after each `FAIL`, saves the visible windows and a
whole-screen shot to `desktop\` (the case has closed agterm by then; `focus.log` shows what took the keys).
`arm64.yml`'s manual run takes `cases` and `repeat` to run only some cases, many times, and `windows-run` to test a given
windows.yml run's package.

`-Case sidebar-resize` reproduces #62 with real mouse input through Windows hit testing. It grabs the divider
from the sidebar and terminal sides, enlarges and shrinks it, checks the minimum clamp and the actual child-window
positions, then verifies the saved width after an app restart. The case runs in the normal x64 and arm64 CI matrix,
without WSL or an architecture skip. Screenshots are saved before the drag, after each release, and after restart.
The expected drag behavior follows upstream agterm's `sidebarDivider` at `3dc9f06a7ffd6cfbdbfec3ecea3cecfede39186e`:
a wider grab handle, absolute pointer position, shared width limits, and persistence on release.

Or in Windows Sandbox, which keeps the host desktop free and starts from a clean machine with no network or WSL:

```powershell
powershell -ExecutionPolicy Bypass -File tests\integration\sandbox.ps1 -App $env:TEMP\agterm-win-stage
```

Command-window cases read the terminal's text back; the full-window cases in `shell-cases.ps1` start the window on
their own state directory and drive it with the staged `agtermctl` (session names, notifications, theme, keymap);
`settings-cases.ps1` sets Settings' controls with their own messages and checks native.json and what the window then does.
They save PNG snapshots beside their results: the window after every agtermctl command that changes it
(`NN-<command>.png`, numbered in order), at the case's own key steps and when it stops (`final.png`), and the
whole desktop after a `notify` to show its banner; CI uploads them in the `integration-results-<arch>` artifact.

`panes-cases.ps1` drives split panes, the scratch, the quick terminal and the dashboard with agtermctl, the title bar's
buttons and the keymap's chords, and reads back the tree, each pane's text and which terminals are on screen.

`agent-status-cases.ps1` sets agent status, context and info and reads them back through the tree and the title bar,
then runs the staged Claude Code, Codex, Copilot CLI and agy adapters with a hook's JSON on stdin, as the agents run them. `agent-hooks-worker` runs them
beneath copies of cmd.exe named after agents (and `agterm`, where the adapters' ancestry walk stops), checking that a
worker started by another agent leaves the spawner's status alone and a Codex directly in its pane still reports (#221).

`message-cases.ps1` sends `agtermctl msg` from inside one pane to another, reads the pending count, the `message` event
and the receiver's own `msg read --ack`; `server-panes` repeats it between a server row's panes.

`pick-ask-cases.ps1` opens picks and asks with `agtermctl --no-block`, answers them with keys posted to the palette
field and the ask panel (arrows, Enter, Esc, hotkeys, a typed query or field), and reads each outcome back through
`pick result` and `ask result`, the tree's `pickPending`/`askPending` and the session node's `ask`.

`command-coverage-cases.ps1` (`cover-*`) runs once each agtermctl command no other case calls (workspace, session
move/seen/collapse/convert, visibility, overlay toggle/copy, font, background, msg read/ack, pick open, zmx
screen/kill/prune), reads its effect back from the tree and checks the app is still running.

`title-bar-cases.ps1` sends the window the messages Windows sends its title bar (hit tests, clicks, presses on
minimize, maximize and close), then reads the outcome back and checks the pixels the bar painted.

Every user-visible feature lands with a case here that drives the real window the way a user or Windows does,
and reads the outcome back; a unit test of its logic alone does not cover it.

Overlay and presentation stages **A → B → E → D**, each with its own CI gate, are defined in
`docs/plans/20261123-windows-naming-keys-notifications-settings.md` (section **Presentation and overlays**).

## Cases on request

A case in `$shellOnRequest` runs only when named in full (`run.ps1 -Case`, `ci-run.ps1 -Only`, `prepare.ps1 -Cases`);
a wildcard, CI's run of every case included, never picks it. The localized cases (`localized-cases.ps1`:
`localized-title-bar`, `localized-settings`, `localized-palette`) are such: they switch the app to the language
`AGTERM_WIN_TEST_LANGUAGE` names (`uk` when unset) and photograph the title bar's menus, every Settings tab and the
palettes, for a review of texts cut short. Run them when a catalog or what they draw changes, and before a release for
every language `manifest.json` lists.

## Architecture skips

`run.ps1` may skip a shell case on a host whose native `PROCESSOR_ARCHITECTURE` makes it unreliable. Skips count as
passed and are recorded in `cases.json` under `skipped`.

| Case | Where | Issue |
|------|--------|--------|
| `overlay-keys` | native **ARM64** (`windows-11-arm`) | After `SendChord` sends Ctrl+W to the overlay terminal, the session under the overlay is closed instead of dismissing the overlay only. The same case passes on x64. Suspect focus / duplicate Close Session delivery on the arm64 runner. Track in PR/overlay work; remove the skip when arm64 matches x64. |
| `overlay-server-program`, `overlay-server-html` | CI without `AGTERM_WIN_GATE_WSL` | **SKIP** (smoke runs in `overlay-server-disconnected`). Set `AGTERM_WIN_GATE_WSL` for full WSL catalog gates (`docs/remote-linux-gate.md`). |

| Case | Scope | CI |
|------|--------|-----|
| `overlay-local-refusals` | local ctl errors | always |
| `overlay-local-program` | local program overlay lifecycle | always (`overlay` alias) |
| `overlay-local-html` | local WebView2 `--html` | always (`overlay-html` alias) |
| `overlay-page-keys` | a real Esc reaches a text page's own script and clears its search | always |
| `overlay-escape` | with no click, Esc clears a text page's search then closes it; Ctrl+. closes a page with no search | always |
| `overlay-failed-page-keys` | a page that failed to load keeps the keyboard on its host: Ctrl+P opens the palette over it, Esc closes it | always |
| `remote-list` | `agtermctl remote list`: remotes.conf records in file order by name, `self` on an ssh record to this PC's sshd (loopback on 22) and on no other host, forwarded port or command record; `--window` refused (#660) | always |
| `sidebar-drag-several` | Ctrl+click and Shift+click mark sidebar rows without moving the selection; a drag of a marked row nests the marked top-level sessions under a session in order, or makes marked companions top-level before a row; a plain click clears the marks (#662) |
| `catalog-status-glyph` | a window's catalog carries each session's status glyph as the sidebar draws it: Settings' shape and color, a `--color` override, `--blink` (#663) | always |
| `window-expose` | the title bar's menu hides a window from other hosts, whose catalog subscribe is then refused and whose all-windows list leaves it out, and the palette shows it again (#763) | always |
| `window-relay` | a second agterm-win opens a server window this one shows to other hosts as one of its windows (`relay: true`), its pane runs a line typed through it, a relayed window refuses to be shown on, and hiding the server window ends the relay until it is shown again (#763) | always |
| `window-relay-nolive` | outside Live sessions an all-windows hello lists only the server window this agterm-win shows, its own window is refused and the server window's catalog is served (#763) | always |
| `restore-rerun` | Re-run commands: `restore.capture`, relaunch replay in PowerShell and Git Bash, denylist | always |
| `restore-live` | Live sessions: a clean quit captures, a daemon that did not survive re-runs the command | always |
| `restore-autosave` | Re-run commands with no quit or capture: the autosave (every 5 minutes, 3 s via `AGTERM_WIN_FOREGROUND_AUTOSAVE_SECONDS`) saves each pane's program, a killed app re-runs it, and a pane whose folder is gone comes back at a prompt (#659) | always |
| `restore-reopen-pin` | Re-run commands: a session closed and reopened with `recent open` runs its `session restore` pin, and one with no pin comes back at a plain prompt without replaying its program (upstream d8067a258) | always |
| `visible-steps` | Previous / Next Visible Session: both sit in the Navigate menu, and a step from the menu or `session go --to next-visible` skips a folded workspace's sessions while plain `next` does not; an empty workspace draws no fold triangle; snapshots of the sidebar with pink and red tints and of the Navigate menu (upstream #1389, 06bade7b7, 4605ae4eb) | always |
| `link-open` | `browser links` and its `tree` read-back, a Ctrl+clicked link as the session's page overlay at overlay75's size, Settings' Open links in | always |
| `click-file-opener` | a keymap `open *.md` rule runs instead of the page for a Ctrl+clicked markdown path, with the file in `AGT_PATH` (#443) | always |
| `docker-server-click-file` | a path Ctrl+clicked in a server pane opens the Linux server's page here through `link.click`, and a path the server lacks opens nothing (`server-click-cases.ps1`, #443) | skip without Docker |
| `click-file-pages` | a Ctrl+clicked image, markdown, `path:line` text and HTML path printed in a pane opens as the session's clicked page of that kind (#443) | always |
| `ghostty-conf` | ghostty.conf's background and font-size at launch, `config reload` and its count, the global-config box | always |
| `settings-key-mapping` | Settings ▸ Key Mapping: the folder from native.json, Reload's diagnostics, Use Default, the held layout | always |
| `hud-local` | local `session hud` open, update, replace, `--hide-after` | always |
| `overlay-keys` | local keyboard / Close Session | x64 (arm64 skip) |
| `overlay-server-disconnected` | WSL smoke, overlay on unknown id | always |
| `overlay-server-program` | WSL catalog program overlay | skip unless `AGTERM_WIN_GATE_WSL` |
| `overlay-server-html` | WSL catalog `--html` | skip unless `AGTERM_WIN_GATE_WSL` |
| `server-panes` | agterm-server split, both panes leading and a restarted pane leading again (#607, #594), scratch, ratio and focus, mail, pages, HUD and sounds, on a local agterm-server (`local-server-cases.ps1`, #428) | skip without `AGTERM_WIN_SERVER_ZIP` |
| `docker-server-panes` | `server-panes` against the Linux agterm-server on the `docker-remote` container (gate) | skip without Docker running Linux containers |
| `server-detach`, `server-pickers` | detach/reattach and the remote pickers on a local agterm-server (`server-twin-cases.ps1`, #428); their `docker-` twins run the same on the Linux server in the gate | skip without `AGTERM_WIN_SERVER_ZIP` / Docker |
| `server-dashboard` | a server window's sessions as dashboard cards, a split's two panes included, the blocked chip's color, and a click entering a server session (#722) | skips without `AGTERM_WIN_SERVER_ZIP` |
| `server-snooze` | a server session snoozed in its server window: hidden there, kept in the window's view state, and back on unsnooze (#796) | skips without `AGTERM_WIN_SERVER_ZIP` |
| `server-agent-pause` | after the SSH agent refuses a login the server window reads `paused`, shows the notice and starts no login through the catalog's backoff; `window remote reconnect`, then the notice's Retry, connect it again (#769). A gate exe in front of the local server's agterm-sh.exe answers as a refusing agent while a marker exists (`server-agent-pause-cases.ps1`) | skips without `AGTERM_WIN_SERVER_ZIP` |
| `perf-counters` | Help ▸ Start Performance Counters switches agterm-win's counters on (the entry then reads Stop), a session and switches are counted, Stop writes `perf\agterm-win-*.json` and names it in a notice, with no terminal text or command line in it; `agtermctl debug counters start/stop/status` agree (#892) | |
| `server-perf-counters` | agterm-server's own counters, switched with `debug counters` on its socket: its window and a session on it are counted, and stop writes `perf\agterm-server-*.json` in its state directory with control requests, catalog snapshots and zmx lists (#892) | skips without `AGTERM_WIN_SERVER_ZIP` |
| `default-folder`, `server-default-folder` | a workspace's and the root's default folder start new sessions there, `--cwd` wins, clear and refusals; the server one on a local agterm-server, its `docker-` twin over ssh in the gate (`default-folder-cases.ps1`, #480) | `server-` skips without `AGTERM_WIN_SERVER_ZIP`, `docker-` without Docker |
| `phone-cli` | `agtermctl phone list`, `push`, `upgrade` (changed, then current, #626), `remove` and the `pair`/`redeem` refusals, a chosen sshd's Windows paths included (#625), on a keys file of the case's own (`AGTERM_SSH_FIXTURE` under the `ssh-fixture` test hook), the push book in the state directory (`phone-cases.ps1`, #489) | always |
| `jump-list` | the taskbar Jump List (#833): the list names every task, and each task's `agterm.exe --task` hands it to the running instance and ends: New Session adds a session, Recent Sessions opens the recent-sessions menu, Sessions Needing Attention opens and closes its picker, Quick Terminal and Dashboard toggle, New Window opens a window (`jump-list-cases.ps1`, under the `jump-list` test hook) | always |
| `ssh-link` | `ssh://` links (#909): `agterm.exe --url` hands a link to the running instance, which opens a session named after it running ssh, held on the error of a closed port; a link carrying an option opens nothing; a Ctrl+click on a printed link opens one; Settings > SSH keeps Run ssh in (`ssh-link-cases.ps1`) | always |
| `ssh-link-agent` | with the agent offers on and Windows' ssh-agent stopped, an ssh:// link first offers to turn the agent on; Not Now opens the session (`ssh-link-cases.ps1`; skipped when the runner's agent runs) | always |
| `ssh-agent-missing`, `ssh-agent-stopped`, `ssh-agent-running` | Settings ▸ SSH ▸ Windows SSH agent with the `ssh-agent` test hook standing in for the agent: missing disables the switch and Turn On Agent…, keeps the switch's saved value on Save and lets a link open without an offer; stopped offers Turn On Agent… and a link offers it; running keeps the switch on with nothing to turn on; the machine's service is never touched (`ssh-link-cases.ps1`) | always |
| `default-terminal` | agterm as Windows' default terminal (#908): Settings > System writes the handoff chain, a cmd.exe started with its own console opens as a session that shows its output and takes typing, closing the session ends cmd, and turning it off gives `HKCU\Console\%%Startup` back; the runner's own values are put back whatever happens (`default-terminal-cases.ps1`) | always |
| `welcome-classic`, `welcome-terminal`, `welcome-update`, `welcome-hooks-on` | onboarding in both dialog styles: a new profile gets its look (step 4), then where it works (step 5), the agent hooks and skill (step 2, Skip turns hooks off) and the default terminal and ssh:// links (step 3); a profile that skipped the hooks before 0.49.2 (step 1) starts at where it works; a profile with hooks on gets only where it works and the system screen, which leaves its hooks on; every run ends at step 5 with nothing waiting; Not now registers nothing, nor does the isolated instance (`welcome-cases.ps1`) | always |
| `welcome-look` | the look step on trial: Larger and Compact show at once, a setting saved meanwhile (`browser links`) writes the kept text size and density, and Skip keeps none of it (`welcome-cases.ps1`) | always |
| `welcome-access` | the terminal-style panel in UI Automation: the look step reads as a dialog of named groups, radios, a list with its value and buttons, the keyboard focus moves with Down, and a radio's Select chooses it (`welcome-cases.ps1`) | always |
| `welcome-places` | the places step of a profile with no server lists the hosts of a fixture ssh config, following `Include` and leaving out patterns and `Match`, with Windows ticked and fixed and nothing else ticked; Skip adds no record (`welcome-cases.ps1`) | always |
| `phone-probe` | the iPhone app's `agtermctl version` probe reads the terminal as a Mac serving every window (`macCatalog.windows`) and closing sessions it serves (`macCatalog.checkedClose`) | always |
| `phone-held` | agterm-win holds an agent's question for a paired phone only while no one is at the PC (#624): refused unpaired and, where the desktop takes `SendInput` (not a hosted runner), while the PC is in use; held once it is idle past a 2-minute Settings ▸ Phones inactivity timer and listed in the activity catalog, answered with `question answer`, cancelled, handed back by a key in the pane and, with `SendInput`, by the PC coming into use, refused after the phone's line goes | always |
| `server-phone-held` | an agent's question is held for a paired phone only while no window shows its pane: refused unpaired and, with `SendInput`, while shown, held after `session detach`, handed back on reattach, refused after `phone remove`; its `docker-` twin over ssh in the gate and `wsl-phone-held` in `wsl-server-gate.ps1` | skip without `AGTERM_WIN_SERVER_ZIP`, `docker-` without Docker |
| `server-phone-pair` | the `docker-server-phone-pair` flow against agterm-server on the runner, the phone logging in to the runner's own Win32-OpenSSH sshd (installed and started by the case, DefaultShell `agterm-sh.exe`, no `Match Group administrators`, see #508) as the runner's user; the invite must run the server's agtermctl by its quoted Windows path | GitHub-hosted runners only (it changes the machine's sshd); skip without `AGTERM_WIN_SERVER_ZIP` |
| `pair-phone-window` | Pair Phone with <server>… in a window on agterm-server, first saying the phone is paired with the server and not the window, the phone logging in to the runner's sshd as in `server-phone-pair`: with Dialog style Classic the code, an address typed under it (which the new code must name), the phone's digits and Decline are cards and nothing is added; with Terminal they are ask panels and Add Phone adds the phone; snapshots of each step are the feature's showcase | GitHub-hosted runners only (it changes the machine's sshd); skip without `AGTERM_WIN_SERVER_ZIP` |
| `pair-phone-intro` | What Pair Phone pairs with (the host, not the window) before any code (#848): Pair Phone with This PC… as a Classic card and a Terminal panel, a server window's Pair Phone with <server>…, and Settings ▸ Phones ▸ Add Phone; Cancel and Esc make no code | skip without `AGTERM_WIN_SERVER_ZIP` |
| `pair-phone-local` | Pair Phone with This PC… in the main window, with Dialog style Terminal: what is paired, the code panel, the phone logging in to the runner's sshd and added at once, the added panel; the snapshots are the site's phone page | GitHub-hosted runners only (it changes the machine's sshd) |
| `settings-phone-pair` | Settings ▸ Phones on the runner's own sshd (as in `server-phone-pair`): Add Phone… shows a code without a confirmation step, Copy Code hands it to the phone, the phone logs in and is added at once, the dialog names it, `phone list` reads it, and Remove takes it off; snapshots of the code, the added phone and the list | GitHub-hosted runners only (it changes the machine's sshd) |
| `palette-log-level` | the default log holds only `warn:` and `error:` lines, the command palette's Log Level… asks with a list starting on Warn, and Debug and then Off take effect at once, native.json stays as it was; snapshots of the palette row, the dialog and the HUD | always |
| `saved-environment` | a user variable and a `PATH` folder saved while agterm runs reach a session opened afterwards, and leave with their removal; the case edits the user's own `PATH` and puts it back |
| `phone-theme` | Settings ▸ Phones ▸ Use this terminal's theme on phones (#756, upstream #1251): a phone's `zmx present` snapshot carries no look while it is off (the default), the terminal's theme, cursor and 16-color palette once Save turns it on (`phonesUseTheme` in native.json), a `theme set` after, and none once it is off again; snapshots of the tab before and after the switch | always |
| `phone-forward` | a phone key's localhost page forward on the runner's own sshd (#626, umputun/agterm#1215): a legacy `restrict,pty` line refuses `-L` to the loopback, `phone upgrade --key` rewrites it to the current options (changed, then current, an unpaired key refused, a foreign line kept), and the upgraded line forwards to a listener on 127.0.0.1 but not to another address | GitHub-hosted runners only (it changes the machine's sshd) |
| `docker-server-phone-pair` | `phone pair` in a pane of a server window reached over ssh, with the case playing the iPhone app from Windows through the same published sshd: the code's host key checks out, its invite seed logs in, the pane and the redeem show the same digits, a typed y adds the phone and removes the invite; snapshots of the code and the prompt | gate only (Docker) |
| `local-server-overlay-program`, `local-server-overlay-html`, `local-server-status` | the WSL gate's overlay and status cases on a local agterm-server session | skip without `AGTERM_WIN_SERVER_ZIP` |
| `server-holds-state` | agterm-win started on the state a local agterm-server serves shows why and exits, and the server keeps answering (`local-server-cases.ps1`, #637) | skip without `AGTERM_WIN_SERVER_ZIP` |
| `server-other-version-connects` | a local agterm-server reporting another version, reached through its agterm-sh.exe, connects with no question and no install (#608; `local-server-version-cases.ps1`) | skip without `AGTERM_WIN_SERVER_ZIP` |
| `server-presentation` | a server session's terminal and gui asks, a pending ask on an unselected session and picks show in the server window and answer the server (`server-presentation-cases.ps1`, #499); `docker-server-presentation` runs the same on the Linux server in the gate | skip without `AGTERM_WIN_SERVER_ZIP` / Docker |
| `attach-remote` | `zmx attach --companions` and Attach Remote... (#380), a restarted split that stays and leads its new shell (#606, #594), a rename that reaches the origin and comes back from it (#623), on a local agterm-server (`server-attach-cases.ps1`); their `docker-` twins run the same on the Linux server in the gate | skip without `AGTERM_WIN_SERVER_ZIP` / Docker |

Sandbox needs the `Containers-DisposableClientVM` feature, a restart, and one manual start from Start to finish
installing its client. Each case leaves `screen.txt`, its state directory (`agterm-win.log`, `crash.log`) and
`cases.json` under the results folder.
`wsl-cases.ps1` start a distribution no machine has, so they need no WSL and run in Sandbox and on CI too: they read
back what was started, asked and saved, and how WSL auto-ensure probes and reports failures. Cases `wsl-ensure-probe`,
`wsl-ensure-reprobe`, and `wsl-install-unreachable` pin that behaviour; only a live install connects. Each seeds
`config\remotes.conf` with `[remote.agterm-test-absent] wsl = 'agterm-test-absent'`, except `wsl-not-at-launch`
and `wsl-at-launch-unseeded`, which check the file agterm writes from `wsl -l -q`, the second before a start at launch
resolves its name (the first listed distribution, `agterm-test-absent` with none). They read a remote through `window list` as its remote window,
open it with `window remote open`, try `session new --remote`, and change its start at launch in Settings ▸ General;
`wsl-install-unreachable` also runs `agtermctl server install` and expects the reason the notice showed. `notice-bar` uses
that failure to drag the notice bar to the bottom and back, check the terminal reflows and the bar follows the theme,
press Retry, and close it, reading the bar's text, position and pixels.

`wsl-sim/` is a WSL-like distribution in Docker for reproducing the user manager and hidden-bus cases by hand (its README).

`docker-remote-cases.ps1` builds `docker-remote\Dockerfile` (Ubuntu LTS, systemd as pid 1, a lingering user, since
agterm-server runs only as a systemd user unit), starts it under a unique name with no published port, and defines it in
`remotes.conf` as `agterm-docker`, reached by `docker exec` through `docker-tty.exe`, which the case compiles from
`DockerTty.cs` and which adds `-t` only when stdin is a console. With the window minimized it runs `agtermctl server
install`, opens the remote window, makes a session and reads its prompt, types a command and reads it back with the
pane's pty and size, closes the session and checks its daemons ended, stops the container and checks the remote
disconnects, then starts it and checks it reconnects and makes a session again. It records, rather than asserts, that the
container's loopback is not reachable from Windows: a defined remote gets no `-L` forward. The container and image are
removed whether the case passed or not. It needs Docker running Linux containers and skips without them, as on CI; run
it alone with `-Case docker-remote`.

`wsl-sim-cases.ps1` runs `wsl-sim-heal` on a `wsl-sim` distribution (`wsl-sim\README.md`) with `WSLG=after`, reached as
`docker-tty.exe exec -i <container> /usr/local/sbin/wsl-enter -e`, the shape of a WSL remote. It installs agterm-server over
a visible bus, stops it, boots with the bus hidden, and checks that the window's start runs `heal-user-manager`, the
server starts, the bus answers again, no notice offers Restart WSL, and the remote window connects. It needs Docker running
Linux containers and a stage whose `SERVER_RELEASE` names an agterm-win release (upstream's server has no
`heal-user-manager`), and skips without either; run it alone with `-Case wsl-sim-heal`.

On a machine with a working agterm-server in WSL, run the optional gate; `gate.ps1` runs it with every WSL and Docker
case, on a distribution of its own, with `AGTERM_WIN_GATE_WSL` naming it (`docs/windows-gate.md`).
`gate-wsl.ps1 -New agterm-gate-local -App <stage>` makes such a distribution by hand, and `-Remove agterm-gate-local` removes it:

```powershell
powershell -ExecutionPolicy Bypass -File tests\integration\wsl-server-gate.ps1 -App $env:TEMP\agterm-win-stage -Results $env:TEMP\wsl-gate -Distribution <name>
```
