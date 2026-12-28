import Foundation
import agtermCore

/// A request on a local row attached from a `remotes.conf` host runs on its origin through that host's `agtermctl`,
/// as macOS `ControlServer+AttachedForward` and agterm-linux `LinuxAttachedForward` send it (#380); the viewer then
/// applies only the effects the origin acknowledged.
extension NativeControl {
    /// attachedCommands are upstream's forwarded commands but `session.scratch`: an agterm-win row takes no scratch
    /// following yet, so that stays the viewer's own.
    public static let attachedCommands: Set<agtermCore.Command> = [
        .sessionRestart, .zmxKill, .zmxKillPane, .sessionCompanionConvert, .sessionCompanionMove, .sessionCompanionPromote,
        .sessionDuplicate, .sessionSplit, .sessionSplitClose, .sessionSplitClosePane, .sessionRestore,
    ]

    struct AttachedPlan {
        let action: AttachedForward
        let origin: AttachedOrigin
        let row: UUID
        var parent: UUID?
        var index: Int?
        var promotion: CompanionPromotion?
        /// attaches is false for a restart of a pane this window does not lay out: no terminal here would attach to it.
        var attaches: Bool?
    }

    /// attachedForward runs `request` on its row's origin; nil when the row is not attached, which then runs here.
    public static func attachedForward(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse? {
        if request.cmd == .sessionTerminate { return await terminateAttached(request, host: host) }
        guard attachedCommands.contains(request.cmd), !ControlDispatcher.refusesArguments(request) else { return nil }
        // zmx.kill refuses `active` itself; resolving it here would aim the kill at whatever is in front
        if request.cmd == .zmxKill || request.cmd == .zmxKillPane, request.target == "active" || request.args?.window == "active" {
            return nil
        }
        let store = host.localStore
        guard case .success(let id) = resolve(request.target, host: host), let row = store.session(withID: id),
              let origin = AttachedOrigin(row) else { return nil }
        if request.cmd == .sessionCompanionPromote {
            guard let parent = row.parentID.flatMap(store.session(withID:)), let parentOrigin = AttachedOrigin(parent),
                  parentOrigin.shares(origin) else { return nil }
        }
        if request.cmd == .sessionCompanionMove, let target = request.args?.parent,
           case .success(let parent) = resolve(target, host: host), row.parentID == parent {
            return nil
        }
        if request.cmd == .sessionRestart, let refusal = restartRefusal(row, origin: origin, host: host) { return failure(refusal) }
        let plan: AttachedPlan
        switch attachedPlan(request, row: row, origin: origin, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let planned): plan = planned
        }
        // a session this action creates is attached by it, so the host's rows do not follow it in meanwhile
        host.holdCompanionFollow(origin.host)
        defer { host.releaseCompanionFollow(origin.host) }
        switch await host.runAttached(plan.action, origin: origin, attaching: plan.attaches ?? plan.action.attachesPane) {
        case .refused(let reason), .unknown(let reason): return failure(reason)
        case .done(let reply): return await finishAttached(plan, reply: reply, host: host)
        }
    }

    private static func finishAttached(_ plan: AttachedPlan, reply: ControlResponse, host: NativeControlHost) async -> ControlResponse {
        let store = host.localStore
        switch plan.action {
        case .duplicate, .convert:
            let convert: Bool
            if case .convert = plan.action { convert = true } else { convert = false }
            guard let created = convert ? reply.result?.parent : reply.result?.id else {
                return failure("\(plan.origin.host) did it but did not name the session it created")
            }
            return await attachCreated(created, beside: plan, convert: convert, host: host)
        default:
            guard store.session(withID: plan.row) != nil else { return failure("the attached row closed") }
            if let parent = plan.parent, case .failure(let refusal) = store.moveCompanion(plan.row, under: parent, at: plan.index) {
                return failure("moved on \(plan.origin.host), but not here: \(refusal.message)")
            }
            if let promotion = plan.promotion {
                if reply.ok, store.session(withID: plan.row)?.companionsBaselined == false { store.baselineCompanions([], forSession: plan.row) }
                if case .failure(let refusal) = store.promoteCompanion(plan.row, to: promotion) {
                    return failure("top-level on \(plan.origin.host), but not here: \(refusal.message)")
                }
            }
            var result = reply.result ?? ControlResult()
            result.id = plan.row.uuidString
            if let receipt = result.restart, let pane = UUID(uuidString: receipt.paneID),
               let local = store.session(withID: plan.row)?.remotePresentation?.binding.localPane(forRemote: pane) {
                result.restart = ControlRestartReceipt(paneID: local.uuidString, oldPid: receipt.oldPid, newPid: receipt.newPid,
                                                      replayedArgv: receipt.replayedArgv)
                if reply.ok { host.leadRestartedPane(local, session: plan.row) }
            }
            host.structureChanged(store, selectionMoved: false)
            return ControlResponse(ok: true, result: result)
        }
    }

