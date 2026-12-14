import Foundation
import WinSDK
import agtermCore

/// What this PC tells an origin as a viewer of its sessions, as a Mac's remote presentation does: the origin's panes it
/// shows while in use (`view.report`), so the origin holds no question for the phone there, and a key pressed in a pane
/// whose question the origin holds hands that question back to the agent (`question.held`).
extension NativeShell {
    /// windowShown is this window drawn and not minimized.
    private var windowShown: Bool { window.map { IsWindowVisible($0) && !IsIconic($0) } ?? false }

    /// viewedServerPanes is the server's panes of server session `id` that this PC shows while in use.
    func viewedServerPanes(_ id: Foundation.UUID) -> Set<Foundation.UUID> {
        guard windowShown, NativeOrigin.pcInUse(), case let (row, store)? = serverRow(id), let entry = serverDeck[id] else { return [] }
        var panes = IsWindowVisible(entry.primary.window) ? [row.paneIdentity] : []
        if let split = row.splitPaneIdentity, entry.panes.split != nil, IsWindowVisible(entry.split.window) { panes.append(split) }
        return store.originPanes(panes, of: row)
    }

    /// viewedAttachedPanes is the origin's panes of attached row `id` that this PC shows while in use.
    func viewedAttachedPanes(_ id: Foundation.UUID) -> Set<Foundation.UUID> {
        guard NativeOrigin.pcInUse(), let session = localStore.session(withID: id) else { return [] }
        let panes = [session.paneIdentity] + [session.splitPaneIdentity].compactMap { $0 }
        return localStore.originPanes(panes.filter { NativeOrigin.shared.paneShown(session, pane: $0) }, of: session)
    }

    /// handBackAttachedHeld hands back the question the origin of attached row `id` holds for `pane`.
    func handBackAttachedHeld(_ id: Foundation.UUID, pane: Foundation.UUID) -> Bool {
        guard let session = localStore.session(withID: id), let origin = localStore.originPanes([pane], of: session).first else { return false }
        return attachedPresentations.clients[id]?.handBack(pane: origin) == true
    }

    /// handBackServerHeld hands back the question the server holds for server session `id`'s `pane`.
    func handBackServerHeld(_ id: Foundation.UUID, pane: StatusPane) -> Bool {
        guard case let (row, store)? = serverRow(id), let local = row.paneIdentity(for: pane),
              let origin = store.originPanes([local], of: row).first, let owner = server(of: id) else { return false }
        return owner.remote.handBack(session: id, pane: origin)
    }

    /// syncLeadCovers redraws the covers of row `id`'s panes, attached or a server session's, whose title names the
    /// device leading each.
    func syncLeadCovers(of id: Foundation.UUID) {
        if local(id) == nil, let entry = serverDeck[id] { return [entry.primary, entry.split].forEach(syncLeadCover) }
        guard let session = local(id) else { return }
        for terminal in [session.terminal] + [session.splitTerminal, session.scratch].compactMap({ $0 }) { syncLeadCover(terminal) }
    }
}
