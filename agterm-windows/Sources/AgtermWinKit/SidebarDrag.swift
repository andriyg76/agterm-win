import Foundation
import agtermCore

/// SidebarDrag decides what a sidebar drag does, as the Mac's sidebar drop rules do: which indicator a row shows under
/// the pointer, and the control commands a drop sends. Both rows belong to one tree; the shell refuses a drag between trees.
public enum SidebarDrag {
    /// Zone is where over a row the pointer is: its top third drops before it, its middle on it, its bottom third after it.
    public enum Zone: Int32, Sendable {
        case before = 0, on = 1, after = 2
    }

    public enum Row: Equatable, Sendable {
        case session(UUID)
        case workspace(UUID)
    }

    /// Step is one control command a drop sends; a workspace moved several places sends one step per place.
    public struct Step: Equatable, Sendable {
        public let cmd: Command
        public let target: UUID
        public var mode: String?
        public var workspace: UUID?
        public var parent: UUID?
        public var index: Int?
        public var before: UUID?
        public var after: UUID?
        public var to: String?

        init(_ cmd: Command, _ target: UUID) {
            self.cmd = cmd
            self.target = target
        }

        public var args: ControlArgs {
            var args = ControlArgs()
            args.mode = mode
            args.workspace = workspace?.uuidString
            args.parent = parent?.uuidString
            args.index = index
            args.before = before?.uuidString
            args.after = after?.uuidString
            args.to = to
            return args
        }
    }

    /// Plan is the indicator to show and what the drop sends; nil refuses the drop.
    public struct Plan: Equatable, Sendable {
        public let zone: Zone
        public let steps: [Step]
    }

    @MainActor
    public static func plan(_ store: AppStore, dragging source: Row, over target: Row, zone: Zone) -> Plan? {
        guard source != target else { return nil }
        switch (source, target) {
        case (.workspace(let id), .workspace(let over)): return store.showsOrdinaryTree ? workspace(store, id, over: over, zone: zone) : nil
        case (.workspace, .session): return nil
        case (.session(let id), _) where store.activeProjection == nil && store.sidebarMode == .flagged && store.flaggedLayout != .tree:
            guard case .session(let over) = target else { return nil }
            return flagged(id, over: over, zone: zone)
        case (.session(let id), .workspace(let over)):
            guard let session = store.session(withID: id) else { return nil }
            if session.parentID != nil {
                guard case .success = store.canPromoteCompanion(id, to: .workspace(over, slot: nil)) else { return nil }
                var step = Step(.sessionCompanionPromote, id)
                step.workspace = over
                return Plan(zone: .on, steps: [step])
            }
            guard store.canMoveSessions([id], toWorkspace: over),
                  store.workspaces.first(where: { $0.id == over })?.sessions.last(where: { $0.parentID == nil })?.id != id else { return nil }
            var step = Step(.sessionMove, id)
            step.workspace = over
            return Plan(zone: .on, steps: [step])
        case (.session(let id), .session(let over)):
            guard let session = store.session(withID: id), let row = store.session(withID: over) else { return nil }
            let nests = store.showsOrdinaryTree
            return session.parentID == nil ? topLevel(store, session, over: row, zone: zone, nests: nests)
                : companion(store, session, over: row, zone: zone, nests: nests)
        }
    }

    /// plan for several marked rows, as the Mac's sidebar drops a multi-selection (umputun/agterm#1227), in the ordinary
    /// tree only. On the middle of a top-level row they nest, first in its group in sidebar order, a top-level one with its
    /// companions; every one is top-level or every one a companion. Otherwise top-level sessions move together beside a
    /// top-level row or into a workspace, and companions become top-level there. Each step moves one row, after the reply
    /// to the one before, so a row attached from another host goes to its origin in its turn.
    @MainActor
    public static func plan(_ store: AppStore, dragging sessions: [UUID], over target: Row, zone: Zone) -> Plan? {
        let unique = Set(sessions)
        guard let first = sessions.first else { return nil }
        guard unique.count > 1 else { return plan(store, dragging: .session(first), over: target, zone: zone) }
        guard store.showsOrdinaryTree else { return nil }
        let ids = store.displayWorkspaces.flatMap(\.sessions).map(\.id).filter { unique.contains($0) }
        guard ids.count == unique.count else { return nil }
        let companions = ids.map { store.session(withID: $0)?.parentID != nil }
        guard Set(companions).count == 1 else { return nil }
        let together = companions[0] ? promoted : moved
        switch target {
        case .workspace(let workspace):
            return together(store, ids, .workspace(workspace, slot: nil), .on)
        case .session(let over):
            guard !unique.contains(over), let row = store.session(withID: over) else { return nil }
            if row.parentID == nil, zone == .on { return nested(store, ids, under: over) }
            guard let slot = gap(store, row, zone: zone), !unique.contains(row.parentID ?? row.id) || zone == .before else { return nil }
            return together(store, ids, slot.placement, slot.shown)
        }
    }