    /// attachCreated attaches the session the origin created: after the row for a duplicate, as the row's parent for a
    /// conversion. The origin's tree may list it a moment after its reply.
    private static func attachCreated(_ created: String, beside plan: AttachedPlan, convert: Bool,
                                      host: NativeControlHost) async -> ControlResponse {
        let store = host.localStore
        let deadline = Date().addingTimeInterval(20)
        repeat {
            let listing = await host.remoteTree(plan.origin.host)
            if listing.result?.remote?.sessions.contains(where: { $0.id == created }) == true {
                guard let workspace = store.workspace(forSession: plan.row) else {
                    return failure("created \(created) on \(plan.origin.host), but its local row closed")
                }
                let response = await host.attachRemote(plan.origin.host, session: created, group: false,
                                                       workspace: .id(workspace.id.uuidString))
                guard response.ok, let local = response.result?.id.flatMap(UUID.init(uuidString:)) else { return response }
                if convert {
                    store.nest(plan.row, under: local)
                } else if let index = workspace.sessions.firstIndex(where: { $0.id == plan.row }) {
                    _ = store.moveSessions([local], toWorkspace: workspace.id, at: index + 1)
                }
                host.structureChanged(store, selectionMoved: true)
                return convert ? ControlResponse(ok: true, result: ControlResult(id: plan.row.uuidString, parent: local.uuidString)) : response
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        } while Date() < deadline
        return failure("created \(created) on \(plan.origin.host), but it could not be attached; use `agtermctl zmx attach`")
    }

    /// terminateAttached closes each attached target on its origin, one close per origin, and the rest here; nil when
    /// no target is attached. Each target resolves before any effect, and an origin decides its own group closure.
    private static func terminateAttached(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse? {
        let store = host.localStore
        var rows: [(UUID, AttachedOrigin?)] = []
        for target in request.args?.targets ?? [request.target ?? "active"] {
            switch resolve(target, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(let id): rows.append((id, store.session(withID: id).flatMap { AttachedOrigin($0) }))
            }
        }
        guard rows.contains(where: { $0.1 != nil }) else { return nil }
        let undoable = request.args?.undoable == true
        var failures: [String] = []
        var closed: [String] = []
        var handled: [AttachedOrigin] = []
        for (id, origin) in rows {
            guard let origin else {
                let response = await host.closeSession(id, undoable: undoable)
                closed += response.result?.closed ?? []
                if !response.ok { failures.append(response.error ?? "local close failed") }
                continue
            }
            if handled.contains(where: { $0.shares(origin) }) { continue }
            handled.append(origin)
            let sessions = rows.compactMap { $0.1 }.filter { $0.shares(origin) }.map(\.session)
            let entries = rows.filter { $0.1?.shares(origin) == true }.compactMap { store.terminatedRemoteEntry(forSession: $0.0) }
            switch await host.runAttached(.terminate(sessions: sessions, undoable: false), origin: origin, attaching: false) {
            case .refused(let reason), .unknown(let reason): failures.append(reason)
            case .done(let reply):
                let ended = Set(reply.result?.closed ?? sessions)
                let ids = store.workspaces.flatMap(\.sessions).filter {
                    guard let other = AttachedOrigin($0) else { return false }
                    return other.shares(origin) && ended.contains(other.session)
                }.map(\.id)
                for id in ids where store.session(withID: id) != nil {
                    let response = await host.closeSession(id, undoable: false)
                    closed += response.result?.closed ?? [id.uuidString]
                }
                // without the origin's entry id a reopen looks the session up in the origin's list, so a later reopen and
                // close there (upstream 54d56a58f) leaves nothing stale here
                for entry in entries where ended.contains(entry.originSessionID) { store.recordTerminatedRemote(entry) }
            }
        }
        return ControlResponse(ok: failures.isEmpty, result: ControlResult(affected: closed.count, closed: closed),
                               error: failures.isEmpty ? nil : failures.joined(separator: "; "))
    }

    static func attachedPlan(_ request: ControlRequest, row: Session, origin: AttachedOrigin,
                             host: NativeControlHost) -> Result<AttachedPlan, Refusal> {
        let store = host.localStore
        let args = request.args
        let session = origin.session
        var plan: AttachedPlan
        func planned(_ action: AttachedForward) -> AttachedPlan { AttachedPlan(action: action, origin: origin, row: row.id, index: args?.index) }
        switch request.cmd {
        case .sessionDuplicate: plan = planned(.duplicate(after: session, cwd: nil))
        case .sessionCompanionConvert: plan = planned(.convert(session: session))
        case .sessionCompanionPromote:
            guard let placement = ControlDispatcher.companionPromotion(args) else { return .failure(Refusal(message: "invalid companion placement")) }
            let promotion: CompanionPromotion
            switch placement {
            case .afterOwnGroup: promotion = .afterOwnGroup
            case .workspace(let target):
                guard case .resolved(let id) = store.resolveWorkspaceTarget(target) else {
                    return .failure(Refusal(message: "no such workspace: \(target)"))
                }
                promotion = .workspace(id, slot: nil)
            case .beside(let anchor, let after):
                switch resolve(anchor, host: host) {
                case .failure(let refusal): return .failure(refusal)
                case .success(let id): promotion = .beside(id, after: after)
                }
            }
            if case .failure(let refusal) = store.canPromoteCompanion(row.id, to: promotion) { return .failure(Refusal(message: refusal.message)) }
            plan = planned(.promoteCompanion(session: session))
            plan.promotion = promotion
        case .sessionSplit:
            // a toggle goes as what it does to the split shown here: the origin's own can differ (upstream 2e307ea9f)
            var mode = args?.mode ?? "toggle"
            if ControlToggleMode.parse(mode) == .toggle {
                mode = (row.isSplit && (args?.axis == nil || args?.axis == row.splitAxis.rawValue) ? ControlToggleMode.off : .on).rawValue
            }
            plan = planned(.split(session: session, mode: mode, axis: args?.axis))
        case .sessionSplitClose:
            // the origin ends the pane this row shows on the right, which a reconnect can have reordered (upstream #1445)
            switch originPane(ControlArgs(pane: "right"), row: row, origin: origin, policy: .strict) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let pane): plan = planned(.closeSplit(session: session, paneID: pane.token))
            }
        case .sessionSplitClosePane:
            guard row.hasSplit else { return .failure(Refusal(message: AppStore.closePaneRefusal(args?.paneID ?? ""))) }
            switch originPane(args, row: row, origin: origin, policy: .strict) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let pane): plan = planned(.closeSplit(session: session, paneID: pane.token))
            }
        case .sessionCompanionMove:
            guard let target = args?.parent, case .success(let id) = resolve(target, host: host),
                  let parentRow = store.session(withID: id), let other = AttachedOrigin(parentRow), other.shares(origin) else {
                return .failure(Refusal(message: CompanionMoveRefusal.otherHost.message))
            }
            if case .failure(let refusal) = store.canMoveCompanion(row.id, under: id) { return .failure(Refusal(message: refusal.message)) }
            plan = planned(.moveCompanion(session: session, parent: other.session))
            plan.parent = id
        default:
            let policy: AttachedPaneToken
            switch request.cmd {
            case .zmxKill: policy = .ignored
            case .zmxKillPane: policy = .pinned
            case .sessionRestart: policy = .strict
            default: policy = .fallback
            }
            var paneArgs = args
            if request.cmd == .sessionRestore, args?.pane == nil, args?.paneID == nil { paneArgs = ControlArgs(pane: "left") }
            let pane: (role: ZmxPaneRole, token: String)
            switch originPane(paneArgs, row: row, origin: origin, policy: policy) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let resolved): pane = resolved
            }
            switch request.cmd {
            case .sessionRestart:
                plan = planned(.restart(session: session, paneID: pane.token, command: args?.command))
                plan.attaches = OverlayPane(rawValue: pane.role.rawValue).map(row.rendersPane) ?? false
            case .zmxKill, .zmxKillPane:
                guard args?.force == true else { return .failure(Refusal(message: "zmx kill requires --force")) }
                let layout = row.remotePresentation?.layout
                let role: ZmxPaneRole = layout?.panes.contains(where: { $0.uuidString == pane.token }) == true
                    ? (layout?.primary.uuidString == pane.token ? .left : .right) : pane.role
                plan = planned(.killPane(session: session, pane: role, paneID: pane.token))
            case .sessionRestore:
                let pin: ControlRestoreOverride
                switch args?.mode {
                case "set": pin = .pin(args?.command ?? "")
                case "none": pin = .pinNone
                case "clear": pin = .unpin
                default: return .failure(Refusal(message: "invalid restore mode"))
                }
                plan = planned(.restore(session: session, paneID: pane.token, pin: pin))
            default: return .failure(Refusal(message: "unsupported attached command"))
            }
        }
        if request.cmd != .sessionCompanionMove { plan.index = nil }
        return .success(plan)
    }

    /// strict refuses an unknown token even beside a role, as `session.restart` does upstream.
    private enum AttachedPaneToken { case fallback, pinned, ignored, strict }

    /// restartRefusal is why the origin cannot restart a pane from here: it has to publish the respawn that brings the
    /// row's attach back, which an origin or a stream without `pane.respawn` cannot.
    private static func restartRefusal(_ row: Session, origin: AttachedOrigin, host: NativeControlHost) -> String? {
        switch host.attachedOriginSupports(row.id, kind: PresentationHub.restartRespawnKind) {
        case true?: nil
        case false?: "the agterm on \(origin.host) is too old to restart a pane from here"
        case nil: "the session on \(origin.host) is not connected; nothing was restarted"
        }
    }

    private static func originPane(_ args: ControlArgs?, row: Session, origin: AttachedOrigin,
                                   policy: AttachedPaneToken) -> Result<(role: ZmxPaneRole, token: String), Refusal> {
        let panes: [(ZmxPaneRole, UUID?)] = [(.left, row.paneIdentity), (.right, row.splitPaneIdentity)]
        let token = policy == .ignored ? nil : args?.paneID.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let byToken = token.flatMap(UUID.init(uuidString:)).flatMap { token in panes.first { $0.1 == token } }
        let byRole = args?.pane.flatMap(ZmxPaneRole.init(controlName:)).flatMap { role in panes.first { $0.0 == role } }
        if let token, byToken == nil, byRole == nil || policy == .strict {
            return .failure(Refusal(message: "unknown pane id: \(token)"))
        }
        if policy == .pinned, let token, let (role, identity) = byRole, let identity,
           let refusal = ZmxPaneRole.pinRefusal(token, identity: identity, pane: role) {
            return .failure(Refusal(message: refusal))
        }
        guard let (role, identity) = byToken ?? byRole else {
            return .failure(Refusal(message: "name the pane with --pane left|right or --pane-id"))
        }
        guard let identity, let token = AttachedOrigin.originPaneID(of: row, local: identity) else {
            return .failure(Refusal(message: "no \(role.rawValue) pane of the session on \(origin.host) is attached here"))
        }
        return .success((role, token))
    }
}
