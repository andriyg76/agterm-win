# agterm-server restore after a lost daemon (#577)

Goal: a host restart ends every zmx daemon; the server brings each pane back as a Mac in Live mode would.

- Capture: `PaneObserver` reads each live pane's foreground (`ProcReplay.observation`) every 10 s of listings into
  `Session.foregroundCommand`/`splitForegroundCommand`, saving on a change; `AgtermServer.stop` captures once more.
  The snapshot already carries both fields; `ServerRestore.adoptCaptures` keeps them across server restarts.
- Replay: the start's first listing (`replayingLost`) starts each lost, not exited, pane with
  `CommandRestore.restorePlan`'s choice (pin `.returning`, capture `.replay`, creation `.command`), filtered by
  `restore-denylist.conf` and `shouldRestore`. A loss later still ends the session; an ended session's
  `session restart` without `--command` uses the same choice.
- Commands: `session.restore`, `restore.capture`, `restore.clear` served (`ServerActions+Restore`).
- Viewers: `RemoteCatalogActions.restore` forwards a server window's row; attached-row forwards drop the headless refusal.
- Tests: `ServerRestoreTests` (precedence, capture, replay, denylist, commands, a full stop/start).
