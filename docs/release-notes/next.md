## New features

- **agterm as Windows' default terminal** (#908). With Settings ▸ System ▸ Open console programs in agterm, or the
  installer's task, a console program started outside a terminal (a `.bat`, `cmd` from Run, a tool opening a console)
  opens as a new session in agterm instead of a console window. agterm takes the console through Windows Terminal's
  OpenConsole.exe and its handoff proxy, now shipped beside agterm.exe; turning it off gives the choice back.
- **ssh:// links open in agterm** (#909). An `ssh://user@host:port` link, Ctrl+clicked in a pane or clicked anywhere in
  Windows once Settings ▸ System ▸ Open ssh:// links in agterm (or the installer's task) is on, opens a new session
  running ssh to that host. Settings ▸ System picks where ssh runs: Windows' OpenSSH, a WSL distribution, a remote of
  `remotes.conf` or a Docker container. A PC without the OpenSSH Client is offered its install, and a link offers to
  turn on Windows' SSH agent and keep or create a key, so later logins do not ask. A new guide page,
  agterm-win.gushuley.com/ssh, covers installing OpenSSH, keys and which SSH agent to use.
- **Onboarding offers the default terminal and ssh:// links** (#908, #909). A new screen, shown once to every profile,
  new or updating, offers agterm as Windows' default terminal and as the app for ssh:// links, with nothing ticked in
  advance and the same registrations as Settings ▸ System, where either is undone. Not now changes nothing. On
  Windows 10 the screen says that the default terminal needs Windows 11.

## Fixes

- **A file dropped on a HUD reaches the pane under it** (upstream 9da171275). A HUD lets clicks through to the pane, but
  a file dragged from Explorer onto it was lost; it now goes to the pane, as on a Mac.

## Infrastructure

- **Every build carries its own agterm-server** (#903). A build between releases installs the agterm-server built from
  its own commit, versioned `<line>.0-agw.g<commit>`, instead of the last release's; no intermediate server releases are
  published any more.

## Store

What's new since 0.49.2

New
- agterm can be Windows' default terminal: console programs started outside a terminal open as agterm sessions.
- ssh:// links open in agterm, through Windows' OpenSSH, WSL, a saved remote or a Docker container.
