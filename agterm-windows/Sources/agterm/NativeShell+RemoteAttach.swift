import AgtermWinKit
import Foundation
import agtermCore

/// Session ▸ Remote ▸ Attach Remote… and `zmx tree|attach HOST`, as macOS `AppActions+RemoteAttach` and agterm-linux
/// `attachRemoteSession` do them. The host is a `remotes.conf` remote; an attached row is a local row whose panes
/// run the remote's `zmx attach` through that remote's command, the same command line a server window's panes run.
/// agterm-win has no POSIX shell for upstream's `attachPaneCommand` wrapper, so the pane runs the attach itself.
extension NativeShell {
    func remoteTree(_ name: String) async -> ControlResponse {
        guard RemoteCommands.current.command(for: name) != nil else {
            return ControlResponse(ok: false, error: "\(name) is neither defined in \(RemoteCommands.fileName) nor an ssh destination")
        }
        let host = RemoteHost(name: name)
        return await Task.detached { () -> ControlResponse in
            do {
                return ControlResponse(ok: true, result: ControlResult(remote: try host.tree()))
            } catch {
                return ControlResponse(ok: false, error: "\(name): \(error)")
            }
        }.value
    }

    func attachRemote(_ name: String, session: String, group: Bool, workspace: ControlAttachWorkspace?) async -> ControlResponse {
        await attachRemote(name, session: session, group: group, workspace: workspace, select: true)
    }

    /// attachRemote attaches `session` from `name`; `select` false (`session new --remote --no-select`) leaves the
    /// selection where it is (umputun/agterm#1231).
    func attachRemote(_ name: String, session: String, group: Bool, workspace: ControlAttachWorkspace?,
                      select: Bool) async -> ControlResponse {
        let listing = await remoteTree(name)
        guard listing.ok, let tree = listing.result?.remote else { return listing }
        guard let remote = tree.sessions.first(where: { $0.id == session }) else {
            return ControlResponse(ok: false, error: "no attachable session \(session) on \(name)")
        }
        if remote.content == "page" {
            // a page companion goes under the one row here showing its parent, as agterm-linux places it
            let parent = remote.parent.flatMap { id in
                localStore.workspaces.flatMap(\.sessions).first { AttachedOrigin($0).map { $0.host == name && $0.session == id } == true }?.id
            }
            if remote.parent != nil, parent == nil {
                return ControlResponse(ok: false, error: "attach the page's parent session from \(name) first")
            }
            return await attachRemotePageRow(name, remote, tree: tree, parent: parent, workspace: workspace, select: select)
        }
        if group, remote.parent != nil || remote.content != nil {
            return ControlResponse(ok: false, error: "\(session) is a companion, not a group's parent")
        }
        let attached = attachRow(name, remote, tree: tree, parent: nil, select: select, workspace: workspace)
        guard group, attached.ok, let parent = attached.result?.id.flatMap(Foundation.UUID.init(uuidString:)) else { return attached }
        let members = NativeRemoteAttach.members(of: remote, in: tree)
        var outcomes: [ControlRemoteGroupMember] = []
        for member in members {
            guard let companion = tree.sessions.first(where: { $0.id == member.id }) else {
                outcomes.append(ControlRemoteGroupMember(origin: member.id, error: NativeRemoteAttach.unavailable(on: name)))
                continue
            }
            guard localStore.session(withID: parent) != nil else {
                outcomes.append(ControlRemoteGroupMember(origin: member.id, error: "parent row was closed"))
                continue
            }
            let reply = companion.content == "page"
                ? await attachRemotePageRow(name, companion, tree: tree, parent: parent, workspace: nil, select: false)
                : attachRow(name, companion, tree: tree, parent: parent, select: false, workspace: nil)
            guard reply.ok, let id = reply.result?.id else {
                outcomes.append(ControlRemoteGroupMember(origin: member.id, error: reply.error ?? "attach failed"))
                continue
            }
            outcomes.append(ControlRemoteGroupMember(origin: member.id, id: id))
        }
        return NativeRemoteAttach.groupResponse(parent: parent, remote: remote, members: members, outcomes: outcomes,
                                                parentRemains: localStore.session(withID: parent) != nil)
    }

