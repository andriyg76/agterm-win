import Foundation
import agtermCore

/// NativeZmx is what `restore.mode` and the local `zmx` commands act on. NativeStructure answers them through agtermCore's
/// dispatcher, as macOS `ControlServer+RestoreMode` and `+Zmx` do.
@MainActor
public enum NativeZmx {
    public static let commands: Set<Command> = [.restoreMode, .restoreCapture, .restoreClear, .zmxList, .zmxPrune, .zmxKill, .zmxKillPane,
                                                .zmxScreen, .zmxReset, .zmxTree]

    public struct Context {
        public var store: AppStore
        /// walk is every window's pane claims, closed windows' included, so their daemons are never orphans; nil walks `store`.
        public var walk: (() -> ZmxClaimWalk)?
        /// windows is every open local window's tree, what `zmx tree` offers another machine.
        public var windows: (() -> [RemoteWindowProjection])?
        public var client: ZmxClient?
        public var decision: RestoreLaunchDecision
        public var configured: RestoreMode
        /// setConfigured saves the mode for the next launch, false when it could not.
        public var setConfigured: (RestoreMode) -> Bool
        /// resetLive answers `zmx.reset --force`; the app quits once the reply is written.
        public var resetLive: () -> ControlResponse
        public var liveReset: ControlLiveResetReadback?
        /// outdatedBefore is the launch's `ZmxBuildRecord` cutoff, which marks a `zmx list` row outdated.
        public var outdatedBefore: Date?
        /// capture fills every local pane's foreground command slot, as a clean quit does, and returns how many it read.
        public var capture: () -> Int

        public init(store: AppStore, client: ZmxClient?, decision: RestoreLaunchDecision, configured: RestoreMode,
                    setConfigured: @escaping (RestoreMode) -> Bool,
                    resetLive: @escaping () -> ControlResponse = { WindowsLiveReset.response(.refused(.notLive)) },
                    liveReset: ControlLiveResetReadback? = nil, outdatedBefore: Date? = nil, capture: @escaping () -> Int = { 0 }) {
            self.store = store
            self.capture = capture
            self.client = client
            self.decision = decision
            self.configured = configured
            self.setConfigured = setConfigured
            self.resetLive = resetLive
            self.liveReset = liveReset
            self.outdatedBefore = outdatedBefore
        }
    }

    public static func dispatch(_ request: ControlRequest, context: Context) async -> ControlResponse {
        await ControlDispatcher(actions: NativeStructure(store: context.store, zmx: context)).dispatch(request)
            ?? ControlResponse(ok: false, error: "\(request.cmd.rawValue) is not supported on Windows")
    }

    static let unavailable = "zmx is unavailable in this instance"
    static let incompleteInventory = "the pane inventory is incomplete or has conflicting owners, so no daemon can be safely pruned"

    /// claims walks a local window as `WindowLibrary.paneClaims` walks a Mac window.
    public static func claims(_ store: AppStore, window: UUID = LocalWindow.id, name: String? = nil,
                              state: ZmxOwnerWindowState = .open) -> ZmxClaimWalk {
        struct Site {
            let workspace: (id: UUID, name: String)
            let session: Session
            let pendingClose: Bool
        }
        var sites = store.workspaces.flatMap { workspace in
            workspace.sessions.map { Site(workspace: (workspace.id, workspace.name), session: $0, pendingClose: false) }
        }
        sites += store.pendingCloseMembers().map {
            Site(workspace: ($0.workspaceID, $0.workspaceName), session: $0.session, pendingClose: true)
        }
        var claims: [ZmxPaneClaim] = []
        var complete = true
        for site in sites where !site.session.locallyManagedPaneIdentities.isEmpty {
            func claim(_ pane: ZmxPaneRole, _ identity: UUID) -> ZmxPaneClaim {
                ZmxPaneClaim(paneIdentity: identity, pane: pane, pendingClose: site.pendingClose, windowID: window, windowName: name,
                             windowState: state, workspaceID: site.workspace.id, workspaceName: site.workspace.name,
                             sessionID: site.session.id, sessionName: site.session.displayName)
            }
            claims.append(claim(.left, site.session.paneIdentity))
            if site.session.hasSplit {
                if let split = site.session.splitPaneIdentity { claims.append(claim(.right, split)) } else { complete = false }
            }
        }
        // a window whose saved file did not read has panes no store lists, so its walk is never a complete inventory
        if LocalWindow.problems[window] != nil { complete = false }
        return ZmxClaimWalk(claims: claims, complete: complete)
    }
}

