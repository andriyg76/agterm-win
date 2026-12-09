import Foundation
import agtermCore

/// The Recent Closed commands over the local window, as `ControlServer+Recent` answers them on a Mac. NativeControl
/// refuses a server window's `--window` before these run, so every form reads the local list.
extension NativeStructure {
    public static let recentCommands: Set<Command> = [.recentList, .recentOpen, .recentClear, .sessionUndo]

    public func listRecentClosed() -> ControlResponse {
        guard let recent else { return Self.unserved(.recentList) }
        return ControlResponse(ok: true, result: ControlResult(recent: ControlRecentItem.merged(recent.list, remote: recent.remote)))
    }

    public func clearRecentClosed() -> ControlResponse {
        guard let recent else { return Self.unserved(.recentClear) }
        return recent.clear() ? ControlResponse(ok: true) : ControlResponse(ok: false, error: "could not clear recent items")
    }

    public func listRecentClosed(window: String?) -> ControlResponse { listRecentClosed() }

    public func clearRecentClosed(window: String?) -> ControlResponse { clearRecentClosed() }

    public func openRecentClosed(_ target: String?, window: String?) -> ControlResponse {
        guard let recent else { return Self.unserved(.recentOpen) }
        let items = recent.list
        let id: UUID
        switch RecentClosedTarget.resolve(target, in: items) {
        case .failure(let error): return ControlResponse(ok: false, error: error.message)
        case .success(let resolved): id = resolved
        }
        guard !recent.lacksParent(id) else { return ControlResponse(ok: false, error: "parent session is not open or in Recent Closed") }
        guard let item = items.first(where: { $0.id == id }), recent.reopen(id) else {
            return ControlResponse(ok: false, error: "could not reopen \(id.uuidString)")
        }
        let open = ControlRecentOpen(item: ControlRecentItem(item), window: LocalWindow.id.uuidString,
                                     complete: !recent.list.contains { $0.id == id })
        return ControlResponse(ok: true, result: ControlResult(recentOpen: open))
    }

    public func undoClose(_ undoID: String) -> ControlResponse {
        guard let id = UUID(uuidString: undoID) else { return ControlResponse(ok: false, error: "invalid undo id: \(undoID)") }
        guard store.undoPendingClose(id) else { return ControlResponse(ok: false, error: AppStore.closeNoLongerUndoable) }
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
    }

    private static func unserved(_ command: Command) -> ControlResponse {
        ControlResponse(ok: false, error: "\(command.rawValue) is not served here")
    }
}

extension NativeControl {
    /// recent answers `recent.*` and `session.undo` over the local window; a server window's own list is not served yet.
    static func recent(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        switch window(request.args?.window, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(_?): return failure("\(request.cmd.rawValue) for a server window is not supported on Windows yet")
        case .success(nil): break
        }
        let store = host.localStore
        let before = store.selectedSessionID
        // an attached row's entry reopens through its origin, as a Mac's `attachedRecentRoute`
        if request.cmd == .recentOpen, !ControlDispatcher.refusesArguments(request) {
            let recent = host.localRecent
            switch RecentClosedTarget.resolve(request.target, in: recent.list, remote: recent.remote) {
            case .failure(let error): return failure(error.message)
            case .success(.remote(let id)):
                let response = await host.reopenAttached(id)
                if response.ok { host.structureChanged(store, selectionMoved: store.selectedSessionID != before) }
                return response
            case .success(.local): break
            }
        }
        let response = await ControlDispatcher(actions: NativeStructure(store: store, recent: host.localRecent)).dispatch(request)
            ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        if response.ok, request.cmd == .recentOpen || request.cmd == .sessionUndo {
            host.structureChanged(store, selectionMoved: store.selectedSessionID != before)
        }
        return response
    }
}
