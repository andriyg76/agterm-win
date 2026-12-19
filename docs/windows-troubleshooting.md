# Windows troubleshooting

Where agterm-win keeps its files, the common problems, and what to include in a bug report.
[troubleshooting.md](troubleshooting.md) covers the upstream macOS app.

## Where things live

Every install type, the Microsoft Store app included, uses the same two folders:

- **State**, `%USERPROFILE%\.local\state\agterm-win`: the log (`agterm-win.log`; a notice bar with an error offers
  **Open Log**; it also holds a `phone redeem:` line for each use of a pairing code), agterm-server's `agterm-server.log`,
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

## A pairing code reads as expired right after it was made

The phone checks the code's deadline, which the host wrote with its own clock, against the phone's clock, so a host
clock that is off makes a fresh code read as expired. Add Phone and `agtermctl phone pair` warn when this PC's clock is
not synchronized (`w32tm /query /status`; `timedatectl` on a Linux host). Sync it with `w32tm /resync`, or turn on
**Set time automatically** in Settings ▸ Time & language. The `phone redeem:` log line gives the code's `expires` and the
host's time when it `checked` it.

## SmartScreen warns on first run

The GitHub installer and portable ZIP are not code-signed yet, so SmartScreen shows a warning the first time.
Choose **More info ▸ Run anyway**, or install from the Microsoft Store, which signs its package.

## Reporting a bug

Open an issue in the [agterm-win tracker](https://github.com/andriyg76/agterm-win/issues) with:

- the agterm-win version and how you installed it (Store, installer or portable ZIP);
- the Windows version and architecture (x64 or ARM64);
- steps to reproduce;
- the relevant lines of `agterm-win.log`, and `crash.log` after a crash.

Check the log for user names, host names and paths you do not want to publish before attaching it.
