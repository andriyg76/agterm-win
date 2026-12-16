## Before you upgrade

- **Upgrading agterm-server on Windows ends its running sessions** (#637). Its state moves to agterm-win's
  `%USERPROFILE%\.local\state\agterm-win`; the install warns first and leaves the old `state\agterm-server` folder on
  disk. While agterm-server runs, agterm-win does not start: quit the server first, or reach its sessions with
  `agtermctl`.
- **`agterm-ssh.exe` is gone** (#630, #716). The ssh shim is `agterm-sh.exe` now, and the installer and `server install`
  remove the old copy. If sshd's DefaultShell still names `agterm-ssh.exe`, ssh logins to that PC fail until it is
  repointed; the notice bar says so. In an administrator PowerShell, with the installer's folder
  `%LOCALAPPDATA%\Programs\agterm`:
  `New-ItemProperty HKLM:\SOFTWARE\OpenSSH DefaultShell -Value "<folder>\agterm-sh.exe" -PropertyType String -Force`.
  `remotes.conf` records naming `agterm-ssh.exe` are still rewritten automatically.
- **Stop `agterm-server-win.exe` before installing** (#630). The server is now `agterm-server.exe`; end the old one in
  Task Manager, install, then delete it. A taskbar pin to `agterm-win.exe` has to be pinned again.

## Changes

- **A Windows host only through `agterm-sh.exe`** (#608). agterm-win no longer works out that a remote is Windows and
  never installs, starts or updates anything there: install agterm-server on the Windows host yourself and reach it
  with a `cmd` record running `agterm-sh.exe -c {cmd}`. `agtermctl server install` refuses a Windows host and says why.
- **Any ssh host by name** (#628). As in agterm, `window remote open`, `session new --remote`, `zmx tree|attach` and
  `server install|probe` take an ssh destination (`user@host`, a `~/.ssh/config` Host) with no `remotes.conf` record,
  and run it with Windows OpenSSH. A record is still how to pick another transport, and only recorded hosts' windows
  reopen at launch. `--line` and `--remote-line` are gone.
- **Upstream's executable names** (#630). The terminal is now `agterm.exe` and the server `agterm-server.exe`, without
  `-win`. The installer removes `agterm-win.exe` and points the Start menu entry at `agterm.exe`. **A taskbar pin to
  the old exe has to be pinned again.** `agterm-server install` registers the logon start with the new name but leaves
  `agterm-server-win.exe` alone: stop it in Task Manager before installing and delete it afterwards. Product, installer and package
  names stay `agterm-win`.
- **Asks before installing agterm-server** (#622). Where no agterm-server answers on a remote (none installed, no
  answer to `version`, or one that will not start), its window asks Install or Cancel instead of installing; Cancel
  leaves the window with Retry. A server of another version still follows `server updates`.
- **`remotes.conf` updated once** (#608, #630). A `cmd` record running `agterm-ssh.exe` now runs `agterm-sh.exe` from
  the same folder. A record running `cmd`, `powershell` or `pwsh` reached a Windows host through a transport that is
  gone, so it is commented out, not deleted. The original is kept as `remotes.conf.before-agterm-sh`, and the notice
  bar says what changed.
- **Windows paths as `/C:/…` in scripts' JSON** (#629). `tree`, the catalog and a page handed to another computer
  give a Windows folder as `/C:/Users/me`, the form `file:///C:/Users/me` uses, as a Mac or Linux path is given.
  Commands still take `C:\Users\me`.
- **agterm-win and agterm-server share one state folder** (#637, #699). agterm-server keeps its state in
  `%USERPROFILE%\.local\state\agterm-win`, so a plain `agtermctl` reaches whichever of the two runs. Only one runs at a
  time: agterm-win started while agterm-server serves says so and exits, and agterm-server does not start while
  agterm-win runs. **Upgrading a server ends its running sessions**; its old `state\agterm-server` folder stays on disk.
  To run both, start the server with `serve --state-dir DIR` and reach it with `agterm-sh.exe --state-dir DIR -c {cmd}`.
- **Claude questions wait for the phone only while nobody is at the PC** (#624). A question is held for the phone only
  while this PC and every Mac or PC attached to its sessions is away (Settings ▸ Phones ▸ Inactivity timer), whichever
  session is on screen, and held questions come back to their panes once one is in use again. Before, a question was
  held whenever its pane was out of view.

## New features

- **Pair Phone to Current Window** (#678). The File menu and the action palette pair a phone with the current
  window's computer: a remote window pairs it with its host over the window's own connection, with the digit check in
  the Add Phone sheet, and a local window opens Settings ▸ Phones' Add Phone sheet. `agtermctl phone pair --json`
  drives pairing from a program, one JSON event per line.
- **The sidebar looks like the Mac's** (#687). An info line draws its markdown (bold, italic, `code`, dim and colored
  runs) as a caption under the session's name, and names and info lines draw emoji in color (#651, #652, #653). The
  footer is one strip with the Mac's buttons, the sidebar toggle draws the sidebar symbol, and folding uses the Mac's
  chevrons.
- **Drag several sessions at once** (#662, #675). Ctrl+click and Shift+click mark several sessions in the sidebar
  (Esc clears the marks), and dragging one of them moves them all: onto a session to make them its companions, or
  between rows or onto a workspace to move them, companions becoming top-level sessions again.
- **`agtermctl remote list`** (#660, #668). Lists `remotes.conf`'s records by name, in file order, and marks an ssh
  record that reaches this PC's own sshd as `self`.
- **Running commands saved every 5 minutes** (#659, #667). agterm-win and agterm-server record each pane's running
  command every 5 minutes as well as at quit, so a crash or a power loss restarts what was running.
- **Phones show more of the PC** (#663, #669). The iPhone shows a session's status with its shape, color and
  blinking, lists sessions in the sidebar's order, and shows page sessions.
- **Rename an attached session on its origin** (#623). Renaming a session attached from another host, from the
  sidebar or with `agtermctl session rename`, renames it on that host, and the row takes the host's name once it
  confirms. A refusal shows in a HUD over the row or a notification; a host without this keeps the name here only.
- **Pair a phone through another ssh server** (#625). Settings ▸ Phones ▸ Non-standard ssh server picks another
  `sshd.exe`, the config it runs with and its port, and Add Phone pairs through it; a choice that cannot work says why.
  `agtermctl phone pair --sshd` and `--sshd-config` take a Windows path.
- **Pages on the phone from a Windows host** (#626). A phone that leads a pane of this PC shows the pages the pane
  shows, a `localhost` page included, through a forward to 127.0.0.1 only that the phone's `authorized_keys` line
  now allows.
- **The dashboard follows the flagged view and the workspace filter** (#692, #693). The MRU dashboard and
  `agtermctl dashboard --mru` draw only from sessions in scope, so a cell never selects a session the filter hides, and
  an empty scope answers "no recent sessions". With nothing to show, the title-bar Dashboard button and Navigate ▸
  Dashboard are disabled; while the grid is open they stay enabled, so the shortcut closes it.
- **More from scripts** (#627). `session close --expect-companions` closes a session only when its companions are the
  ones named, as on a Mac. An `open` rule gets the clicked line in `$AGT_LINE`. `session new --remote --no-select`
  attaches the new session without selecting it.

## Fixes

- **New Session no longer freezes the window** (#673). A session's program starts in the background, and a HUD over
  the new session counts the seconds until it runs (an antivirus scan, a slow shell); a restored session shows one only
  when its start takes more than a moment. Keys typed meanwhile reach the program once it starts.
- **Phone pairing says why sshd refused** (#661, #666). When sshd cannot read the account's settings, pairing shows
  sshd's own reason instead of a bare failure.
- **Linux agterm-server panes know their lead** (#649, #689). A pane on a Linux agterm-server now learns whether it
  leads its session, so the cover and the takeover key work there as they do on a Mac or Windows host. agterm-server on
  Linux and Windows now ships the same zmx, zmx-win 1.0.1.6.
- **`session close` closes every `--target`** (#683, #684). A repeated `--target` closes all the sessions named, or
  none when one is unknown, as one group under one undo. `session restart` on a local pane takes `--pane`, `--pane-id`
  and `--command` as on a server row, and with no command runs the pane's program again.
- **The dashboard leaves page sessions out** (#664, #665). The grid's pull of the nine most recent sessions skips
  pages, which have no terminal to show.
- **Attached sessions named after their origin folder** (#694). A session attached from another host with no name of
  its own was named after this PC's home folder; it now takes the host's folder, and one an earlier build saved takes
  it once its stream starts. A fish shell's `kitty-shell-cwd://` folder report (OSC 7) is now read as a folder instead
  of showing the raw URI.
- **Live shells survive a broken `settings.json`** (#627). An unreadable `settings.json`, or one naming an unknown
  restore mode, no longer ends every Live session at launch.
- **Host pickers leave this PC out** (#627). The File menu's host pickers drop the `remotes.conf` records that
  `agtermctl remote list` marks `self`.
- **A clipped info line shows its full text** (#707). Hovering a sidebar info line cut short with an ellipsis shows
  the whole line in a tooltip.
- **`agtermctl remote list` with a server window in front** (#713, #715). It no longer refuses with "remote.list takes
  no target or --window".
- **`server probe` and `server install` on any `remotes.conf` record** (#714, #715). A record whose command carries
  `{tty}` or `{cmd}` no longer fails with "could not read …'s system and architecture".

## From agterm 0.46.1 and later

agterm-win now follows agterm 0.47.0 (2026-12-15) and #1243 after it. The ports above bring agterm #1196, #1197,
#1204, #1215, #1238, #1240 and #1243 to Windows.

- **Teleport a session.** The teleport-session recipe, built on `agtermctl remote list`, moves a session's work to
  another host (#1231).
- **Cookbook.** annotate-document draws a refused question's frame on the card's edge.

## Store

What's new since 0.46.3

New
- Pair a phone with the current window's computer from the File menu.
- The sidebar looks like the Mac's: styled info lines, color emoji, the Mac's footer and chevrons.
- Drag several marked sessions at once to nest or move them.
- Running commands are saved every 5 minutes, so a crash restarts them.
- The app's executable is now agterm.exe, the name agterm uses everywhere else.
- Rename a session attached from another computer on that computer.
- The dashboard follows the flagged view and the workspace filter.
- Pair a phone through another ssh server, and see the PC's pages on the phone.

Fixes
- New Session no longer freezes the window while the program starts.
- Phone pairing shows why the PC's ssh server refused.
- Panes of a Linux agterm-server show who leads them.
- Attached sessions are named after their host's folder.
- Live sessions survive a broken settings file.
- A cut-off info line in the sidebar shows its full text on hover.
