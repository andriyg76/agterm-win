# agterm-server: a page opened from Windows on a server session is shown here

Issue: #228. `agtermctl session overlay open --html FILE --target <server session>` answered
`pages are not supported on catalog sessions` (`NativeOverlay.serverRefusal`, Stage D0).

## Upstream behavior

The issue proposed forwarding the open to the server. macOS does not do that:
`RemoteOperation.structuralCommands` has no `sessionOverlayOpen`, so `remoteRoute` leaves it on the viewer, and
`ControlServer+SessionActions.openHtmlOverlay` gets `.local` from `openRemotePage` (no presenter subscribes there)
and mounts the page in the remote window's store. The page comes from the viewer's disk and the server never sees it.
A page opened on the server itself is the D1 replica path, unchanged.

## Decision: A, show it here

- The path is the caller's: a Windows path, which an ssh or docker server cannot read. Forwarding (B) needs path
  mapping that works for WSL only, a round trip, and moves `result --page` to the server.
- Same rule as macOS, so scripts behave the same on either viewer.

## Done

- `NativeControl+Overlay`: the server-session refusal is gone; a disconnected server still answers
  `no agterm-server is connected for this session`.
- `NativeShell.openPageOverlay` sends a server session to `openServerPageOverlay`, which records the page in the
  server's `remote.store` (so `tree` reports it under `htmlOverlays`) and keeps its frame in `serverPageOverlays`
  with no `replicaOf`. Frame setup and loading are shared with local pages (`viewerPageFrame`, `loadViewerPage`).
- Close, resize and hide act on the remote store for such a slot instead of answering an origin. Load state reaches
  the store for both kinds; only a replica reports `pageState` back.
- A row removed or ended (`onPresentationStopped`) closes it with the replicas.
- Reload (#321's `reloadPage`) sends only a replica to its origin; this page reloads from Windows' files with the server
  window's store, as a local page does with the local store (`loadPageSource(_:_:store:)`).

## Verify

- `overlay-server-html` (WSL gate, `AGTERM_WIN_GATE_WSL`): open from a Windows path, `loaded` in `tree`,
  `overlay text` refused, `overlay reload` answers ok, hide/show read back as `htmlOverlays[0].hidden`, resize reads back `overlaySizePercent`,
  close clears it.
- Not built in the session that wrote it (no Windows toolchain): build and run the gate on a Windows box.