/// The zmx requirements; `zmx` is set only for NativeZmx's commands.
extension NativeStructure {
    // a structure command's dispatcher never reaches these; were one to, it answers as an instance without zmx
    var zmx: NativeZmx.Context {
        zmxContext ?? NativeZmx.Context(store: store, client: nil, decision: RestoreMode.none.launchDecision(liveUnavailableReason: nil),
                                        configured: .none, setConfigured: { _ in false })
    }

    // MARK: restore.mode

    public func readRestoreMode() -> ControlResponse {
        ControlResponse(ok: true, result: ControlResult(restore: restoreStatus(configured: zmx.configured)))
    }

    /// setRestoreMode saves the mode for the next launch; this process keeps the one it started with.
    public func setRestoreMode(_ mode: RestoreMode) -> ControlResponse {
        guard zmx.setConfigured(mode) else {
            return ControlResponse(ok: false, error: "could not save the restore mode; settings keep \(zmx.configured.rawValue)")
        }
        return ControlResponse(ok: true, result: ControlResult(restore: restoreStatus(configured: mode)))
    }

    /// captureRestoreCommands fills the slots a clean quit fills and saves them, so an exit that never quits cleanly
    /// still re-runs; it refuses outside Re-run commands, with the Mac's text.
    public func captureRestoreCommands() -> ControlResponse {
        guard zmx.configured == .rerun else {
            return ControlResponse(ok: false, error: "restore.capture requires rerun mode; configured restore mode is \(zmx.configured.rawValue)")
        }
        let captured = zmx.capture()
        let panes = "\(captured) pane\(captured == 1 ? "" : "s")"
        guard zmx.store.saveChecked() else {
            return ControlResponse(ok: false, error: "captured \(panes) but the window's save failed; it keeps the argv in memory until it saves")
        }
        var result = ControlResult(count: captured)
        result.text = "captured \(panes)"
        return ControlResponse(ok: true, result: result)
    }

    /// clearRestoreCommands drops every captured command, the pending ones a launch has not replayed yet included,
    /// and saves, so the next launch starts plain shells.
    public func clearRestoreCommands() -> ControlResponse {
        for session in zmx.store.workspaces.flatMap(\.sessions) { session.clearCapturedForegroundCommands() }
        guard zmx.store.saveChecked() else {
            return ControlResponse(ok: false, error: "cleared every pane but the window's save failed; it keeps its captured commands on disk until it saves")
        }
        return ControlResponse(ok: true)
    }

    func restoreStatus(configured: RestoreMode) -> ControlRestoreStatus {
        ControlRestoreStatus(configured: configured, requestedAtLaunch: zmx.decision.requested, active: zmx.decision.active,
                             unavailableReason: zmx.decision.liveUnavailableReason)
    }

    // MARK: zmx

    public func listZmxDaemons() -> ControlResponse {
        guard let client = zmx.client else { return ControlResponse(ok: false, error: NativeZmx.unavailable) }
        guard let observed = client.listSessions() else { return ControlResponse(ok: false, error: "could not read the zmx session list") }
        let walk = zmx.walk?() ?? NativeZmx.claims(zmx.store)
        let result = ZmxInventory.join(observed: observed, claims: walk.claims, inventoryComplete: walk.complete)
        let inventory = ControlZmxInventory(restore: restoreStatus(configured: zmx.configured), result: result, endpoint: client.endpoint,
                                            liveReset: zmx.liveReset, outdatedBefore: zmx.outdatedBefore)
        return ControlResponse(ok: true, result: ControlResult(zmx: inventory))
    }

