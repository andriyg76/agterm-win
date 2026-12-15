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
- **`agterm-ssh.exe` is now `agterm-sh.exe`** (#630). sshd's DefaultShell and `remotes.conf` records run it as
  `agterm-sh.exe -c {cmd}`. `agterm-ssh.exe` still ships as the same program, so an existing DefaultShell keeps
  working. While DefaultShell names the old program, the notice bar shows the administrator PowerShell line that
  repoints it; a later release removes the old name.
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
- **agterm-win and agterm-server share one state folder** (#637). agterm-server keeps its state in
  `%USERPROFILE%\.local\state\agterm-win`, so a plain `agtermctl` reaches whichever of the two runs. Only one runs at a
  time: agterm-win started while agterm-server serves says so and exits, and agterm-server does not start while
  agterm-win runs. **Upgrading a server ends its running sessions**; its old `state\agterm-server` folder stays on disk.
  To run both, start the server with `serve --state-dir DIR` and reach it with `agterm-sh.exe --state-dir DIR -c {cmd}`.

## Fixes

- **Open Remote Window shows what it waits for** (#588). Asking a remote for its windows shows a HUD over the
  selected session and gives up after 15 s, opening the server's window with its notice instead of nothing. While
  that window connects its notice offers Stop, and after 30 s it asks whether to keep waiting.
- **New Session no longer freezes the window** (#673). A session's program starts in the background, and a HUD over the new
  session counts the seconds until it runs (an antivirus scan, a slow shell); a restored session shows one only when its
  start takes more than a moment. Keys typed meanwhile reach the program once it starts.
- **Typed characters with no key on the layout** (#591). zmx-win 1.0.1.5 keeps characters such as ⌘ or an emoji that
  `agtermctl session type` sends to a Live pane; 1.0.1.4 dropped them.
- **Linux agterm-server panes know their lead** (#649). A pane on a Linux agterm-server now learns whether it leads its
  session, so the cover and the takeover key work there as they do on a Mac or Windows host. agterm-server on Linux and
  Windows now ships the same zmx, zmx-win 1.0.1.6.
- **Saves no longer lost to a held file** (#590). A settings or state file Windows briefly refuses to replace is
  retried instead of losing the save.

## From agterm 0.46.1

- **Back and Forward through the sessions you visited.** The Navigate menu and the action palette step a window's
  history, `agtermctl session go --to back|forward` does it from a script, and `agtermctl tree --json` reports
  `canGoBack` and `canGoForward`.
- **Phone alerts wait while you use the PC.** A waiting session alerts the phone only once this PC and every Mac
  attached to its sessions is away: locked, display asleep, or idle for Settings ▸ Phones ▸ Inactivity timer (off by
  default).
- **Shortcuts work over a page that failed to load.** A page whose file was gone or whose browser process ended no
  longer swallows the palette and keymap chords; Esc and Ctrl+. close it.
- **A page's links that open a new window ask first**, and the `annotate-document` recipe opens a web link on
  Ctrl-click.

## Store

What's new

- Back and Forward through the sessions you visited, in the Navigate menu and the action palette.
- Phone alerts wait while you use the PC, with an optional inactivity timer in Settings ▸ Phones.
- Open Remote Window shows what it is waiting for and lets you stop it.
- Shortcuts keep working over a page that failed to load.
- The app's executable is now agterm.exe, the name agterm uses everywhere else.