    func newOriginSession(_ name: String, _ create: RemoteSessionCreate, origin: ControlWindowNode) async -> ControlResponse {
        guard serverName == nil, let workspace = localStore.currentWorkspaceID,
              let target = localStore.workspaces.first(where: { $0.id == workspace }) else {
            return ControlResponse(ok: false, error: "no local workspace to attach into")
        }
        let arguments = create.arguments(origin: .mac(window: origin.id), workspaceName: create.workspaceName ?? (target.isRoot ? nil : target.name))
        let host = RemoteHost(name: name)
        let reply = await Task.detached { () -> ControlResponse? in
            guard let argv = try? RemoteSession.controlCommand(host: name, arguments: arguments), let ran = try? host.run(argv) else { return nil }
            return try? JSONDecoder().decode(ControlResponse.self, from: Data(ran.stdout.utf8))
        }.value
        guard let reply else { return ControlResponse(ok: false, error: "\(name) gave no answer; whether the session was created is unknown") }
        guard reply.ok, let id = reply.result?.id else { return reply }
        let deadline = Date().addingTimeInterval(20)
        repeat {
            if let tree = await remoteTree(name).result?.remote, tree.sessions.contains(where: { $0.id == id }) {
                guard localStore.workspaces.contains(where: { $0.id == workspace }) else {
                    return ControlResponse(ok: false, error: "the destination workspace closed; the session remains on \(name)")
                }
                return await attachRemote(name, session: id, group: false, workspace: .id(workspace.uuidString), select: create.select)
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        } while Date() < deadline
        return ControlResponse(ok: false, error: "session \(id) was created on \(name), but could not be attached")
    }

    /// forwardAttached sends a GUI action on a row attached from another host to its origin, as macOS
    /// `AppActions.forwardAttached` does, with the wait and a failure in a HUD over the row; false when `id` is not such a
    /// row, which then runs here as before.
    func forwardAttached(_ request: ControlRequest, row id: Foundation.UUID, action: String, settled: (() -> Void)? = nil) -> Bool {
        guard NativeControl.attachedCommands.contains(request.cmd), let row = localStore.session(withID: id),
              let origin = AttachedOrigin(row) else { return false }
        let hud = NativeRemoteAttachHud(host: self, session: id, action: action) { [weak self] in self?.present(.notice($0)) }
        hud.progress(L10n.t("remote.asking", ["host": origin.host]))
        let before = selected, records = userMoves > 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            let reply = await NativeControl.attachedForward(request, host: self) ?? ControlResponse(ok: false, error: "\(action) is not available here")
            recordVisit(from: before, records: records)
            log(.outcome(reply.ok), "native shell: \(action) on attached [\(id)]: \(reply.ok ? "ok" : reply.error ?? "failed")")
            if reply.ok { hud.close() } else { hud.fail(reply.error ?? "\(action) did not reach \(origin.host)") }
            settled?()
        }
        return true
    }

    /// attachedActionName is the HUD's title for a structure command forwarded from a menu, in the Mac's words.
    static func attachedActionName(_ cmd: agtermCore.Command) -> String {
        switch cmd {
        case .sessionDuplicate: L10n.t("remote.action.duplicateSession")
        case .sessionCompanionConvert: L10n.t("remote.action.convertToCompanion")
        case .sessionCompanionMove: L10n.t("remote.action.moveCompanion")
        case .sessionCompanionPromote: L10n.t("remote.action.makeTopLevel")
        default: cmd.rawValue
        }
    }

    func runAttached(_ action: AttachedForward, origin: AttachedOrigin, attaching: Bool) async -> AttachedOutcome {
        let host = RemoteHost(name: origin.host)
        let outcome = await Task.detached { () -> AttachedOutcome in
            func run(_ attaching: Bool) -> AttachedOutcome {
                guard let argv = try? RemoteSession.controlCommand(host: origin.host, arguments: action.words + (attaching ? ["--attach-pending"] : []),
                                                                   operands: action.operands),
                      let ran = try? host.run(argv) else { return .refused("\(origin.host) could not be reached") }
                let result = RemoteCommandResult(status: ran.status, stdout: ran.stdout, stderr: ran.stderr)
                // an origin older than --attach-pending runs the action without it, as agterm-linux retries
                if attaching, result.refusedArguments { return run(false) }
                return action.outcome(of: result, host: origin.host)
            }
            return run(attaching)
        }.value
        let summary: String
        switch outcome {
        case .done: summary = "ok"
        case .refused(let reason): summary = "refused: \(reason)"
        case .unknown(let reason): summary = "unknown: \(reason)"
        }
        log("native shell: attached \(action.command.rawValue) on \(origin.host): \(summary)")
        return outcome
    }