    public func resetLiveSessions() -> ControlResponse { zmx.resetLive() }

    /// remoteTree answers `zmx tree` with no host, as agterm-linux `localAttachableSessions` does: what a Mac's
    /// `zmx tree HOST` runs here over ssh. With a host, the `attach` host reads that remote's tree (#380).
    ///
    /// Each daemon is listed by its portable `daemonName(for:)`, since a Mac's `attachCommand` refuses agterm-win's
    /// opaque local names; `agterm-sh.exe` maps it back when the attach arrives.
    public func remoteTree(host: String?) async -> ControlResponse {
        if let host {
            guard let attach else { return ControlResponse(ok: false, error: "zmx.tree with a host is not supported here") }
            return await attach.remoteTree(host)
        }
        guard let client = zmx.client else { return ControlResponse(ok: false, error: NativeZmx.unavailable) }
        guard let observed = client.listSessions() else { return ControlResponse(ok: false, error: "could not read the zmx session list") }
        let walk = zmx.walk?() ?? NativeZmx.claims(zmx.store)
        var daemons: [String: [String: String]] = [:]
        for row in ZmxInventory.join(observed: observed, claims: walk.claims, inventoryComplete: walk.complete).rows
        where row.state == .claimed && row.observation == .running {
            guard let claim = row.claim else { continue }
            daemons[claim.sessionID.uuidString, default: [:]][claim.pane.rawValue] = ZmxSupport.daemonName(for: claim.paneIdentity)
        }
        let tree = RemoteTreeMerger.candidates(windows: zmx.windows?() ?? [], daemons: daemons, endpoint: client.endpoint)
        return ControlResponse(ok: true, result: ControlResult(remote: tree))
    }

    public func pruneZmxDaemons() -> ControlResponse {
        guard let client = zmx.client else { return ControlResponse(ok: false, error: NativeZmx.unavailable) }
        guard let observed = client.listSessions() else { return ControlResponse(ok: false, error: "could not read the zmx session list") }
        let walk = zmx.walk?() ?? NativeZmx.claims(zmx.store)
        let inventory = ZmxInventory.join(observed: observed, claims: walk.claims, inventoryComplete: walk.complete)
        guard let candidates = ZmxPrunePolicy.namesToPrune(inventory) else {
            return ControlResponse(ok: false, error: NativeZmx.incompleteInventory)
        }
        guard !candidates.isEmpty else { return ControlResponse(ok: true, result: ControlResult(text: "no orphan daemons", affected: 0)) }
        guard let recheck = client.listSessions() else {
            return ControlResponse(ok: false, error: "could not re-read the zmx session list before pruning")
        }
        let stillDetached = Set(recheck.filter { $0.clients == 0 }.map(\.name))
        let names = candidates.filter { stillDetached.contains($0) }
        guard !names.isEmpty else {
            return ControlResponse(ok: true, result: ControlResult(text: "no orphan daemons left to prune", affected: 0))
        }
        let outcomes = client.killObservedOrphan(names: names)
        let killed = outcomes.filter { $0.value == .killed }.count
        return ControlResponse(ok: true, result: ControlResult(text: Self.pruneReport(outcomes), affected: killed))
    }

    static func pruneReport(_ outcomes: [String: ZmxKillOutcome]) -> String {
        outcomes.keys.sorted().map { name in
            switch outcomes[name] {
            case .killed: "killed \(name)"
            case .staleSocket: "\(name): cleaned up a stale socket, the daemon may still be running"
            case .failed(let reason): "\(name): not killed (\(reason))"
            case nil: "\(name): no result"
            }
        }
        .joined(separator: "; ")
    }

    public func readZmxScreen(name: String, fullBuffer: Bool, lines: Int?) -> ControlResponse {
        guard let client = zmx.client else { return ControlResponse(ok: false, error: NativeZmx.unavailable) }
        guard let screen = client.screen(name: name, all: fullBuffer) else {
            return ControlResponse(ok: false, error: "could not read the zmx screen of \(name)")
        }
        return ControlResponse(ok: true, result: ControlResult(text: lines.map(screen.lastLines) ?? screen.text))
    }

