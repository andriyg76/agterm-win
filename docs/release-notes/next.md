## New features

- **Custom commands** (#369). `command` lines in keymap.conf now run on Windows: from their shortcut, Navigate ▸
  Custom Commands (Ctrl+Shift+O), the command palette, a title-bar Custom Commands button (hidden by default in
  Settings ▸ Interface) or `agtermctl keymap run`. A command starts in the session's folder with its context, and a
  failure shows a banner.
- **Recent-session switcher** (#388). Hold Ctrl and press Tab or Shift+Tab to cycle through the window's recent
  sessions; release Ctrl to switch, Esc to cancel. A title-bar button lists the other recent sessions; Settings ▸
  Interface can hide it.
- **Remote sessions from the File menu** (#389, #417, #381, #437, #474). File ▸ New Remote Session…, Open Remote
  Window… and Attach Remote… (Ctrl+Shift+R) pick a remote from remote.properties; an attached remote session sits in
  the sidebar like a local one and shows the remote's status, HUD and asks; splitting, duplicating or closing it
  acts on the remote. Closing a server session or deleting a server workspace asks Detach, Terminate or Cancel, and
  File ▸ Detached Sessions… brings it back.
- **Window name and tint** (#465). The title bar shows a window's own name beside the app icon (Settings ▸ Interface
  ▸ Window name), and the taskbar leads with it. `agtermctl window tint` colors it with a dot or a capsule, as
  session and workspace tints do.
- **Default folder per workspace** (#477). A workspace, or a window for its top-level sessions, can name the folder
  its new sessions start in, ahead of Settings ▸ General; `agtermctl workspace default-dir` sets or clears it.
- **A Mac can attach to this PC** (#349, #356, #364, #368, #379, #383). agterm on a Mac attaches to agterm-win's
  Live sessions over ssh, mirrors their status, notifications and HUD, and shows their asks, picks and pages; a key
  or a click on the PC takes the session back. The site's Remote sessions guide describes setting up a Windows PC
  for this.
- **agterm-server on Windows hosts** (#371, #382, #384, #416). agterm-server now also runs on a Windows PC:
  `agtermctl server install` checks the host first and installs the Linux or the Windows server, which starts at
  logon. Its sessions run PowerShell, Command Prompt, Git Bash or WSL, and `session new --profile NAME` starts a
  launch profile on agterm-win and on a Windows server alike.
- **Server version updates** (#343, #438). Settings ▸ General chooses what happens when a remote runs another
  agterm-server version: ask (the default), always replace, or update only an older one. `agtermctl server install
  --if-different` sets it per install, and a failed upgrade now says so.
- **About shows the install channel** (#351, #353). About names how agterm-win was installed and links that
  channel's page (Microsoft Store, winget, Chocolatey or the GitHub release); while an update is waiting it offers
  Update to <version>….
- **App icon color** (#455, #459). Settings ▸ Interface ▸ App Icon picks the icon's color: indigo (the new default),
  emerald, the original blue, or one of six Linux distribution colors; the installer and `agtermctl app icon` set it
  too.
- **Pages follow the terminal theme** (#450). Markdown, text and HTML pages take the terminal theme's colors and
  light or dark scheme, and change with it.
- **Clear Status** (#376). File ▸ Clear Status, the command palette, a session's menu and the `clear_status` keymap
  action clear the selected session's agent status, server sessions included.
- **Grok Build and Cursor** (#415, #420, #462). Installs the agent skill and status hooks for Grok Build and Cursor
  where they are present, also on agterm-server hosts; Cursor sessions are named from their prompt and show the
  agent's thoughts on the info line; `agtermctl agent kit` prints the skill, hook contract and rules for an agent to
  read.
- **More of the control API on Windows** (#365, #367, #370, #372, #373, #374). `agtermctl` now drives copy,
  select-all, paste and search in a session, window resize, move, zoom and minimize, session background watermarks,
  page sessions and page companions, a page's submitted result (`overlay open --block`), and `browser clear`. Pages
  opened without `--persistent` keep no cookies.
- **Status on server sessions** (#423). `agtermctl session status` on an agterm-server session sets it on the
  server, so it stays.
- **Quit and Settings from anywhere** (#385). Ctrl+Shift+Q quits and Ctrl+, opens Settings while the sidebar or the
  dashboard has the keyboard, not only from a terminal.

## Fixes

- **agterm keeps answering while a dialog is open** (#362). `agtermctl` used to hang while a dialog such as About or
  the update question was open.
- **The daily update check repeats** (#377). A running agterm-win checked for updates only once.
- **A new overlay takes the keyboard** (#421). An overlay opened while the sidebar had focus left typing in the
  shell under it.
- **HTML pages load their own files** (#429). An HTML file page loads the files beside it, also from an
  agterm-server session.
- **agtermctl in a server session** (#329). Every agtermctl command run inside an agterm-server session acts on that
  session instead of failing with `no such session: active`.
- **One server check at a time** (#449). Reopening, Retry or Restart WSL no longer start a second agterm-server
  check or install for the same remote, and a Windows server removes the files an upgrade set aside.
- **Remote windows from a server window** (#392). `agtermctl window remote open` no longer refuses another remote
  while a server window is in front.

## Changes

- **`session type` goes to the primary pane** (#468). Without `--pane`, `agtermctl session type` types into a split
  session's primary pane, as the control API says, instead of the focused one.
- **AGTERM_STATE_DIR** (#358). agterm-win reads its state directory from `AGTERM_STATE_DIR`, as agterm on macOS
  does; `AGTERM_WIN_STATE_DIR` is gone.

## Infrastructure

- The cookbook gains `container-remote-host`, a Linux container with agterm-server to try remotes with (#391).
- New integration cases cover a covered window's rendering, quick sidebar churn, server pages and the server-panes
  HUD (#425, #434, #436, #432); intermediate agterm-server builds are numbered after the last release (#346); the
  server installer waits as upstream does (#430).
- Integration cases cover Live sessions (reattach, reap, undo close, clipboard), the server window's sidebar after
  server-side churn, and server panes, detach, pickers, overlays and status against a local Windows server and the
  Linux one (#463, #445, #466, #473, #475), and agterm-win against a headless agterm-linux host (#457); Live test
  cases stop their sessions' daemons again (#472); one shared rule decides which pages take the theme (#469).
- The Azure test machine runs heavy jobs one at a time and starts Docker before the gate (#361, #348); a known CI
  flake is recorded (#307); clones on the test machine live under the user's src folder (#478); the 0.45.5 Store
  entry covers everything since 0.45.1 (#330).

## Store

What's new since 0.45.5

New
- Custom commands from keymap.conf, with a menu, palette rows and a title-bar button.
- Ctrl+Tab switcher for recent sessions.
- Name and tint windows; the title bar shows the window's name.
- A default folder for each workspace's new sessions.
- New Remote Session, Open Remote Window and Attach Remote in the File menu; detach and reattach server sessions.
- A Mac running agterm can attach to this PC's sessions.
- agterm-server can run on a Windows PC as well as in WSL and Linux.
- Choose how a remote's agterm-server is updated.
- About shows how agterm-win was installed.
- Choose the app icon's color.
- Pages follow the terminal theme.
- Clear Status for a session.
- Agent status for Grok Build and Cursor.
- More scripting with agtermctl: clipboard, search, window size and position, backgrounds and pages.

Fixes
- agterm no longer stops answering scripts while a dialog is open.
- The daily update check repeats while agterm-win runs.
- A new overlay takes the keyboard.
- HTML pages load the files beside them.
- Quit and Settings shortcuts work from the sidebar.
