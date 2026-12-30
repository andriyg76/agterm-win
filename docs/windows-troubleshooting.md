# Windows troubleshooting

Where agterm-win keeps its files, the common problems, and what to include in a bug report.
[troubleshooting.md](troubleshooting.md) covers the upstream macOS app.

## Where things live

Every install type, the Microsoft Store app included, uses the same two folders:

- **State**, `%USERPROFILE%\.local\state\agterm-win`: the log (`agterm-win.log`; a notice bar with an error offers
  **Open Log**, and so does Open Log in the command palette, Ctrl+Shift+P; it also holds a `phone redeem:` line for each use of a pairing code), agterm-server's `agterm-server.log`,
  each kept across starts and moved to `.1` past 4 MB, `crash.log`, settings (`native.json`), the control socket `agterm-<hash>.sock`, where the hash comes
  from the state folder's path, and Live sessions' zmx sockets and logs in `z\<id>`. agterm-server keeps its state here
  too (#637), so whichever of the two starts first serves, and the other says so and does not start. A server installed
  before that kept `state\agterm-server`; the upgrade ends its sessions and leaves the folder on disk.
- **Config**, `%USERPROFILE%\.config\agterm`, upstream agterm's config folder:
  - **Keymap**: `keymap.conf`. **Edit ▸ Preferences ▸ Edit Keymap…** opens it.
  - **Launch profiles**: `profiles.properties`. **Edit ▸ Preferences ▸ Edit Launch Profiles…** opens it, and Reload Keymap applies it. `Work = remote:work` opens a plain terminal on the `remotes.conf` record `work` (ssh, putty, wsl or docker), with a login shell; a name the file lacks is skipped with a log line.
  - **WSL and remote hosts**: `remotes.conf`. **Edit ▸ Preferences ▸ Edit Remotes…** opens it, writing a commented
    starter first when it is missing; menus read it again on each open.
  - **Themes**: `themes`.
  - **Agent status scripts**: `agent-status`.

Each Edit command, and Open Log, opens the file with the program Windows associates with its type; a type with none
shows Open with, where the program picked can become its default.

`AGTERM_STATE_DIR` moves the state folder, as on a Mac, for example to run an isolated second instance; that instance keeps
its config in the state folder's `config`.

agterm-win 0.44.1.11 and earlier kept everything in `%LOCALAPPDATA%\agterm-win` (the Store app in
`%LOCALAPPDATA%\Packages\AndriyGushuley.agterm_<id>\LocalCache\Local\agterm-win`). The first start of a later version
moves state there into the new state folder while that holds no `native.json` or `windows` folder, and config while the
config folder holds none of the old files; otherwise it leaves the old folder alone. Live sessions an older version
started end at that start, and their `zmx` folder is removed.

## Log level

`agterm-win.log` holds warnings and errors, each line marked `warn:` or `error:`. The other levels:

| Level | Adds |
|---|---|
| `off` | nothing |
| `error` | only what agterm failed at |
| `warn` | the default: also refusals, lost links and lines of a config file it could not read |
| `debug` | what agterm did: sessions, windows, connects, control commands that change something |
| `trace` | what repeats: control commands that only read, catalog updates |

**Log Level…** in the command palette shows the level in effect and lists them all; the one picked applies at once and holds
until agterm restarts. `agtermctl log debug` does the same, and `agtermctl log` prints the level in effect.

At launch the level comes from the first of these that names one: `agterm.exe --log-level debug`, the
`AGTERM_LOG_LEVEL` environment variable, `"general": {"logLevel": "debug"}` in `native.json`. `phone redeem:` lines are
written at every level.

agterm-server's log has the same levels: `agterm-server --log-level debug` or `AGTERM_LOG_LEVEL` where it starts, and
`agtermctl log debug` run on its host (or with `--socket` naming its socket) until it restarts.

## agtermctl cannot connect

`agtermctl` finds the running app's control socket from `AGTERM_STATE_DIR`, or from the default state folder when it is unset.

- Start agterm-win first; the CLI does not launch it.
- Sessions inherit the app's `AGTERM_STATE_DIR` when it was started with one. In another terminal, a stale or different `AGTERM_STATE_DIR` points `agtermctl` at another instance's socket: unset it, or pass `--socket`.

## Checking the keymap

Changes to `keymap.conf` apply after a reload.

- **Edit ▸ Preferences ▸ Reload Keymap**, or `agtermctl keymap reload`, re-reads the file. The command prints how many problems it found; `0` means a clean reload.
- `agtermctl keymap list` shows what is actually bound, with each problem in full.
- `agtermctl keymap check FILE` checks a file before it replaces `keymap.conf`, agterm-win running or not: it prints the same problems, Windows-only ones included (a chord Windows keeps, an action agterm-win lacks), or `ok`, and exits 1 on any.
- [windows-shortcuts.md](windows-shortcuts.md) lists the Windows defaults and how `cmd` maps to keys.

## Settings are not saved

When `native.json` cannot be read or names a restore mode this build does not know, agterm-win starts with default
settings, keeps the Live sessions the file may have asked for, and saves nothing over it: a notice bar says so, with
**Settings…**. Fix the file and restart, or pick a mode under **Settings ▸ General ▸ Restore sessions** and Save (or run
`agtermctl restore mode MODE`): the original is first kept as `native.json.bak` (`.bak.2` and up past an existing
one), then saving works again.

## Sessions ended after an update

A Microsoft Store update ends the package's processes, so local sessions close and do not reattach.
This is a Windows platform limit for packaged apps.
Sessions on a WSL server run inside the distribution and survive it: open them again from the sidebar.

## A WSL server does not start

A failed start shows a notice bar with the reason and **Retry**, **Install** or **Restart WSL**, plus **Open Log**.
The log records the probe, the install and the server's exit code.
The first install downloads agterm-server from GitHub, the release this build of agterm-win ships with, so it needs
network access to GitHub.

## WSLg hides the systemd user bus

With `systemd=true`, WSLg can mount its own folder over `/run/user/<uid>` after systemd has started there, and the
systemd user manager's sockets disappear from view: `systemctl --user` answers `Failed to connect to bus`, and
agterm-server neither installs nor starts.
It happens on some boots and not others.

agterm-win and agterm-server repair it themselves: they restart the user manager in place, which brings its sockets
and the user D-Bus back into the folder you now see, and the server starts.
The notice bar shows "WSLg hides the systemd user bus; restoring it…" while that runs.

On Ubuntu 22.04 and other distributions with systemd 249 or older, the user manager cannot be restarted that way.
The notice then offers **Restart WSL**; by hand, run `wsl.exe --terminate <distribution>` from Windows and open the
distribution again.

`agterm-server heal-user-manager` in the distribution runs the repair by hand: exit 0 repaired, 4 still hidden,
3 no user manager.

## SmartScreen warns on first run

The GitHub installer and portable ZIP, and agterm-server-win's installer, are not code-signed yet, so SmartScreen
shows a warning the first time. Choose **More info ▸ Run anyway**, or install agterm from the Microsoft Store, which
signs its package.

## Agent status

Since 0.49.2 each agent hook runs `agtermctl agent-hook <agent> <event>`. It only passes the event to agterm, which
decides the status, so a hook takes a fraction of a second where the PowerShell scripts took one to three. Claude Code's
question hook runs `agtermctl agent-question` itself. Updating from a version with the PowerShell scripts rewrites
agterm's entries in place; Codex then asks you to approve its hooks again with `/hooks`, and runs none of agterm's until
you do.

**`agent_hooks.conf`.** `%USERPROFILE%\.config\agterm\agent_hooks.conf` says what each event sets. It is written on
first launch with every built-in line commented out; uncomment and edit a line to change it. A saved change applies
from the next agent event. Each line is `<agent> <event> <status> [--blink] [--auto-reset]`, the status one of
`active`, `blocked`, `completed`, `idle` or `ignore`. Any name works, so an agent of your own reports with
`agtermctl agent-hook my-agent finished` and a line `my-agent finished completed --auto-reset`. A line with an error is
skipped and named in a notice at the top of the window, which an agent event after the fix clears. The rules for
subagents, background tasks, a question in Codex's last message, Codex's approval prompt and agy's status line stay in
agterm. An update replaces the file while you have not edited it. An agterm-server on Windows reads its own copy on its
PC.

**Cursor.** Cursor's command-line agent for Windows (2026.12.23) reports neither the end of a turn nor a request to run
a command, so agterm shows no status for it: a Cursor session turns working only once its agent has sent a turn's end
in that pane, as Grok Build's Agents Window does. A `cursor` line you uncomment in `agent_hooks.conf` applies without
waiting.

**Going back to an agterm older than 0.49.2.** Remove the entries that run `agtermctl agent-hook` or
`agtermctl agent-question` from these files first, or the older agterm keeps them and each prints an error at every
agent event:

- `%USERPROFILE%\.claude\settings.json`
- `%USERPROFILE%\.codex\config.toml`
- `%USERPROFILE%\.copilot\hooks\agterm-status.json`
- `%USERPROFILE%\.gemini\config\hooks.json`
- `%USERPROFILE%\.gemini\antigravity-cli\settings.json`
- `%USERPROFILE%\.grok\hooks\agterm-status.json`
- `%USERPROFILE%\.cursor\hooks.json`

Each file keeps a `.bak` copy from before the update. `grok inspect` lists errors for agterm's entries in
`.cursor\hooks.json` while Grok's `cursor_hook_entries` is off, as it did before.

**Several Codex sessions in WSL or on Linux.** Codex sessions running at once there share one Codex server, so one
session's status can show on another's row. Start Codex with `codex --no-daemon` to give each session its own.

## Performance counters

When something is slow, the performance counters say where the time goes, on agterm-win's side and on agterm-server's
separately. They are off by default and cost nothing then; nothing is sent anywhere.

- **agterm-win:** Start Performance Counters in the command palette (Ctrl+Shift+P), or start agterm with
  `--perf-counters`. Do what is slow, then Stop Performance Counters in the palette: a notice names the file, which is also
  written when agterm quits with them on. `agtermctl debug counters start|stop|status` does the same.
- **agterm-server** (WSL, Linux or Windows): `agtermctl debug counters start` in one of the server's own sessions, which
  reach its socket, or `--socket <server socket>` from elsewhere on that host; `stop` the same way. Or start the server with
  `AGTERM_PERF_COUNTERS=1`, which it removes from its environment so the panes' programs do not inherit it. The server
  writes the file when switched off and when it stops (SIGTERM, SIGINT, a Windows console stop); a killed server writes
  none.

The file is `perf\agterm-win-<time>.json` or `perf/agterm-server-<time>.json` in that program's state directory. It
holds kinds, counts, times and sizes only: no titles, commands, paths, host names or terminal text. For each timed kind
it gives the count, total, max and p50/p95/p99 from a histogram of ×1.25 steps from 0.1 ms, so a percentile is exact to
within 25%; `timeline` is a per-second count of bytes read, keys, paints, sidebar paints, milliseconds of main thread
stalls, control requests and child processes started by kind (wsl, ssh, docker, zmx, agtermctl, a shell, other), for the
last 15 minutes.

| kind | side | what is timed |
|---|---|---|
| key to first output after it | win | a key written to a pane until the pane's next output; in a busy pane that output may be something else, not the key's echo |
| parse output, paint | win | one batch of output through the terminal parser; one paint |
| session switch to next paint | win | a session selected until the next paint |
| sidebar paint, sidebar rebuild | win | one paint of the sidebar; the sidebar brought to the model after a change |
| main thread stall | both | the main thread did not run queued work for over 50 ms (timed only while the counters are on) |
| control request queued, run, reply | both | an `agtermctl` request waiting for the main thread, running, and its reply being written |
| server connect | win | a server window's connect from its start until it settled |
| pane start to first output | win | a pane's program started until its first output |
| catalog snapshot, zmx list | server | one catalog built for its viewers; one `zmx list` (the count of daemons is in `totals`) |

## Reporting a bug

Open an issue in the [agterm-win tracker](https://github.com/andriyg76/agterm-win/issues) with:

- the agterm-win version and how you installed it (Store, installer or portable ZIP);
- the Windows version and architecture (x64 or ARM64);
- steps to reproduce;
- the relevant lines of `agterm-win.log`, and `crash.log` after a crash. The log keeps only problems by default: for a
  report, set **Log Level…** in the command palette
  to Debug and repeat what went wrong ([Log level](#log-level));
- for a slowdown, the performance counters' file (above) taken while it happened.

Check the log for user names, host names and paths you do not want to publish before attaching it.
