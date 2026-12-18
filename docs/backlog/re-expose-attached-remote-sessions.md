---
worth: maybe
where: agtermCore/Sources/agtermCore/CatalogProjection.swift:row, OriginCatalogScope.swift
added: 2026-12-18
epic: https://github.com/andriyg76/agterm-win/issues/763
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
  hosts read, and another host's GUI cannot open it (console control stays, see below).
- A remote window is hidden by default, as today, and the user can expose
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

### First slice, re-estimated (window level only)

Facts that move the size:

- A is a Mac (`agterm/`) or agterm-win (`agterm-windows/`), the two that hold remote windows; agterm-server holds none.
  B is a Mac, agterm-win or the iPhone (its client is not in this repo). Shared logic goes in `agtermCore`, and each
  app adds its adapter, so app-side rows below count twice.
- Two listings must agree: the flat tree the Attach Remote picker reads (`ControlRemoteTree`), and the per-window
  catalog stream a remote window mirrors (`CatalogHub`/`CatalogProjection`).
- A pane is attached by B running zmx on A directly (`CatalogPane.endpoint` is A's zmx and `ZMX_DIR`), so A's app never
  sees it. A relayed pane needs a different published route: B's attach builders (`RemoteSession.attachPaneCommand`
  on a Mac, `attachCommandLine` on agterm-win) run an `agtermctl` relay command on A instead, which asks A's app for the
  onward argv to C and execs it under the tty, passing the lead claim/reclaim (`ZmxLeadAttachment`) through.
- Hiding is visibility, not access control: anyone who can ssh into A can still `zmx attach` A's daemons or ssh to C
  with A's keys. So hiding a local window is a listing filter plus app-side refusals of control operations, with no
  zmx-level enforcement, and docs must say so.

| Piece | Size |
|---|---|
| `exposed` flag: model, persistence, control command, read-back, toggle (disabled on a relayed window), in core + 2 apps | M |
| hide a local window: drop it from both listings, refuse `catalog.subscribe`, B shows it gone | S |
| list exposed remote windows from A's mirror in both listings, marked relayed with origin window id and chain, republished on mirror change | M–L, the largest |
| echo drop by window id, one-hop refusal | S |
| relay pane attach: `agtermctl` command (Unix and Windows), app request for the onward argv, B-side attach builders ×2 | M |
| presentation splice: `zmx present` on a relayed row spawns A's present leg to C and splices it, ×2 apps | M–L |
| offline / teardown on B, A closing the spliced streams of a lost window | M |
| docs (`control-api.md`, `site/docs.html`, `site/commands.html`, skill) | S–M |

Tests, by the repo rules, only: the echo/one-hop predicate, the hidden-window listing filter, and the teardown race.

Overall: two M–L pieces, four M, the rest S. About the size of one earlier remote feature such as page serving, not of
the remote-window work itself. The risk is in the presentation splice and teardown, not in listing.

