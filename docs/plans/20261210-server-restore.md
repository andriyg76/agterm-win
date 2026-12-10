# agterm-server restore after a lost daemon (#577)

Goal: a host restart ends every zmx daemon; the server brings each pane back as a Mac in Live mode would.

- Capture: `PaneObserver` reads each live pane's foreground (`ProcReplay.observation`) every 10 s of listings into
  `Session.foregroundCommand`/`splitForegroundCommand`, saving on a change; `AgtermServer.stop` captures once more.
  The snapshot already carries both fields; `ServerRestore.adoptCaptures` keeps them across server restarts.
- Replay: never automatic. A lost daemon ends the session, which keeps its context; `session restart` without
  `--command` starts every pane with `CommandRestore.restorePlan`'s choice (pin `.returning`, capture `.replay`,
  creation `.command`), filtered by `restore-denylist.conf` and `shouldRestore`.
- Commands: `session.restore`, `restore.capture`, `restore.clear` served (`ServerActions+Restore`).
- Viewers: `RemoteCatalogActions.restore` forwards a server window's row; attached-row forwards drop the headless refusal.
- Tests: `ServerRestoreTests` (precedence, capture, ended context, restart replay, denylist, commands, stop/start).
- Read-back: none, as for local sessions, whose captured slots `tree` deliberately does not expose.
- Shutdown: an exit record older than the host's boot (`btime`) counts as a lost pane, so the session ends instead of
  closing; Windows keeps reading every record as an exit. Known gap: a server still running while the host shuts
  down can settle a shell's exit record before its own SIGTERM and close that session.
