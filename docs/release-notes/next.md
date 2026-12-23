## New features

- **`agterm-server update`** (#609). An agterm-server installed with the one-line installer or `agterm-server install`
  updates itself, on Windows and Linux: `agterm-server update --check` says whether a newer release is out, and
  `agterm-server update` downloads it, checks its checksum and installs it over the running server, whose sessions
  stay. A copy installed by winget, Chocolatey or Scoop, or from the release's installer, says which command updates it
  instead.
- **Pair Phone says what it pairs with** (#848). Window ▸ Pair Phone with This PC… (in a server window, Pair Phone
  with agterm-server on HOST…) and Settings ▸ Phones ▸ Add Phone first explain that the phone pairs with the host, not
  the window, and gets every session and window that host shows to other hosts; Continue goes on to the pairing code,
  Cancel stops.
- **Hosts say which platform they run on** (#755). agterm for Windows and agterm-server answer `agtermctl version` with
  `kind`, `windows`, `linux` or `macos`, and the plain output prints it as `platform:`, so a phone or another host can
  name a host as Windows, Linux or Mac rather than by how it serves.
- **Server windows reuse their shells** (#895). A WSL or docker server window runs its short commands (`session new`,
  `session close`, `version` after the connect and the like) on a few shells it keeps open on that host, rather than
  starting `wsl.exe` or `docker exec` for each one: connecting a WSL server and opening and closing six sessions started
  `wsl.exe` 19 times instead of 37. A shell left idle closes after a minute; the connect's own handshake still runs on
  its own, so Stop and Retry end it as before.
- **Performance counters** (#892). Start Performance Counters in the command palette, the `--perf-counters`
  launch parameter or `agtermctl debug counters start` switches on counters of where agterm-win's time goes: key to
  first output, parsing and painting, session switches, main-thread stalls over 50 ms, control requests (queued, run,
  reply), server connects and child processes by kind. Stopping them, or quitting, writes one JSON file to the state
  directory's `perf` folder, with kinds, counts and times only and nothing sent anywhere. agterm-server has its own:
  `agtermctl debug counters start` on its socket or `AGTERM_PERF_COUNTERS=1` at its start. Off by default, they cost
  nothing then. Windows troubleshooting tells how to read them for a bug report.
- **Install and update through Scoop** (#850). `scoop bucket add agterm https://github.com/andriyg76/scoop-bucket`, then
  `scoop install agterm/agterm-win`: the portable build for x64 or arm64, with `agtermctl` on PATH and a Start menu shortcut.
  Check for Updates in such a copy offers the `scoop update` command.
- **Links in a HUD open** (#863). Ctrl+click a link in the panel an agent or script shows over a session. A HUD of a server
  session opens web links only, never a file of this PC.
- **Reload Page, and Esc on a web page** (agterm #1306, #1312). F5 reloads the page in front, and `agtermctl session overlay
  open --url URL --esc close` (or `hide`) lets Esc close or hide a web page that leaves the key alone.
- **Insert text where the cursor is** (agterm #1302; #861). `agtermctl insert` types into the focused field of the page or
  question in the front window, for dictation and snippet tools.
- **Sidebar projections** (agterm #1308; #861). A script can show its own selection of sessions in the sidebar:
  `agtermctl sidebar projection set`, `show` and `delete`, in local and server windows.
- **A server window's color stays on this PC** (#847). The Tint of a server window is kept by agterm-win and works while the
  server cannot be reached; it no longer changes the window on other devices.
- **A quieter log**. `agterm-win.log` keeps only warnings and errors. For a bug report, set
  **Log Level…** in the command palette to Debug or Trace, run `agtermctl log debug`, or start agterm with
  `--log-level debug`; agterm-server takes the same command and option. See
  [Log level](https://github.com/andriyg76/agterm-win/blob/windows-port/docs/windows-troubleshooting.md#log-level).
- **Open Log moved to the command palette.** The Help menu now holds Developer Documentation…, Check for Updates… and
  About; Open Log and the performance counters are rows of Ctrl+Shift+P. A notice bar's Open Log button is unchanged.

## Fixes

- **agtermctl and agent hooks answer faster** (#891). agterm for Windows opened its log again for every line, on the thread
  that draws the window, and an antivirus scan held each opening for about a frame: a control request took ~20 ms where it
  now takes ~2.
- **A page runs its scripts only with `--js`** (#865). `agtermctl session overlay open --url` and `--html` ran a page's own
  scripts whatever `--js` said; without it they no longer do, as on a Mac. Add `--js` where a page needs its scripts.
- **A Linux agterm-server survives a reinstall** (#868). Without systemd, half of the reinstalls over a running server left
  none running; the installer now waits for the old one to exit.

## Infrastructure

- **Provenance for every download** (#855). The release carries a signed build provenance (`.intoto.jsonl`) for its
  installers, zips and server archives, and SECURITY.md says how to report a vulnerability in private.
- **agterm-sh is built with Go 1.27.5** (#859).

## Store

What's new since 0.48.1

New
- agterm-server updates itself with one command.
- Pairing a phone first says what the phone will see.
- Ctrl+click opens a link in the panel an agent shows over a session.
- F5 reloads the web page in front.
- Scripts can type into the focused field and show their own list of sessions in the sidebar.
- A server window's color stays on this PC.
- Server windows start fewer processes.
- Performance counters in the command palette help to find what is slow; nothing is sent anywhere.
- A quieter log: only warnings and errors, with Log Level in the command palette.
- Open Log moved from the Help menu to the command palette.

Fixes
- The window no longer pauses for a moment at each command from agtermctl or an agent hook.
- A web page opened by a script runs its own scripts only when asked to.
