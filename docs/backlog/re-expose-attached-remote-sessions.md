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

- echo: with A and B attached to each other, A must not relay B's own sessions back to B; the catalog needs the
  requesting host's identity to drop rows whose origin it is;
- eligibility: the catalog's `backedByZmx`/claimed-daemon checks run on the owning side, so for a forwarded row they
  must still run on C, not be trusted from A's replica;
- read-back: the tree node needs the full chain, not just `remoteHost`;
