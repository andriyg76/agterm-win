---
worth: maybe
where: agtermCore/Sources/agtermCore/CatalogProjection.swift:row, OriginCatalogScope.swift
added: 2026-12-18
---
# per-window exposure: hide local windows, re-expose attached remote sessions

Today a session attached from another host (`Session.remoteHost != nil`) is invisible to anyone attaching to this
agterm: `CatalogProjection.row` drops it from the catalog, and `OriginCatalogScope` refuses it as a target or anchor
from a remote window (control-api.md, "a row attached from another Mac (`remoteHost`) is never listed").
So with A attached to C, a host B that attaches to A sees only A's own sessions, never C's.

Idea: let A expose its attached sessions too, so B reaches C through A (a jump host the user already has a working
path to, e.g. agterm-win's WSL server or a Mac behind NAT reached only via another Mac).

Decided: one **exposed** property per window, with a default by kind.

- A local window is exposed by default, as today, and the user can hide it: its sessions leave the catalog other
  hosts read, and an attach or operation naming them is refused.
- A remote window (or a window holding attached sessions) is hidden by default, as today, and the user can expose
  it: a host attaching to A then sees its sessions and reaches them through A's terminal (relay shape below).

The property needs the usual coverage: a menu / palette toggle, a `window` control command and CLI flag, read-back on
the window node, and persistence with the window (an unset value means the kind's default).
The value is stored locally, on the host that shows the window, never on the remote side: a remote window on A that
mirrors C keeps its flag in A's window state, C never learns it, and C's own windows keep their own flags on C.
Hiding a window while another host is attached must end or detach that host's view of its sessions, never leave a stale one.

Decided: relay through A. Forwarding was considered and rejected; it is kept below for the record.

Decided: one hop. Only a session A attached directly from its origin can be exposed; a session A reaches through
another host's relay can never be exposed, so B sees C through A but never a host behind C.
The host knows which of its windows are relayed (the relay marks them, and read-back shows it), and has no right to
relay them on: the menu / palette toggle stays visible and disabled there, and the control command refuses with the
reason.

Decided: no iPhone rule. The phone asks A for windows and sessions like any other client, so it sees exactly what
the exposure flags give B.

The two shapes:

- **Forward the origin** (rejected). A lists the row with C as its real origin plus the hop (`via: A`); B attaches straight to C
  over `ssh -J A C` (ProxyJump), runs its own presentation/page-serve/overlay ssh to C, and A is only a directory.
  Every protocol stays one origin to one viewer; B needs credentials that reach C through A.
- **Relay through A** (chosen). B attaches to A's attached row; A forwards pane bytes, presentation frames, page serving and
  `AttachedForward` operations to C. Works without B ever holding a path to C, but every origin contract
  (`PresentationHub.route`, presenter grant, lead reports, overlay jobs, page serve) gains a middle hop, and leadership
  and replies must survive A or the A–C link dropping.

Open questions:

- eligibility: the catalog's `backedByZmx`/claimed-daemon checks run on the owning side, so for a forwarded row they
  must still run on C, not be trusted from A's replica;
- read-back: the tree node needs the full chain, not just `remoteHost`;

## Estimate (2026-12-18, from reading the code, nothing prototyped)

Everything B does to A arrives as `ssh A agtermctl <stream command>` (`RemoteSession.*Command`), bridged into A's app by
`StreamBridge`. The relay is therefore one mechanism reused per channel: for a relayed row A runs its own leg to C
(the same `RemoteSession` argv it already uses, or `WSLTransport` on agterm-win) and splices it to B's claimed
connection. C then sees B as one more viewer, so presenter grant, lead reports, ask/pick/page routing and the
daemon-vanished guard keep working on C unchanged, with C's ids.

Per channel B opens to A (S/M/L = relative size):

| Channel | Today on A | Needed | Size |
|---|---|---|---|
| Catalog (`CatalogHub`/`CatalogStream`, tree) | `CatalogProjection.row` drops `remoteHost` rows | list rows of exposed remote windows from A's `RemoteCatalogMirror` of C (eligibility already decided on C), marked relayed with the chain; each relayed row carries its origin window id, so B can drop its own (below); republish on mirror change | M |
| Pane attach | `zmx attach` of a local daemon; a relayed pane has none | an `agtermctl` relay-attach on A that execs A's attach argv toward C under the tty; B's attach argv picks it for relayed rows | S–M |
| Presentation (`zmx present`) | hub serves A's own sessions | for a relayed row spawn A's present command to C and splice | M |
| Page serve, overlay run-job, paste receive | served by A | same splice, C's tokens | S each after the splice exists |
| Operations (rename, close, new, restart, flag…) | `OriginCatalogScope` refuses | forward through A's existing remote-window operation path to C; a first slice may keep refusing, with the reason | M |
| Port forwards (`PooledForward`), phone push | per host | double hop; leave out of the first slice | L / out |
| `msg.*` | not cross-host at all (see `local-to-server-messaging.md`) | out | — |

Cross-cutting:

- `exposed` window property: model, persistence, control command and read-back, menu/palette toggle disabled on a
  relayed window, refusal text. S–M.
- Echo, decided: by window id, no host identity. A relayed window carries its origin's window id (a UUID, unique
  across hosts), so when A relays B's own window back, B sees one of its own window ids and drops it. S, one
  predicate test.
- Teardown, decided: B watches only its own link to A and never learns how A reaches C. When A goes down, the B–A
  link drops, or A reports the window gone (A lost C, unexposed or closed it), B shows the relayed window as
  unavailable / offline, the way it shows a remote window whose host is unreachable,
  never a stale replica. C is not affected: its sessions and daemons keep running, B was only one more viewer there.
  When the relay is back B reconnects as for any remote window. A ends every spliced stream of the window it lost.
  M; this is the one place that earns tests (race).
- One-hop refusal: a relayed row is never listed by B's catalog to anyone. S, one predicate test.
- agterm-win as A: the leg to C is `wsl.exe` (`WSLTransport`), so the splice takes a transport argv, not an ssh
  argv; agterm-win already serves streams (`StreamBridge+Windows`).
- Trust: exposing a window lets every host that can ssh into A act on C with A's credentials; say so where the toggle
  is documented.
- Docs: `control-api.md` (the "never listed" rule), `site/docs.html`, `site/commands.html`, the agent skill. S–M.

First slice with most of the value: exposed flag + catalog + pane attach + presentation, operations refused with a
reason. Remaining slices: page/overlay/paste splices, then operations.

Scope, decided: the first slice covers remote windows and sessions attached into a local window.
A remote window's rows come from A's mirror of C, which already holds C's eligibility; an attached session in a local
window is only a row on A, so A reads C's catalog for it (the same read Attach Remote runs) before listing it, and
keeps it fresh on that session's presentation link. Adds about an S–M to the catalog row above.

Decided: in a local window the window flag covers only its local sessions. An attached session stays hidden even
in an exposed window until the user marks that session exposed itself, so nobody who can ssh into A reaches C without
an explicit grant. The per-session mark gets the same coverage as the window flag (toggle, control command,
read-back, saved with the session) and is disabled on a relayed session (one hop).
A remote window has no per-session mark: exposing it exposes every one of its sessions, and hiding it hides them all.
In a local window the per-session mark only adds: any session there, local or attached, can be exposed on its own,
including in a hidden window. A session is visible when its own mark is set, or when it is local and its window is
exposed; the mark never hides a session the window flag exposes.
