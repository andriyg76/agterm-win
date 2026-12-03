# agterm-server: a terminal ask with --pane-id is never shown

Issue: #278. Found while recording the two-Claude-sessions screencast on agterm-server (WSL).

## Cause

The server side is fine. `ServerActions.openAsk` resolves `--pane-id` with `Session.panePlacement` and hands the viewer
a `PresentationAsk` whose `pane` is `.identity(<server pane id>)`. Without `--pane-id` the same ask goes out with
`pane == nil`, which is the only form Windows accepts.

The Windows viewer turns the ask down before it reaches the store:

```swift
// agterm-windows/Sources/agterm-win/NativeShell.swift, showReplicaAsk(on:sessionID:ask:)
guard ask.pane == nil else { return false }
```

The viewer returns false, so the server keeps the ask unpresented until its deadline, and the CLI then gets
`{"result":"cancelled"}`. Neither side ever shows a dialog.

`agtermCore` already does the mapping that guard skips: `AppStore.presentReplicaAsk` maps the server pane id to the
viewer's pane through `binding.localPane(forRemote:)` and refuses a pane the viewer does not render. That is the
path macOS uses.

## Fix

1. `NativeShell.showReplicaAsk`: drop the `ask.pane == nil` guard and let `presentReplicaAsk` decide.
2. `NativeShell+Interactions.anchorRect(_:)` returns nil for a server session (`local(session.id)` is nil), so a pane
   ask would cover the whole session. Give it a server branch that splits `sessionArea` with the server split layout,
   the `PaneLayout(area:split: serverSplit, ...)` that `NativeShell+ServerPanes.swift` already builds.
3. Check `cancelUnanchoredWindowAsk` and `syncAskPanels` against a server pane ask: `askTargetPane` and
   `rendersPane` read the replica session, so they should hold. Confirm that with the case below.
4. While a server pane ask is up, focus follows `paneFocusedUnderAsk` (`NativeShell+Panes.swift:249`). Check
   that it reaches the server pane terminals (`remoteTerminal` / `remoteSplitTerminal`), not only local ones.

## Tests

- Integration (the server gate, `docs/remote-linux-gate.md`): run an ask with `--pane-id "$AGTERM_PANE_ID"` in a
  selected server session. Check that it is shown, `tree` reports the `ask`, and an answer returns its id. Repeat on
  the split pane of a split session, and check the panel covers only that pane.
- A pane ask on a server pane that is not rendered (split closed) stays pending and appears once the pane shows. The
  `holds` case of `presentReplicaAsk`.

## Open question

- Should a viewer that cannot show an ask say so to the server, so the CLI fails at once instead of waiting until
  its deadline? Upstream holds it on purpose, and once this fix lands nothing forces the wait, so the plan leaves that
  behaviour as it is.

## Done

- `showReplicaAsk` no longer refuses a pane ask; `presentReplicaAsk` maps and checks the pane.
- `anchorRect` splits the session area with the server session's own split (`serverSplit(of:)`).
- A click into a server pane the ask covers hands focus back to the ask (`serverPaneFocused`), as on a local pane.

Verify: `docker-remote` integration case, "pane ask shown".