    /// attachRow adds one attached row, as agterm-linux `attachRemoteSession`: its panes lead the remote daemons unless
    /// `claimLead` is false (a companion that followed in by itself), and the binding records where it runs.
    func attachRow(_ name: String, _ remote: ControlRemoteSession, tree: ControlRemoteTree, parent: Foundation.UUID?,
                   select: Bool, workspace target: ControlAttachWorkspace?, claimLead: Bool = true) -> ControlResponse {
        guard let panes = NativeRemoteAttach.panes(remote) else {
            return ControlResponse(ok: false, error: "\(name) reported panes agterm cannot address")
        }
        let host = RemoteHost(name: name)
        let leads = (left: ZmxLeadAttachment(claim: claimLead), right: ZmxLeadAttachment(claim: claimLead))
        let primary: String, split: String?
        do {
            primary = try host.attachCommandLine(endpoint: tree.endpoint, daemon: panes.left, lead: leads.left)
            split = try panes.right.map { try host.attachCommandLine(endpoint: tree.endpoint, daemon: $0, lead: leads.right) }
        } catch {
            return ControlResponse(ok: false, error: "\(name) reported a session agterm cannot address")
        }
        let workspace: Foundation.UUID
        if let existing = parent.flatMap({ localStore.workspace(forSession: $0)?.id }) {
            workspace = existing
        } else {
            switch NativeRemoteAttach.workspace(target, in: localStore) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let id): workspace = id
            }
        }
        // the origin's folder names the row (umputun/agterm#1243, #694); every pane launch here starts in home when that
        // folder does not exist on this PC
        let cwd = remote.cwd.isEmpty ? ProcessInfo.processInfo.environment["USERPROFILE"] ?? "" : remote.cwd
        guard let created = localStore.addSession(toWorkspace: workspace, cwd: cwd, command: primary, name: remote.name, wait: true,
                                                  select: select, remoteHost: name, remoteSessionID: remote.id, parentID: parent) else {
            return ControlResponse(ok: false, error: "could not create the session")
        }
        if let split {
            created.splitInitialCommand = split
            created.splitCommandWait = true
            localStore.setSplitVisibility(created.id, shown: true, axis: remote.splitAxis.flatMap(SplitAxis.init(rawValue:)) ?? .leftRight,
                                          focusesNewSplit: false)
        }
        var daemons = [created.paneIdentity: panes.left]
        ZmxLeadBook.shared.begin(leads.left, pane: created.paneIdentity)
        if let right = panes.right, let local = created.splitPaneIdentity {
            daemons[local] = right
            ZmxLeadBook.shared.begin(leads.right, pane: local)
        }
        let origin = RemoteBinding.Origin(host: name, endpoint: tree.endpoint, sessionName: remote.name)
        localStore.bindRemote(RemoteBinding(remoteSessionID: remote.id, daemonsByLocalPane: daemons, presentationVersion: tree.presentation,
                                            origin: origin, originHeadless: tree.headless == true),
                              forSession: created.id)
        log("native shell: attached \(remote.name) [\(remote.id)] from \(name) as [\(created.id)]")
        structureChanged(localStore, selectionMoved: select)
        return ControlResponse(ok: true, result: ControlResult(id: created.id.uuidString, parent: parent?.uuidString))
    }

    /// attachRemoteFromUI asks which remote to attach from, lists its sessions in `scope` in the window's picker and
    /// attaches the picked one, its companions with it when it is top-level, as macOS `attachRemote` does.
    func attachRemoteFromUI(scope: RemoteAttachScope = .all) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let name = await pickRemote(prompt: L10n.t("remote.attachWhichHost"), action: scope.action) else {
                return log("native shell: attach remote: no host picked (modal pick pending: \(pickController.modalPending))")
            }
            let hud = NativeRemoteAttachHud(host: self, session: localStore.selectedSessionID, action: scope.action) { [weak self] in
                self?.present(.notice($0))
            }
            hud.progress(L10n.t("remote.listing", ["host": name]))
            let listing = await remoteTree(name)
            guard listing.ok, let tree = listing.result?.remote else {
                log(.warn, "native shell: attach remote: \(name) listed nothing: \(listing.error ?? "no answer")")
                return hud.fail(listing.error ?? "\(name): no answer")
            }
            let attachable = NativeRemoteAttach.offered(tree)
            let sessions = scope.candidates(from: attachable)
            guard !sessions.isEmpty, sessions.count <= ControlPickItem.maxItems else {
                log("native shell: attach remote: \(name) offers \(sessions.count) session(s)")
                return hud.fail(sessions.isEmpty ? scope.emptyMessage(host: name) : "\(name) offers too many sessions")
            }
            hud.close()
            log("native shell: attach remote: picking among \(sessions.count) session(s) of \(name)")
            let items = NativeRemoteAttach.pickItems(sessions, names: attachable)
            guard let picked = await pick(items, prompt: scope.sessionPrompt(host: name), action: scope.action) else {
                return log("native shell: attach remote: no session picked (modal pick pending: \(pickController.modalPending))")
            }
            hud.progress(L10n.t("remote.attaching", ["name": picked.label ?? picked.id ?? ""]))
            guard let session = picked.id else { return hud.close() }
            let topLevel = sessions.first { $0.id == session }?.parent == nil
            let attached = await attachRemote(name, session: session, group: topLevel, workspace: nil)
            log(.outcome(attached.ok), "native shell: attach remote \(session) from \(name): \(attached.ok ? "ok" : attached.error ?? "failed")")
            if attached.ok { return hud.close() }
            // a partial group attach selected its new parent row, so the report goes there
            if let parent = attached.result?.id.flatMap(Foundation.UUID.init(uuidString:)) { hud.move(to: parent) }
            hud.fail(attached.error ?? "attach failed")
        }
    }
}
