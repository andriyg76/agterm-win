---
worth: yes
where: agterm-windows/Sources/agterm/RemoteHost.swift, NativeShell+AttachedRespawn.swift, NativeShell+PaneLead.swift
added: 2026-12-29
---
# agterm-win: a pane attached from a Mac does not wait for its daemon

Upstream 0.50 (c47bcddac, 5d5c2aa9f) makes a viewer wait for a pane its origin lists but has not started yet: the
attach waits on the origin for the daemon's socket with no limit, a panel says after 2 s that the pane waits for its
host to start it, and a removal there closes it. It never waits for an agterm-server origin (a headless host keeps a
lost pane in its layout and never starts it again), so a Linux server is unaffected on every platform.

What Windows shows today, for a session attached from a Mac whose new pane (a split, a restart, a relaunch) is not
running yet: the pane attaches at once without the wait. `zmx attach`'s create-only guard prints
`agterm: remote session is gone` and exits 1. `AttachGoneRetry` attaches again while the origin still lists the pane,
after 250 ms, 0.5, 1, 2, 3 and 3 s, so a pane the origin starts within about 12 s comes up after a few lines of that
message. A pane that takes longer ends: a split closes, a primary pane stays on its exit screen with the message. No
panel says the pane is waiting, and input to it is not refused while it retries. Upstream's other risk applies too:
an attach that lands first can create the daemon with the guard, which the origin's own new pane may join and exit.

Missing:

- `RemoteHost.attachCommandLine` passing `awaitsDaemon` for a pane the origin lists
  (`RemotePresentationState.originMayStart`), only for a Mac origin: the wait is a POSIX `until` loop, which an
  agterm-win origin's `agterm-sh` does not run;
- the OSC 2 notices (`RemoteLinkNotice`, `waiting` and `started`) read from the pane's title into
  `ZmxLeadBook.setAwaitsDaemon`; agterm-win reads none of them today, `lost` included;
- the cover ("waiting for its host to start it") through `leadCover`, the `disconnectedRefusal` line for it, and the
  tree's `attachWaiting`, which the core already projects;
- the origin-lost check: an origin relaunched without the session is asked for it, so the wait ends.

Estimate: two to three days with a Mac origin to test against; none is on the build machines today.