A cheaper cut, if wanted: slice 1a = flag + hiding + listing + relay attach (B sees C's sessions and types into
them, as plain terminals without C's status, layout or asks); slice 1b = presentation.

Decided: window level only, for now. The flag is per window and there is no per-session mark: exposing a remote
window exposes all its sessions, exposing a local window exposes its local sessions. A session attached into a local
window stays hidden whatever that window's flag says, so nobody who can ssh into A reaches C without the user
exposing a remote window. The first slice therefore covers remote windows (rows from A's mirror of C, eligibility
already C's) and local windows.

Declined: any per-session mark. A session is never visible while its window is hidden, and a session attached into
a local window is never exposed on its own, even when that window is exposed.

## Architecture (supersedes the per-channel splice above)

Key fact: every remote call B makes already goes through one funnel, `RemoteSession.invocation(host:command:…)`, and
that funnel already supports a remote reached by its own command instead of `ssh <host>` (`RemoteCommands`: a name
mapped to an argv template with `{tty}` and `{cmd}`, from `remotes.conf` / `remote.properties`; agterm-win uses it for
`wsl.exe`). So a relayed window is, for B, just one more named remote whose command is "ssh to A, then relay":

```
C-via-A  =  ssh {tty} A agtermctl relay --window <W> -- {cmd}
```

B's catalog stream, presentation, page serve, overlay run-job, paste, one-shot control commands and pane attach all
run through it unchanged. They carry C's frames, C's ids and C's zmx endpoints end to end, because the bytes come
from C; operations from B's remote window reach C's catalog too, so they work instead of being refused.

What A adds (the "terminal" side):

1. `agtermctl relay --window <W> -- <words…>` in `agtermctlKit` (Unix and Windows). It asks A's app for the route,
   starts the onward command with the words, and passes stdio (and the tty for an attach) through. It stays the
   parent rather than exec-ing, holding a control connection to A's app, and kills the onward process when the app
   says the window is no longer relayable or the connection ends (A's app quit or crashed). That is the stop condition
   a long-lived spawned process needs.
2. A control command, `window relay-route --window <W>`, in `agtermCore` (dispatcher) with a small app adapter ×2.
   It refuses unless W is an open remote window, exposed, and not itself relayed (one hop). It answers with A's own
   argv to C: the ssh line on a Mac, the `remotes.conf` / `wsl.exe` command on agterm-win. Without a pool/ControlMaster
   (as for any custom-command remote).
3. The `exposed` window flag: model, persistence, control command, read-back, toggle disabled on a relayed window.
4. Listing: the window/tree listing other hosts read includes exposed remote windows, each with
   `relay: {window: W, originWindowID, originName}`, and drops hidden local windows; `catalog.subscribe`, which is how another host's GUI
   opens a window, refuses a hidden one. Console control commands are not refused.

What B adds:

5. When the user opens a relayed window from A's listing, B registers the in-memory named remote `C-via-A` from the
   `relay` record, saves that record with the window so relaunch rebuilds it, and opens an ordinary remote window on
   it. Echo: B drops a listed window whose `originWindowID` is one of its own.
6. Offline needs nothing new: if A, the B–A link or A's route goes away, the relay process exits and B's remote window
   shows its usual unreachable state and reconnects later.

Not carried: port forwards (`PooledForward` adds `-L` to a pooled ssh master, which a custom-command remote lacks),
as for any custom-command remote today. To verify before coding: that every channel of a remote window really goes
through `invocation` (the pool's `ssh -O`, keepalive `ssh -G` and forwards are the known exceptions).

### First slice under this architecture

| Piece | Size |
|---|---|
| `agtermctl relay` with supervision, Unix + Windows | M |
| `window relay-route` command, checks, app adapter ×2 | S–M |
| `exposed` flag end to end | M |
| listing: relay records, hidden local windows, refusals | S–M |
| B: named remote from the relay record, persistence, echo drop | S–M |
| docs (`control-api.md`, `site/docs.html`, `site/commands.html`, skill) | S–M |

No presentation splice, no app-level byte copying, and operations come with it. The 1a/1b split is no longer needed.
Tests: the route's refusals (not exposed, relayed, one hop), echo drop, and the relay process ending when A's app goes.

## What already works today: console control of A's remote windows

`ssh A agtermctl …` reaches A's own control socket, and A's remote windows are ordinary windows there, so B can already
drive C's sessions through A from a console, with no relay:

- structural commands on a remote window's rows (`RemoteOperation.structuralCommands`: new, rename, close, split,
  restart, move, flag, tint, kill, …) are sent by A to C as remote-window operations;
- pane commands (`session type`, `session text`, keys, status, notify, overlay, …) act on A's surface, which is
  attached to C's daemon, so they reach C's pane.

What is missing is only the GUI view on B: a window B can open and look at, which is what the relay above adds.
Two consequences:

- `exposed` is visibility in B's GUI, not access control: anyone with ssh to A already controls A's remote windows
  from a console (and can ssh to C with A's keys).
- Decided: hiding affects only what another host's GUI lists. Console control over ssh is not refused for a hidden
  window, local or remote; access is the ssh login's, as today.
