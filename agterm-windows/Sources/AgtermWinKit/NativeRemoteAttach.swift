import Foundation
import agtermCore

/// NativeRemoteAttach is the host-free part of Session ▸ Remote ▸ Attach Remote… and `zmx attach`, ported from macOS
/// `AppActions+RemoteAttach` and agterm-linux `attachRemoteSession`/`attachRemoteGroup`. agterm-win reaches only
/// `remotes.conf` remotes, so a host is one of those names.
public enum NativeRemoteAttach {
    /// Pane commands of one remote session: the daemon each local pane attaches to.
    /// Failure is a refusal worded for the caller, as the control reply carries it.
    public struct Failure: Error, Equatable {
        public let message: String
    }

    public struct Panes: Equatable, Sendable {
        public let left: String
        public let right: String?

        public init(left: String, right: String?) {
            self.left = left
            self.right = right
        }
    }

    /// panes maps a remote session's panes to the local primary and split; nil when the host reported a pane agterm
    /// cannot address or no primary, as agterm-linux refuses.
    public static func panes(_ session: ControlRemoteSession) -> Panes? {
        var byRole: [ZmxPaneRole: String] = [:]
        for pane in session.panes {
            guard let role = ZmxPaneRole(controlName: pane.pane), role != .scratch, byRole[role] == nil else { return nil }
            byRole[role] = pane.daemon
        }
        guard let left = byRole[.left] else { return nil }
        return Panes(left: left, right: byRole[.right])
    }

    /// offered are the sessions the picker lists: a page companion attaches only under its parent's row, which the
    /// picker has no place for.
    public static func offered(_ tree: ControlRemoteTree) -> [ControlRemoteSession] {
        tree.sessions.filter { $0.content == nil || $0.parent == nil }
    }

    /// pickItems labels each offered session as macOS `remotePickItem` does: a companion `parent › name`, the subtitle
    /// its place, context, folder and programs, and the status glyph its agent set. A companion's parent is named from
    /// `names`, which holds the parent even when a scope left it out.
    public static func pickItems(_ sessions: [ControlRemoteSession], names offered: [ControlRemoteSession]? = nil) -> [ControlPickItem] {
        let names = Dictionary((offered ?? sessions).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return sessions.map { pickItem($0, parentName: $0.parent.flatMap { names[$0] }) }
    }

    static func pickItem(_ session: ControlRemoteSession, parentName: String?) -> ControlPickItem {
        let programs = session.panes.compactMap { $0.foreground?.first.map { ($0 as NSString).lastPathComponent } }
        let parts = [session.placeLabel, session.context ?? "", session.cwd, programs.joined(separator: " | ")]
        return ControlPickItem(id: session.id, label: parentName.map { "\($0) › \(session.name)" } ?? session.name,
                               subtitle: parts.filter { !$0.isEmpty }.joined(separator: "  ·  "),
                               status: session.status, statusColor: session.statusColor, statusShape: session.statusShape)
    }

    /// workspace is where an attached top-level row goes, as agterm-linux `attachWorkspace` resolves it: the current
    /// workspace, an id, or a name, created when asked.
    @MainActor
    public static func workspace(_ target: ControlAttachWorkspace?, in store: AppStore) -> Result<UUID, Failure> {
        switch target {
        case nil:
            guard let id = store.currentWorkspaceID else { return .failure(Failure(message: "no window to attach into")) }
            return .success(id)
        case .id(let raw):
            switch store.resolveWorkspaceTarget(raw) {
            case .resolved(let id): return .success(id)
            case let resolution:
                return .failure(Failure(message: ControlResolve.errorMessage(noun: "workspace", target: raw, resolution: resolution)))
            }
        case .name(let name, let create):
            if let found = store.workspace(named: name) { return .success(found.id) }
            guard create else {
                return .failure(Failure(message: "no workspace named \"\(name)\" (pass --create-workspace to add it)"))
            }
            guard let created = store.ensureWorkspace(named: name) else {
                return .failure(Failure(message: "the workspace to attach into could not be created"))
            }
            return .success(created.id)
        }
    }

    /// members are a group parent's companions: the list the host sent, else the sessions naming it as parent.
    public static func members(of parent: ControlRemoteSession, in tree: ControlRemoteTree) -> [ControlRemoteMember] {
        parent.companions ?? tree.sessions.filter { $0.parent == parent.id }.map { ControlRemoteMember(id: $0.id, name: $0.name) }
    }

    /// groupResponse reports a group attach as agterm-linux does: the parent row's id, each companion's outcome, and a
    /// failure naming what did not attach while the parent row stays.
    public static func groupResponse(parent: UUID, remote: ControlRemoteSession, members: [ControlRemoteMember],
                                     outcomes: [ControlRemoteGroupMember], parentRemains: Bool) -> ControlResponse {
        let result = ControlResult(id: parent.uuidString,
                                   remoteGroup: ControlRemoteGroup(membershipKnown: remote.companions != nil, companions: outcomes))
        let missing = zip(members, outcomes).filter { $0.1.id == nil }
        if !parentRemains, !members.isEmpty {
            let names = missing.map(\.0.name).joined(separator: ", ")
            return ControlResponse(ok: false, result: result, error: "parent row \(parent.uuidString) was closed"
                + (names.isEmpty ? "" : "; not attached: \(names)"))
        }
        guard !missing.isEmpty else { return ControlResponse(ok: true, result: result) }
        let reasons = missing.map { "\($0.0.name) (\($0.1.error ?? "not attached"))" }.joined(separator: ", ")
        // a companion the host does not list is often one whose split is hidden there (umputun/agterm#1243, #694)
        let hint = missing.contains { $0.1.error?.hasPrefix(unavailablePrefix) == true }
            ? "; if a split is hidden there, show it and attach that companion on its own" : ""
        return ControlResponse(ok: false, result: result, error: "kept \(remote.name) (\(parent.uuidString)) and "
            + "\(outcomes.count - missing.count) companion(s); not attached: \(reasons)\(hint)")
    }


    /// unavailable is a group member's error when its host does not list it as attachable.
    public static func unavailable(on host: String) -> String { unavailablePrefix + host }
    static let unavailablePrefix = "unavailable on "

    public static let errorSeconds: Double = 5
    /// progressSeconds makes a progress panel timed, so a soft-closed session drops it.
    public static let progressSeconds: Double = 30
    /// pasteSeconds is a paste's: its copy may run for minutes and closes the panel itself (upstream 82f4ca2b6).
    public static let pasteSeconds: Double = 600
}

/// NativeRemoteAttachHud owns an attach's progress and error panels over a local session, as macOS `RemoteAttachHud`:
/// it opens a panel only into a slot that is empty, holds its own panel, or holds an error panel an earlier one left,
/// and a failure it cannot show goes to `notify`.
@MainActor
public final class NativeRemoteAttachHud {
    private let host: NativeControlHost
    private var session: UUID?
    private let action: String
    private let progressSeconds: Double
    private let notify: (String) -> Void
    private var owned: Int?
    private static var failed: [UUID: Int] = [:]

