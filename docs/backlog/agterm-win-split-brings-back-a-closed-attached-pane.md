---
worth: yes
where: agterm-windows/Sources/AgtermWinKit/NativeControl+AttachedForward.swift, agtermCore AppStore+RemoteLayout
added: 2026-12-29
---
# agterm-win: Ctrl+D does not bring back a pane of an attached split closed here

Upstream 0.50 (4477a5962): after one pane of a split attached from another Mac closes on the viewer only, Command-D
or `session split` asks the origin to show the split, and once it has, attaches the missing pane again under a new
mapping; the origin's status moves back to it. A layout, a reconnect, a failed request or one older than 10 s brings
nothing back, and a row with no connection refuses.

What Windows shows today: the row keeps one pane while the origin still shows two. Ctrl+D goes to the origin as
`split on` (since 2e307ea9f is ported, a bare toggle is no longer sent), which the origin answers ok without change,
so nothing comes back; closing the split there and opening it again, or attaching the session again, does.

Missing: `missesOriginPane` and the pending show request in the core's remote layout (`AppStore+RemoteLayout`,
`RemotePresentationState`), the forward's refusal for a row with no connection (`missingPaneRefusal`), and the attach
of the returned pane under a new mapping in the agterm-win shell. Estimate: one to two days with a Mac origin.
