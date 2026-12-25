## New features

- **ssh:// links open in agterm** (#909). An `ssh://user@host:port` link, Ctrl+clicked in a pane or clicked anywhere in
  Windows once Settings ▸ System ▸ Open ssh:// links in agterm (or the installer's task) is on, opens a new session
  running ssh to that host. Settings ▸ System picks where ssh runs: Windows' OpenSSH, a WSL distribution, a remote of
  `remotes.conf` or a Docker container. A PC without the OpenSSH Client is offered its install, and a link offers to
  turn on Windows' SSH agent and keep or create a key, so later logins do not ask. A new guide page,
  agterm-win.gushuley.com/ssh, covers installing OpenSSH, keys and which SSH agent to use.
