import AgtermWinKit
import Foundation
import agtermCore

/// Reopen for rows attached from another host, as macOS `ControlServer+AttachedRecent` does it: the entry names the
/// session on its origin, so the reopen attaches it anew while the origin still lists it, else after the origin
/// reopens its own entry for it. The entry leaves only once its session is shown here again.
extension NativeShell {
    /// originReopenBudget bounds the wait for sessions an origin reopened to become attachable.
    static let originReopenBudget: TimeInterval = 20

    func reopenAttached(_ id: Foundation.UUID) async -> ControlResponse {
        guard let item = localRecent.remote.first(where: { $0.id == id }) else {
            return ControlResponse(ok: false, error: "no recent item \(id.uuidString)")
        }
        let current = await remoteTree(item.host)
        guard let tree = current.result?.remote else { return current }
        var sessions = [item.originSessionID]
        if !tree.sessions.contains(where: { $0.id == item.originSessionID }) {
            switch await reopenOnOrigin(item) {
            case .failure(let refusal): return refusal.response
            case .success(let reopened): sessions = reopened
            }
        }
        let reply = await reattach(sessions, item: item)
        log("native shell: reopen attached \(item.name) [\(item.originSessionID)] from \(item.host): \(reply.ok ? "ok" : reply.error ?? "failed")")
        return reply
    }

    /// openAttachedRecent is Open Recent's and Reopen Last Closed Item's reopen of an attached row, its wait and a
    /// refusal in a HUD over the selected row.
    func openAttachedRecent(_ id: Foundation.UUID) {
        let hud = NativeRemoteAttachHud(host: self, session: localStore.selectedSessionID, action: NativeMenu.Command.reopenRecent.title) { [weak self] in
            self?.present(.notice($0))
        }
        hud.progress(L10n.t("remote.reopening"))
        Task { @MainActor [weak self] in
            guard let self else { return }
            let before = localStore.selectedSessionID
            let reply = await reopenAttached(id)
            if reply.ok {
                hud.close()
                structureChanged(localStore, selectionMoved: localStore.selectedSessionID != before)
            } else {
                hud.fail(reply.error ?? L10n.t("remote.notReopened"))
            }
        }
    }

    private struct OriginRefusal: Error {
        let response: ControlResponse
        init(_ response: ControlResponse) { self.response = response }
        init(_ error: String) { response = ControlResponse(ok: false, error: error) }
    }

    private func reopenOnOrigin(_ item: RemoteRecentClosedItem) async -> Result<[String], OriginRefusal> {
        let host = item.host
        var entry = item.originRecentID
        if entry == nil {
            let list = await originCommand(host, ["recent", "list"])
            guard list.ok else { return .failure(OriginRefusal(list)) }
            entry = list.result?.recent?.first { $0.host == nil && $0.sessionIDs.contains(item.originSessionID) }?.id
        }
        guard let entry else { return .failure(OriginRefusal("the session on \(host) is gone and \(host) keeps no record of it")) }
        let reply = await originCommand(host, ["recent", "open"], operands: [entry])
        guard reply.ok, let open = reply.result?.recentOpen else {
            return .failure(OriginRefusal(reply.error ?? "\(host) did not reopen \(item.name)"))
        }
        return .success(open.item.sessionIDs)
    }