    // the top-level slot a drop beside `row` names: before a top-level row, after one with no open group (a folded one's
    // group ends at its last companion), or after the last companion of an open group
    @MainActor
    private static func gap(_ store: AppStore, _ row: Session, zone: Zone) -> (placement: CompanionPromotion, shown: Zone)? {
        let parent = row.parentID ?? row.id
        let group = store.companions(of: parent)
        if row.parentID != nil {
            guard zone == .after, group.last?.id == row.id else { return nil }
            return (.beside(parent, after: true), .after)
        }
        switch zone {
        case .before: return (.beside(row.id, after: false), .before)
        case .after:
            guard group.isEmpty || !row.isExpanded else { return nil }
            return (.beside(row.id, after: true), .after)
        case .on: return nil
        }
    }

    // several top-level sessions, each with its companions, nested under `parent` in order: sent last first, each at the
    // top of the group, so they land in sidebar order whatever the server counts in each group
    @MainActor
    private static func nested(_ store: AppStore, _ ids: [UUID], under parent: UUID) -> Plan? {
        guard store.companions(of: parent).prefix(ids.count).map(\.id) != ids,
              ids.allSatisfy({ if case .success = store.canMoveCompanion($0, under: parent) { true } else { false } }) else { return nil }
        let steps = ids.reversed().map { id in
            var step = Step(.sessionCompanionMove, id)
            step.parent = parent
            step.index = 0
            return step
        }
        return Plan(zone: .on, steps: steps)
    }

    // top-level sessions moved together: the first to the slot, each next one right after the one before
    @MainActor
    private static func moved(_ store: AppStore, _ ids: [UUID], _ placement: CompanionPromotion, _ shown: Zone) -> Plan? {
        var steps: [Step] = []
        for (index, id) in ids.enumerated() {
            var step = Step(.sessionMove, id)
            if index > 0 {
                step.after = ids[index - 1]
            } else {
                switch placement {
                case .workspace(let workspace, _):
                    guard store.canMoveSessions(ids, toWorkspace: workspace) else { return nil }
                    step.workspace = workspace
                case .beside(let anchor, let after):
                    // an index keeps rows already in that workspace, which a reorder moves too
                    guard let workspace = store.workspace(forSession: anchor)?.id,
                          store.canMoveSessions(ids, toWorkspace: workspace, at: 0) else { return nil }
                    // a folded group's gap is after its last companion, where `session move --after` puts a top-level row
                    let last = after ? store.companions(of: anchor).last?.id ?? anchor : anchor
                    if after { step.after = last } else { step.before = last }
                case .afterOwnGroup: return nil
                }
            }
            steps.append(step)
        }
        return Plan(zone: shown, steps: steps)
    }

    // companions made top-level sessions together, in order: each lands before the same top-level row, or at the end
    @MainActor
    private static func promoted(_ store: AppStore, _ ids: [UUID], _ placement: CompanionPromotion, _ shown: Zone) -> Plan? {
        var landing = placement
        if case .beside(let anchor, after: true) = placement, let workspace = store.workspace(forSession: anchor) {
            let roots = workspace.sessions.filter { $0.parentID == nil }.map(\.id)
            guard let at = roots.firstIndex(of: anchor) else { return nil }
            landing = store.promotionAnchor(inWorkspace: workspace.id, slot: at + 1)
        }
        guard ids.allSatisfy({ if case .success = store.canPromoteCompanion($0, to: landing) { true } else { false } }) else { return nil }
        let steps = ids.map { id in
            var step = Step(.sessionCompanionPromote, id)
            switch landing {
            case .workspace(let workspace, _): step.workspace = workspace
            case .beside(let anchor, let after): if after { step.after = anchor } else { step.before = anchor }
            case .afterOwnGroup: break
            }
            return step
        }
        return Plan(zone: shown, steps: steps)
    }

