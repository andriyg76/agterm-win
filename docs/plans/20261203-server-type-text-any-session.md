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

- **A, recommended: send the command to the server.** agterm-server already serves `.sessionType` and `.sessionText`
  for any of its sessions (`ServerCommandPolicy.served`, `ServerActions.typeSession`/`readSessionText`). They write
  to and read the pane's zmx daemon directly, so they work whatever this machine shows.
  The viewer reaches the server with `RemoteCatalogActions.request(_ words:)`, the command channel that already
  carries non-structural commands.
  Cost: one new forwarding path, and a round trip to WSL/ssh per call. The pane's own terminal, attached to the
  same daemon, shows the typed text as usual.
- **B: keep a terminal per server session, as the macOS deck does.** Every server session would hold a live
  ConPTY with a zmx attach. That is N attach processes per window instead of 1, and it is the whole server-pane
  layer (`NativeShell+ServerPanes.swift`) rebuilt. It is far larger than the bug.

Option A needs no change to how panes are shown.

## Fix (option A)

1. `NativeControl`, `.sessionType` / `.sessionText`: when the target resolves to a server session, forward the
   request to that session's server instead of calling `host.type`/`host.screen`. This applies to every server
   session, the selected one included, so the answer never depends on what is on screen.
   The text argument goes through as given; `--pane`, `--pane-id`, `--all` and `--lines` go too.
   `AGTERM_PANE_ID` inside a server pane is already the server's own id.
2. Add a `type(...)`/`text(...)` pair to `RemoteWindow` (beside `perform`) that builds the agtermctl words, calls
   `request`, and returns the server's `ControlResponse`. Map `no connection` and `did not answer` to the errors
   the structural path already uses.
3. Keep the local path for local sessions unchanged.

## Parity to confirm before coding

- Default pane when neither `--pane` nor `--pane-id` is given: the server types into `left`. The Windows local path
  types into the session's on-screen (focused) pane. Check upstream's `ControlServer+SessionActions` default and
  match whichever upstream does, on both paths.
- `session text` reads: the server reads the daemon grid (`zmx screen`), the local path reads the ConPTY screen.
  Wrapping and trailing blank lines may differ. Compare both on the same pane once.

## Tests

- `agterm-windows/tests/integration` (server gate): open two server sessions. With the second one selected, run
  `session type --target <first>` and then `session text --target <first>`, and check the text comes back. Then
  select the first session and check its terminal shows what was typed.
- `AgtermWinKitTests`: `NativeControl` sends type/text for a server session to the server, and runs them locally
  for a local session.
