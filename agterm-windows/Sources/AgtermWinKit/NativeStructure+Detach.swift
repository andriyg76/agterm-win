import Foundation
import agtermCore

/// A server window's detach hides its sessions and workspaces here and leaves them running on the server, as a Mac's
/// remote window does (`ControlServer+Detach`); the mirror keeps the sets, and the window saves them.
extension NativeStructure {
    public static let detachCommands: Set<Command> = [.sessionDetach, .sessionReattach, .workspaceDetach, .workspaceReattach]

    public func detachSessions(_ targets: [String], window: String?) -> ControlResponse {
        guard let host = detach else { return failure("session.detach acts only on a remote window") }
        var named: UUID?
        if let window {
            switch NativeControl.window(window, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(nil): return failure("session.detach acts only on a remote window")
            case .success(let id?): named = id
            }
        }
        var owner: (window: UUID, store: AppStore)?
        var ids: [UUID] = []
        for target in targets {
            let id: UUID
            switch NativeControl.resolve(target, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(let resolved): id = resolved
            }
            guard case .remote(let window, let store) = NativeControl.owner(ofSession: id, host: host) else {
                return failure("session.detach acts only on a remote window")
            }
            guard owner.map({ $0.window == window }) ?? true, named.map({ $0 == window }) ?? true else {
                return failure("session.detach takes sessions of one window")
            }
            owner = (window, store)
            if !ids.contains(id) { ids.append(id) }
        }
        guard let owner, let mirror = host.remoteMirror(owner.window) else { return failure("session.detach acts only on a remote window") }
        return changed(owner.store, host: host) {
            mirror.detach(sessions: ids)
            return ControlResponse(ok: true, result: ControlResult(affected: ids.count))
        }
    }

    public func detachWorkspace(_ target: String?, window: String?) -> ControlResponse {
        guard let host = detach else { return failure("workspace.detach acts only on a remote window") }
        let target = target ?? "active"
        let windows: [UUID]
        switch NativeControl.window(window, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let id?): windows = [id]
        case .success(nil) where window != nil && window?.lowercased() != "active":
            return failure("workspace.detach acts only on a remote window")
        case .success(nil):
            if target.lowercased() == "active" {
                guard let selected = host.selectedSession,
                      case .remote(let id, _) = NativeControl.owner(ofSession: selected, host: host) else {
                    return failure("workspace.detach acts only on a remote window")
                }
                windows = [id]
            } else {
                windows = host.remoteServers.map { NativeControl.remoteWindowID($0.name) }
            }
        }
        for window in windows {
            guard let store = host.remoteStore(window), case .resolved(let id) = store.resolveWorkspaceTarget(target) else { continue }
            if let refusal = store.rootRefusal(id) { return refusal }
            guard let mirror = host.remoteMirror(window) else { continue }
            return changed(store, host: host) {
                mirror.detach(workspace: id)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        }
        if window == nil, case .resolved = host.localStore.resolveWorkspaceTarget(target) {
            return failure("workspace.detach acts only on a remote window")
        }
        return failure("no such workspace: \(target)")
    }

    public func reattachSession(_ target: String, window: String?) -> ControlResponse { reattach(target, kind: .session, window: window) }

    public func reattachWorkspace(_ target: String, window: String?) -> ControlResponse { reattach(target, kind: .workspace, window: window) }

    private func reattach(_ target: String, kind: RemoteDetachedItem.Kind, window: String?) -> ControlResponse {
        let noun = kind == .workspace ? "workspace" : "session"
        guard let host = detach else { return failure("\(noun) reattach acts only on a remote window") }
        let windows: [UUID]
        switch NativeControl.window(window, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let id?): windows = [id]
        case .success(nil): windows = host.remoteServers.map { NativeControl.remoteWindowID($0.name) }
        }
        var owners: [UUID: UUID] = [:]
        for window in windows {
            for item in host.remoteMirror(window)?.detachedItems ?? [] where item.kind == kind { owners[item.id] = window }
        }
        switch ControlResolve.resolve(target, candidates: Array(owners.keys), active: nil) {
        case .resolved(let id):
            guard let window = owners[id], let mirror = host.remoteMirror(window), let store = host.remoteStore(window) else {
                return failure("no such detached \(noun)")
            }
            return changed(store, host: host) {
                let refusal = kind == .workspace ? mirror.reattach(workspace: id) : mirror.reattach(session: id)
                return refusal.map(failure) ?? ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        case .ambiguous(let ids):
            return failure(ControlResolve.ambiguousMessage(noun: noun, target: target, hits: ids))
        case .notFound:
            return failure("no such detached \(noun)")
        }
    }

    private func changed(_ store: AppStore, host: NativeControlHost, _ body: () -> ControlResponse) -> ControlResponse {
        let before = store.selectedSessionID
        let response = body()
        host.structureChanged(store, selectionMoved: store.selectedSessionID != before)
        return response
    }
}