    // a workspace's slot among the named workspaces; workspace.move takes single steps, so the drop sends one per place
    @MainActor
    private static func workspace(_ store: AppStore, _ id: UUID, over: UUID, zone: Zone) -> Plan? {
        let named = store.workspaces.filter { !$0.isRoot }.map(\.id)
        guard let from = named.firstIndex(of: id), let at = named.firstIndex(of: over) else { return nil }
        let shown: Zone = zone == .on ? (at < from ? .before : .after) : zone
        var slot = shown == .after ? at + 1 : at
        if slot > from { slot -= 1 }
        guard slot != from else { return nil }
        let steps = (0..<abs(slot - from)).map { _ in
            var step = Step(.workspaceMove, id)
            step.to = slot < from ? "up" : "down"
            return step
        }
        return Plan(zone: shown, steps: steps)
    }

    private static func flagged(_ id: UUID, over: UUID, zone: Zone) -> Plan {
        let shown: Zone = zone == .before ? .before : .after
        var step = Step(.sessionFlag, id)
        step.mode = "move"
        if shown == .before { step.before = over } else { step.after = over }
        return Plan(zone: shown, steps: [step])
    }

    @MainActor
    private static func topLevel(_ store: AppStore, _ session: Session, over row: Session, zone: Zone, nests: Bool) -> Plan? {
        let companions = store.workspace(forSession: row.id)?.sessions.filter { $0.parentID == (row.parentID ?? row.id) } ?? []
        if let parent = row.parentID {
            // among companions only the gap after a group's last one is a top-level slot
            guard nests, zone == .after, companions.last?.id == row.id, parent != session.id else { return nil }
            return place(session.id, beside: row.id, after: true)
        }
        switch zone {
        case .on:
            guard nests, case .success = store.canMoveCompanion(session.id, under: row.id) else { return nil }
            var step = Step(.sessionCompanionMove, session.id)
            step.parent = row.id
            step.index = 0
            return Plan(zone: .on, steps: [step])
        case .before:
            return place(session.id, beside: row.id, after: false)
        case .after:
            guard let last = companions.last else { return place(session.id, beside: row.id, after: true) }
            // below an open parent the gap is inside its group; a folded one's group ends at its last companion
            guard nests, !row.isExpanded else { return nests ? nil : place(session.id, beside: row.id, after: true) }
            return place(session.id, beside: last.id, after: true, shown: .after)
        }
    }

    private static func place(_ id: UUID, beside anchor: UUID, after: Bool, shown: Zone? = nil) -> Plan {
        var step = Step(.sessionMove, id)
        if after { step.after = anchor } else { step.before = anchor }
        return Plan(zone: shown ?? (after ? .after : .before), steps: [step])
    }

    @MainActor
    private static func companion(_ store: AppStore, _ session: Session, over row: Session, zone: Zone, nests: Bool) -> Plan? {
        guard nests else {
            // the flagged tree lists companions unindented: a drop beside one reorders it among its siblings
            guard let parent = row.parentID, parent == session.parentID else { return nil }
            return under(store, session, parent: parent, slot: row.id, after: zone != .before)
        }
        if let parent = row.parentID {
            return under(store, session, parent: parent, slot: row.id, after: zone != .before)
        }
        let companions = store.workspace(forSession: row.id)?.sessions.filter { $0.parentID == row.id } ?? []
        if zone == .on || (zone == .after && row.isExpanded && !companions.isEmpty) {
            guard case .success = store.canMoveCompanion(session.id, under: row.id) else { return nil }
            var step = Step(.sessionCompanionMove, session.id)
            step.parent = row.id
            step.index = 0
            if row.id == session.parentID, companions.first?.id == session.id { return nil }
            return Plan(zone: zone == .on ? .on : .after, steps: [step])
        }
        guard let workspace = store.workspace(forSession: row.id),
              case .success = store.canPromoteCompanion(session.id, to: .workspace(workspace.id, slot: nil)) else { return nil }
        var step = Step(.sessionCompanionPromote, session.id)
        if zone == .before { step.before = row.id } else { step.after = row.id }
        return Plan(zone: zone, steps: [step])
    }

    // a companion placed beside `slot` among `parent`'s companions, its index counted without the moved one
    @MainActor
    private static func under(_ store: AppStore, _ session: Session, parent: UUID, slot: UUID, after: Bool) -> Plan? {
        guard case .success = store.canMoveCompanion(session.id, under: parent) else { return nil }
        let siblings = (store.workspace(forSession: parent)?.sessions ?? []).filter { $0.parentID == parent }.map(\.id)
        let others = siblings.filter { $0 != session.id }
        guard let at = others.firstIndex(of: slot) else { return nil }
        let index = after ? at + 1 : at
        if parent == session.parentID, siblings.firstIndex(of: session.id) == index { return nil }
        var step = Step(.sessionCompanionMove, session.id)
        step.parent = parent
        step.index = index
        return Plan(zone: after ? .after : .before, steps: [step])
    }
}
