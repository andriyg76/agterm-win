import Foundation

/// Positive-only overlay over persisted `Workspace.isExpanded`: selecting a session inside a collapsed workspace shows
/// its rows without a store write. The gate reveals once per selection change, so a status or title resync never
/// reopens a workspace the user collapsed while its session stayed selected. Flagged mode follows macOS's flat
/// outline: a listed selection advances the gate with no owner to reveal and an unlisted one clears it, so a fold
/// survives a flagged round trip.
public struct SidebarRevealState: Sendable {
    public private(set) var transientlyExpandedWorkspaceIDs: Set<UUID> = []
    public private(set) var lastRevealedSelection: UUID?

    public init() {}

    /// syncedExpansion is the one derivation of what the sidebar shows expanded, run once per sync pass. Every step
    /// is idempotent, so a second call in the same pass changes nothing.
    @MainActor
    public mutating func syncedExpansion(store: AppStore) -> Set<UUID> {
        if !transientlyExpandedWorkspaceIDs.isEmpty {
            transientlyExpandedWorkspaceIDs.formIntersection(store.workspaces.map(\.id))
        }
        let selected = store.selectedSessionID
        switch store.sidebarMode {
        case .tree:
            revealIfSelectionChanged(selected: selected, owner: selected.flatMap { store.workspace(forSession: $0)?.id })
        case .flagged:
            lastRevealedSelection = selected.flatMap { id in store.flaggedSessions.contains { $0.id == id } ? id : nil }
        }
        return effectiveExpandedIDs(workspaces: store.workspaces)
    }

    public mutating func revealIfSelectionChanged(selected: UUID?, owner: UUID?) {
        guard let selected else {
            lastRevealedSelection = nil
            return
        }
        guard let owner, selected != lastRevealedSelection else { return }
        transientlyExpandedWorkspaceIDs.insert(owner)
        lastRevealedSelection = selected
    }

    public mutating func clearTransient(_ id: UUID) {
        transientlyExpandedWorkspaceIDs.remove(id)
    }

    public mutating func clearAllTransient() {
        transientlyExpandedWorkspaceIDs.removeAll()
    }

    @MainActor
    public func effectiveExpandedIDs(workspaces: [Workspace]) -> Set<UUID> {
        Set(workspaces.lazy.filter { $0.isExpanded || transientlyExpandedWorkspaceIDs.contains($0.id) }.map(\.id))
    }

    // MARK: fold-back

    // A host that folds a revealed group back once the selection leaves it, as macOS does (1a92e70ad, df6f272f5), reveals
    // through `reveal(_:in:)` and asks `left(_:holdsSelection:)` what to fold; `AppStore.leftRevealedGroupIDs` owns the rule.

    /// transientlyExpandedParentIDs are the folded parent sessions shown open for a selected companion.
    public private(set) var transientlyExpandedParentIDs: Set<UUID> = []
    private var place: Place?

    private struct Place: Sendable {
        var session: UUID
        var workspace: UUID?
        var parent: UUID?
    }

    /// revealed is every group shown open beyond its saved fold.
    public var revealed: Set<UUID> { transientlyExpandedWorkspaceIDs.union(transientlyExpandedParentIDs) }

    /// isOpen is whether the sidebar shows group `id` open: saved open, or revealed.
    public func isOpen(_ id: UUID, saved: Bool) -> Bool { saved || revealed.contains(id) }

    /// reveal opens the folded workspace and parent holding session `id` in the tree, unless a `--no-reveal` select chose
    /// it; true when one opened.
    @MainActor @discardableResult
    public mutating func reveal(_ id: UUID, in store: AppStore) -> Bool {
        guard let session = store.session(withID: id) else { return false }
        let workspace = store.workspace(forSession: id)
        place = Place(session: id, workspace: workspace?.id, parent: session.parentID)
        lastRevealedSelection = id
        // the flagged list shows no groups, so a selection there opens none for the tree to show later
        guard store.sidebarMode == .tree, !store.suppressesReveal(of: id) else { return false }
        let before = revealed
        if let workspace, !workspace.isRoot, !workspace.isExpanded { transientlyExpandedWorkspaceIDs.insert(workspace.id) }
        if let parent = session.parentID.flatMap(store.session(withID:)), !parent.isExpanded { transientlyExpandedParentIDs.insert(parent.id) }
        return revealed != before
    }

    /// open shows workspace `id` open without saving it, when it is folded.
    @MainActor
    public mutating func open(_ id: UUID, in store: AppStore) {
        guard let workspace = store.workspaces.first(where: { $0.id == id }), !workspace.isRoot, !workspace.isExpanded else { return }
        transientlyExpandedWorkspaceIDs.insert(id)
    }

    /// placed records where session `id` sits without revealing it, for a `--no-reveal` select.
    @MainActor
    public mutating func placed(_ id: UUID, in store: AppStore) {
        place = Place(session: id, workspace: store.workspace(forSession: id)?.id, parent: store.session(withID: id)?.parentID)
        lastRevealedSelection = id
    }

    /// moved is whether the selected session `id` sits elsewhere than when it was last revealed or placed: another
    /// workspace or parent, or it never was.
    @MainActor
    public func moved(_ id: UUID, in store: AppStore) -> Bool {
        guard let place, place.session == id else { return true }
        return place.workspace != store.workspace(forSession: id)?.id || place.parent != store.session(withID: id)?.parentID
    }

    /// note tells `store` what the sidebar shows open, which `leftRevealedGroupIDs` and the visible steps read; a host
    /// showing a sidebar calls it before either.
    @MainActor
    public mutating func note(_ store: AppStore) {
        transientlyExpandedWorkspaceIDs.formIntersection(store.workspaces.map(\.id))
        transientlyExpandedParentIDs.formIntersection(store.workspaces.flatMap(\.sessions).map(\.id))
        store.noteSidebarExpansion(Set(store.workspaces.filter { isOpen($0.id, saved: $0.isExpanded) }.map(\.id)))
        store.noteSidebarParentExpansion(Set(store.workspaces.flatMap(\.sessions).filter { isOpen($0.id, saved: $0.isExpanded) }.map(\.id)))
    }

    /// left is the revealed groups to fold now: those `store` says the selection left, or all of them when the selection
    /// is in another store of the window.
    @MainActor
    public mutating func left(_ store: AppStore, holdsSelection: Bool) -> Set<UUID> {
        note(store)
        return holdsSelection ? revealed.intersection(store.leftRevealedGroupIDs) : revealed
    }

    /// fold closes `groups`; true when one was open.
    @discardableResult
    public mutating func fold(_ groups: Set<UUID>) -> Bool {
        let before = revealed
        transientlyExpandedWorkspaceIDs.subtract(groups)
        transientlyExpandedParentIDs.subtract(groups)
        return revealed != before
    }
}
