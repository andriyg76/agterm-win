# agterm-server: session type/text reach every server session, not only the selected one

Issue: #277. Found while recording the two-Claude-sessions screencast on agterm-server (WSL).

## Cause

`NativeShell.terminal(of:pane:)` (`agterm-windows/Sources/agterm-win/NativeShell.swift`) answers a server session
only while it is the one on screen:

```swift
guard running == id else { return nil }
```

A server window keeps one set of terminals (`remoteTerminal`, `remoteSplitTerminal`, `remoteScratchTerminal`)
attached to the selected session. Every other server session has nothing on this machine to type into or read.
`NativeControl` then answers `session not realized`.
On macOS a remote window mounts a surface for every session (the deck), so the gap is specific to Windows.

## Options

- **A: send the command to the server.** agterm-server already serves `.sessionType` and `.sessionText`
  for any of its sessions (`ServerCommandPolicy.served`, `ServerActions.typeSession`/`readSessionText`). They write
  to and read the pane's zmx daemon directly, so they work whatever this machine shows.
  The viewer reaches the server with `RemoteCatalogActions.request(_ words:)`, the command channel that already
  carries non-structural commands.
  Cost: one new forwarding path, and a round trip to WSL/ssh per call. The pane's own terminal, attached to the
  same daemon, shows the typed text as usual.
- **B, chosen: keep a terminal per server session, as the macOS deck does.** Every server session would hold a live
  ConPTY with a zmx attach. That is N attach processes per window instead of 1, and it is the whole server-pane
  layer (`NativeShell+ServerPanes.swift`) rebuilt. It is far larger than the bug.

Decision: B, so a server session out of view behaves as a local one does (OSC notifications, titles, type and text),
not only for the two commands.

## Done (option B)

- `NativeShell+ServerPanes.swift`: `ServerDeckEntry` holds one server session's primary, split and scratch terminals,
  their attach state and the primary's last launch. `serverDeck` keeps one per server row in the window, and
  `syncServerPanes` makes, attaches and tears them down as rows come and go. `idleDeck` shows while no server
  session is in view.
- `remoteTerminal`, `remoteSplitTerminal`, `remoteScratchTerminal`, `serverSplit` and `serverOnScreen` now read the
  running session's entry, so the layout, zoom, HUD and focus code is unchanged.
- `terminal(of:pane:)` answers any server session from its entry.
- Entries out of view are laid out at the session area, hidden, so their grids match what they show when selected.
- A terminal's callbacks capture its own session: OSC notifications and program titles of a session out of view
  reach its sidebar entry, as on a Mac.
- Cost: one ConPTY and one attach process per server pane in the window, as a Mac's deck holds one surface per pane.

Verify: `docker-remote` integration case, "typed and read back out of view".
