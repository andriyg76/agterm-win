import Foundation
import agtermCore

/// SessionSidebar is what a window's native sidebar shows and does, kept off Win32 so it can be tested:
/// the root workspace's sessions at the top level, named workspaces holding theirs, companions under their session.
@MainActor
public enum SessionSidebar {
    public struct Item: Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let isWorkspace: Bool
        public let ended: Bool
        public let children: [Item]
        /// status and info are what an agent reported: the glyph at the row's edge and the line under its title.
        public let status: AgentIndicator
        public let info: SidebarInfoLine?
        /// expanded is whether the row shows its children: a folded workspace or companion group does not.
        public var expanded = true
        public var tint: SidebarTint?
        /// icon is the glyph before the row's name.
        public var icon: SidebarIcon?
        /// tip is what hovering the row always shows: a relayed session's chain.
        public var tip: String?

        public init(id: UUID, title: String, isWorkspace: Bool, ended: Bool, children: [Item], status: AgentIndicator = AgentIndicator(),
                    info: SidebarInfoLine? = nil, expanded: Bool = true, tint: SidebarTint? = nil, icon: SidebarIcon? = nil) {
            self.id = id
            self.title = title
            self.isWorkspace = isWorkspace
            self.ended = ended
            self.children = children
            self.status = status
            self.info = info
            self.expanded = expanded
            self.tint = tint
            self.icon = icon
        }
    }

    /// Label is how a row reads: its title, whether its program ended, and its agent's status and info line.
    public typealias Label = (title: String, ended: Bool, status: AgentIndicator, info: SidebarInfoLine?)

    /// items lays out `store` as a Mac's sidebar does: in the tree, the root's sessions at the top level and each
    /// workspace the focus filter shows as a row, companions under their session, folds kept; in the flagged view,
    /// the flagged sessions alone, in their saved order; a shown projection, its sessions in the tree's shape. A session a snooze hides is left out, as a Mac's outline leaves
    /// it. `label` names a session, the server catalog's way when nil.
    public static func items(_ store: AppStore, unseen: [UUID: Int] = [:], label: ((Session) -> Label)? = nil) -> [Item] {
        let name = label ?? { session in
            (catalogTitle(session, unseen: unseen), session.ended, session.agentIndicator,
             store.relayedInfo(of: session).flatMap(SidebarInfoLine.init(plain:)) ?? SidebarInfoLine(session.effectiveInfo))
        }
        let hidden = store.snoozeHiddenIDs()
        // a shown projection is a tree of its rows whatever the mode, companions under the parents it brings along
        if let projected = store.projectedSessionIDs {
            return store.displayWorkspaces.flatMap { workspace -> [Item] in
                let sessions = groupedItems(workspace.sessions.filter { projected.contains($0.id) }, store: store, name: name)
                guard !sessions.isEmpty else { return [] }
                return workspace.isRoot ? sessions : [workspaceItem(workspace, store: store, children: sessions)]
            }
        }
        if store.sidebarMode == .flagged {
            switch store.flaggedLayout {
            case .tree:
                return store.displayWorkspaces.flatMap { workspace -> [Item] in
                    let sessions = workspace.sessions.filter { $0.flagged && !hidden.contains($0.id) }
                        .map { row($0, name($0), store: store, flagged: false, children: []) }
                    guard !sessions.isEmpty else { return [] }
                    return workspace.isRoot ? sessions : [workspaceItem(workspace, store: store, children: sessions)]
                }
            case .flat, .plain:
                return store.orderedFlaggedSessions.filter { !hidden.contains($0.id) }.map { session in
                    var label = name(session)
                    if store.flaggedLayout == .flat, let workspace = store.workspace(forSession: session.id)?.name, !workspace.isEmpty {
                        label.title += " : \(workspace)"
                    }
                    return row(session, label, store: store, flagged: false, children: [])
                }
            }
        }
        return store.visibleWorkspaces.flatMap { workspace in
            let sessions = groupedItems(workspace.sessions.filter { !hidden.contains($0.id) }, store: store, name: name)
            return workspace.isRoot ? sessions : [workspaceItem(workspace, store: store, children: sessions)]
        }
    }

    private static func workspaceItem(_ workspace: Workspace, store: AppStore, children: [Item]) -> Item {
        Item(id: workspace.id, title: workspace.name, isWorkspace: true, ended: false, children: children,
             expanded: SidebarReveal.of(store).state.isOpen(workspace.id, saved: workspace.isExpanded),
             tint: workspace.tint, icon: .workspace(focused: store.focusedWorkspaceIDs.contains(workspace.id)))
    }

    private static func groupedItems(_ sessions: [Session], store: AppStore, name: (Session) -> Label) -> [Item] {
        let ids = Set(sessions.map(\.id))
        return sessions.filter { $0.parentID.map { !ids.contains($0) } ?? true }.map { parent in
            let companions = sessions.filter { $0.parentID == parent.id }.map { row($0, name($0), store: store, flagged: $0.flagged, children: []) }
            return row(parent, name(parent), store: store, flagged: parent.flagged, children: companions)
        }
    }

    private static func row(_ session: Session, _ label: Label, store: AppStore, flagged: Bool, children: [Item]) -> Item {
        var item = Item(id: session.id, title: label.title, isWorkspace: false, ended: label.ended, children: children, status: label.status,
                        info: label.info, expanded: SidebarReveal.of(store).state.isOpen(session.id, saved: session.isExpanded), tint: session.tint, icon: .session(session, in: store, flagged: flagged))
        item.tip = store.relayedChain(of: session)?.tooltip
        return item
    }

    private static func catalogTitle(_ session: Session, unseen: [UUID: Int]) -> String {
        let count = unseen[session.id] ?? 0
        let marker = count > 0 ? "● \(NotificationRules.countLabel(count)) " : ""
        return marker + (session.ended ? L10n.t("sidebar.ended", ["name": session.displayName]) : session.displayName)
    }

    public enum Launch: Equatable, Sendable {
        case command(String)
        case notice(String)
    }

    /// localTitle is a local session's sidebar label: ● while it wants attention (a bell or notification since it was
    /// last shown), with how many notifications when `unseen` counts them, and marked once its program exits.
    public nonisolated static func localTitle(_ name: String, exited: Bool, attention: Bool, unseen: Int = 0) -> String {
        let marker = unseen > 0 ? "● \(NotificationRules.countLabel(unseen)) " : attention ? "● " : ""
        return marker + (exited ? L10n.t("sidebar.exited", ["name": name]) : name)
    }

    /// selection keeps `current` while the catalog still has it, else falls to the first live session, else the first
    /// one at all, so the terminal says why there is nothing to show rather than staying blank.
    public static func selection(current: UUID?, in workspaces: [Workspace], hidden: Set<UUID> = []) -> UUID? {
        let sessions = workspaces.lazy.flatMap(\.sessions).filter { !hidden.contains($0.id) }
        if let current, sessions.contains(where: { $0.id == current }) { return current }
        return (sessions.first { !$0.ended } ?? sessions.first)?.id
    }

    /// neighbor is the session after (or before) `current` in sidebar order, wrapping around; the first one when
    /// `current` is not among them.
    public nonisolated static func neighbor(of current: UUID?, in order: [UUID], forward: Bool) -> UUID? {
        guard !order.isEmpty else { return nil }
        guard let current, let index = order.firstIndex(of: current) else { return forward ? order.first : order.last }
        return order[(index + (forward ? 1 : order.count - 1)) % order.count]
    }

    /// attentionNeighbor steps from `current` through `order` to the next session `stops` takes, wrapping and never
    /// landing on `current`: agtermCore's `SessionStep`, which attention navigation uses; nil when no other session stops it.
    public nonisolated static func attentionNeighbor(of current: UUID?, in order: [UUID], forward: Bool,
                                                     stops: (UUID) -> Bool) -> UUID? {
        SessionStep.neighbor(of: current, in: order, forward: forward, accepts: stops)
    }

    /// shownSessionIDs is the session rows `items` draws open: none under a folded workspace or companion group.
    public nonisolated static func shownSessionIDs(_ items: [Item]) -> Set<UUID> {
        var shown = Set<UUID>()
        func walk(_ item: Item) {
            if !item.isWorkspace { shown.insert(item.id) }
            if item.expanded { item.children.forEach(walk) }
        }
        items.forEach(walk)
        return shown
    }

    /// visibleNeighbor is Previous or Next Visible Session: the next row `shown` holds, wrapping, scanning from `current`
    /// even when its own row is folded away: agtermCore's `SessionStep`, as visible navigation uses it. With `current` not in `order` it
    /// is the first shown row; nil when no other row is shown.
    public nonisolated static func visibleNeighbor(of current: UUID?, in order: [UUID], shown: Set<UUID>, forward: Bool) -> UUID? {
        SessionStep.neighbor(of: current, in: order, forward: forward, startAtFirst: true, accepts: shown.contains)
    }

    /// launch is what selecting `session` runs: its attach command, or a notice where there is nothing to attach.
    /// agtermCore's placeholder for an ended or held pane is a POSIX line, with no /bin/sh to run it on Windows.
    public static func launch(for session: Session, hostLabel: String) -> Launch {
        let placeholder = session.remoteHost.map(RemoteSession.endedCommand(host:))
        guard let command = session.initialCommand else { return .notice("no pane to attach") }
        return command == placeholder ? .notice(L10n.t("sidebar.endedOn", ["host": hostLabel])) : .command(command)
    }
}