    public init(host: NativeControlHost, session: UUID?, action: String = "Attach Remote",
                progressSeconds: Double = NativeRemoteAttach.progressSeconds, notify: @escaping (String) -> Void) {
        self.host = host
        self.session = session
        self.action = action
        self.progressSeconds = progressSeconds
        self.notify = notify
    }

    /// paste is a paste's panel, timed by `pasteSeconds`.
    public static func paste(host: NativeControlHost, session: UUID?, notify: @escaping (String) -> Void) -> NativeRemoteAttachHud {
        NativeRemoteAttachHud(host: host, session: session, action: "Paste", progressSeconds: NativeRemoteAttach.pasteSeconds, notify: notify)
    }

    public func progress(_ text: String) {
        open(HudSpec(message: message(text), spinner: .bar, hideAfter: progressSeconds), error: false)
    }

    public func close() {
        guard let session, let owned, generation(session) == owned else { return }
        _ = structure.closeHud(session.uuidString, window: nil)
        self.owned = nil
    }

    /// move closes the panel this attach owns and points later ones at `session`.
    public func move(to session: UUID) {
        close()
        self.session = session
        owned = nil
    }

    public func fail(_ text: String) {
        if open(HudSpec(message: message(text), hideAfter: NativeRemoteAttach.errorSeconds), error: true) { return }
        close()
        notify(message(text))
    }

    private var structure: NativeStructure { NativeStructure(store: host.localStore, huds: host) }

    private func generation(_ session: UUID) -> Int? {
        // a server session's panel is in its catalog's store, which is where closing it looks too
        guard let row = host.hudStore(session)?.session(withID: session), row.hudActive else { return nil }
        return row.overlaySlotGeneration
    }

    @discardableResult
    private func open(_ spec: HudSpec, error: Bool) -> Bool {
        guard let session else { return false }
        if let showing = generation(session), showing != owned, showing != Self.failed[session] { return false }
        let reply = owned != nil && generation(session) == owned
            ? structure.updateHud(session.uuidString, window: nil, spec: spec)
            : structure.openHud(session.uuidString, window: nil, spec: spec)
        guard reply.ok else { return false }
        owned = generation(session)
        Self.failed[session] = error ? owned : nil
        return true
    }

    /// remote text is cleaned and capped as the dispatcher would.
    private func message(_ text: String) -> String { CommandFailure.message(name: action, reason: text) }
}
