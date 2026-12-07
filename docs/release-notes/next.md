## New features

- **Custom commands** (#369). `command` lines in keymap.conf now run on Windows: from their shortcut, Navigate ▸
  Custom Commands (Ctrl+Shift+O), the command palette, a title-bar Custom Commands button (hidden by default in
  Settings ▸ Interface) or `agtermctl keymap run`. A command starts in the session's folder with its context, and a
  failure shows a banner.
- **Recent-session switcher** (#388). Hold Ctrl and press Tab or Shift+Tab to cycle through the window's recent
  sessions; release Ctrl to switch, Esc to cancel. A title-bar button lists the other recent sessions; Settings ▸
  Interface can hide it.
- **Remote sessions from the File menu** (#389, #417, #381). File ▸ New Remote Session…, Open Remote Window… and
  Attach Remote… (Ctrl+Shift+R) pick a remote from remote.properties; an attached remote session sits in the sidebar
  like a local one. Closing a server session or deleting a server workspace asks Detach, Terminate or Cancel, and
  File ▸ Detached Sessions… brings it back.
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
- **Clear Status** (#376). File ▸ Clear Status, the command palette, a session's menu and the `clear_status` keymap
  action clear the selected session's agent status, server sessions included.
- **Grok Build and Cursor** (#415, #420). Installs the agent skill and status hooks for Grok Build and Cursor where
  they are present, also on agterm-server hosts; `agtermctl agent kit` prints the skill, hook contract and rules for
  an agent to read.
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
- **Remote windows from a server window** (#392). `agtermctl window remote open` no longer refuses another remote
  while a server window is in front.

## Changes

- **AGTERM_STATE_DIR** (#358). agterm-win reads its state directory from `AGTERM_STATE_DIR`, as agterm on macOS
  does; `AGTERM_WIN_STATE_DIR` is gone.

## Infrastructure

- The cookbook gains `container-remote-host`, a Linux container with agterm-server to try remotes with (#391).
- New integration cases cover a covered window's rendering, quick sidebar churn, server pages and the server-panes
  HUD (#425, #434, #436, #432); intermediate agterm-server builds are numbered after the last release (#346); the
  server installer waits as upstream does (#430).
- The Azure test machine runs heavy jobs one at a time and starts Docker before the gate (#361, #348); a known CI
  flake is recorded (#307); the 0.45.5 Store entry covers everything since 0.45.1 (#330).

## Store

What's new since 0.45.1

New
- Custom commands from keymap.conf, with a menu, palette rows and a title-bar button.
- Ctrl+Tab switcher for recent sessions.
- Remote sessions from the File menu; detach and reattach server sessions.
- A Mac running agterm can attach to this PC's sessions.
- agterm-server runs on a Windows PC as well as in WSL and Linux.
- Update checks for every install channel; About shows how agterm-win was installed.
- Redrawn Settings, Nordic themes, a full light theme, Mica on Windows 11 and High Contrast support.
- Dialog style: classic cards or drawn over the terminal.
- Launch banner while saved sessions return.
- Page overlays with a title strip, on local and WSL server sessions.
- Close a window without quitting; Ctrl+Shift+Q quits.
- Switch between open windows from Navigate and the palette.
- Clear Status, and agent status for Grok Build and Cursor.
- More scripting with agtermctl.

Fixes
- Scripts get answers while a dialog is open.
- The daily update check repeats.
- A smoother sidebar with no flicker or lost clicks.
- Dialog buttons and Settings' section list work again.
- New overlays take the keyboard; HTML pages load their files.
- agtermctl works inside WSL server sessions.