    public func killZmxDaemon(target: String, window: String?, pane: ZmxPaneRole) -> ControlResponse {
        kill(target: target, window: window, pane: pane, pinned: nil)
    }

    public func killZmxPane(target: String, window: String?, pane: ZmxPaneRole, paneID: String) -> ControlResponse {
        kill(target: target, window: window, pane: pane, pinned: paneID)
    }

    private func kill(target: String, window: String?, pane: ZmxPaneRole, pinned: String?) -> ControlResponse {
        guard let client = zmx.client else { return ControlResponse(ok: false, error: NativeZmx.unavailable) }
        guard target != "active" else { return ControlResponse(ok: false, error: "zmx.kill needs a session id; 'active' is not accepted") }
        guard window != "active" else { return ControlResponse(ok: false, error: "zmx.kill needs a window id; 'active' is not accepted") }
        guard let observed = client.listSessions() else { return ControlResponse(ok: false, error: "could not read the zmx session list") }
        let walk = zmx.walk?() ?? NativeZmx.claims(zmx.store)
        let inventory = ZmxInventory.join(observed: observed, claims: walk.claims, inventoryComplete: walk.complete)
        var owned = inventory.rows.filter { $0.claim?.pane == pane }
        if let window, !window.isEmpty {
            let windows = Array(Set(walk.claims.map(\.windowID)))
            guard case .resolved(let windowID) = ControlResolve.resolve(window, candidates: windows, active: nil) else {
                return ControlResponse(ok: false, error: "no such window: \(window)")
            }
            owned = owned.filter { $0.claim?.windowID == windowID }
        }
        guard case .resolved(let sessionID) = ControlResolve.resolve(target, candidates: owned.compactMap { $0.claim?.sessionID }, active: nil),
              let row = owned.first(where: { $0.claim?.sessionID == sessionID }), let claim = row.claim else {
            return ControlResponse(ok: false, error: "no \(pane.rawValue) pane daemon for session \(target)")
        }
        if let refusal = Self.killRefusal(row) { return ControlResponse(ok: false, error: refusal) }
        if let pinned, let refusal = ZmxPaneRole.pinRefusal(pinned, identity: claim.paneIdentity, pane: pane) {
            return ControlResponse(ok: false, error: refusal)
        }
        switch client.killConfirmed(name: row.daemon) {
        case .killed: break
        case .staleSocket:
            return ControlResponse(ok: false, error: "\(row.daemon) did not confirm the kill; zmx cleaned up a stale socket and the daemon may still be running")
        case .failed(let reason):
            return ControlResponse(ok: false, error: "could not kill \(row.daemon): \(reason)")
        }
        // the pane's attach client exits with its daemon, and that exit closes or ends the pane as any exit does
        return ControlResponse(ok: true, result: ControlResult(id: claim.sessionID.uuidString, text: "killed \(row.daemon)", pane: claim.pane.rawValue))
    }

    static func killRefusal(_ row: ZmxInventoryRow) -> String? {
        switch row.observation {
        case .absent: return "\(row.daemon) is not running"
        case .unreadable: return "\(row.daemon) is unreadable; killing it could orphan a live daemon"
        case .running: break
        }
        switch row.state {
        case .claimed: return nil
        case .pendingClose: return "\(row.daemon) belongs to a session waiting out its undo window"
        case .unknown, .conflicted: return NativeZmx.incompleteInventory
        case .orphan, .foreign: return "\(row.daemon) is not claimed by that pane"
        }
    }
}

extension NativeStructure {
    public func attachRemoteSession(host: String, session: String, window _: String?, workspace: ControlAttachWorkspace?) async -> ControlResponse {
        guard let attach else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach")) }
        return await attach.attachRemote(host, session: session, group: false, workspace: workspace)
    }

    public func attachRemoteGroup(host: String, session: String, window _: String?, workspace: ControlAttachWorkspace?) async -> ControlResponse {
        guard let attach else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach.group")) }
        return await attach.attachRemote(host, session: session, group: true, workspace: workspace)
    }
}