    /// reattach attaches `sessions` from the entry's origin, parent first, once the origin lists them all, then puts
    /// the entry's own row back in its workspace when this window still has it.
    private func reattach(_ sessions: [String], item: RemoteRecentClosedItem) async -> ControlResponse {
        let host = item.host
        let deadline = Date().addingTimeInterval(Self.originReopenBudget)
        var tree: ControlRemoteTree
        while true {
            let reply = await remoteTree(host)
            guard let listed = reply.result?.remote else { return reply }
            tree = listed
            if sessions.allSatisfy({ id in listed.sessions.contains { $0.id == id } }) { break }
            guard Date() < deadline else {
                return ControlResponse(ok: false, error: "\(host) reopened \(item.name) but does not list it as attachable yet; Reopen tries again")
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        var order = sessions
        // a page companion is placed only under a row showing its parent
        if let own = tree.sessions.first(where: { $0.id == item.originSessionID }), own.content == "page", let parent = own.parent,
           !order.contains(parent), Self.shownRow(parent, host: host) == nil, tree.sessions.contains(where: { $0.id == parent }) {
            order.insert(parent, at: 0)
        }
        var shown: (shell: NativeShell, row: Foundation.UUID)?
        var reopened = false
        for session in order {
            if let row = Self.shownRow(session, host: host) {
                if session == item.originSessionID { shown = row }
                continue
            }
            guard let remote = tree.sessions.first(where: { $0.id == session }) else { continue }
            // a companion attaches under the row showing its parent, in that row's window
            let parent = remote.parent.flatMap { Self.shownRow($0, host: host) }
            let shell = parent?.shell ?? self
            let root = session == item.originSessionID && parent == nil && item.placement.root == true
            let workspace = root ? shell.localStore.rootWorkspace.map { ControlAttachWorkspace.id($0.id.uuidString) } : nil
            let select = session == item.originSessionID
            let reply = remote.content == "page"
                ? await shell.attachRemotePageRow(host, remote, tree: tree, parent: parent?.row, workspace: workspace, select: select)
                : shell.attachRow(host, remote, tree: tree, parent: parent?.row, select: select, workspace: workspace)
            guard reply.ok else { return reply }
            if session == item.originSessionID, let id = reply.result?.id.flatMap(Foundation.UUID.init(uuidString:)) {
                shown = (shell, id)
                reopened = true
            }
        }
        guard let shown, let row = shown.shell.localStore.session(withID: shown.row) else {
            return ControlResponse(ok: false, error: "\(item.name) did not attach")
        }
        let store = shown.shell.localStore
        // a row already shown stays where it is unless this window still has its saved workspace
        let home = store.workspaces.first { $0.id == item.placement.workspaceID }?.id
            ?? (reopened && item.placement.root == true ? store.rootWorkspace?.id : nil)
        if row.parentID == nil, let home {
            store.moveSession(shown.row, toWorkspace: home, at: item.placement.sessionIndex)
            shown.shell.structureChanged(store, selectionMoved: false)
        }
        localRecent.removeRemote(item.id)
        let open = ControlRecentOpen(item: ControlRecentItem(item), window: shown.shell.windowID.uuidString, complete: true)
        return ControlResponse(ok: true, result: ControlResult(id: shown.row.uuidString, recentOpen: open))
    }

    /// shownRow is the row showing `host`'s session `session`, in any window, with the window's shell.
    private static func shownRow(_ session: String, host: String) -> (shell: NativeShell, row: Foundation.UUID)? {
        for shell in NativeApp.shells {
            for row in shell.localStore.workspaces.flatMap(\.sessions) {
                guard let origin = AttachedOrigin(row), origin.host == host, origin.session == session else { continue }
                return (shell, row.id)
            }
        }
        return nil
    }

    func originCommand(_ host: String, _ words: [String], operands: [String] = []) async -> ControlResponse {
        let remote = RemoteHost(name: host)
        return await Task.detached { () -> ControlResponse in
            guard let argv = try? RemoteSession.controlCommand(host: host, arguments: words, operands: operands),
                  let ran = try? remote.run(argv) else {
                return ControlResponse(ok: false, error: "\(host) could not be reached")
            }
            let result = RemoteCommandResult(status: ran.status, stdout: ran.stdout, stderr: ran.stderr)
            if result.refusedArguments {
                return ControlResponse(ok: false, error: "the agterm on \(host) refused the command; nothing was done there")
            }
            guard let reply = try? JSONDecoder().decode(ControlResponse.self, from: Data(result.stdout.utf8)) else {
                return ControlResponse(ok: false, error: "\(host) did not answer; whether it did anything is unknown")
            }
            return reply
        }.value
    }
}
