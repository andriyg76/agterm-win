import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct SidebarDragTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let a = Session(initialCwd: "/home/u", customName: "a"), b = Session(initialCwd: "/home/u", customName: "b")
    private let c = Session(initialCwd: "/home/u", customName: "c"), d = Session(initialCwd: "/home/u", customName: "d")
    private let devID = UUID(), opsID = UUID()

    // root: a, b; dev: c with companion logs; ops: d
    private func store() -> (AppStore, logs: UUID) {
        let store = AppStore(workspaces: [Workspace(name: "", sessions: [a, b], isRoot: true),
                                          Workspace(id: devID, name: "dev", sessions: [c]), Workspace(id: opsID, name: "ops", sessions: [d])],
                             persistence: PersistenceStore(directory: directory), paneFinalizer: nil, headless: true)
        guard case .success(let logs) = store.addCompanion(to: c.id, options: CompanionOptions(name: "logs", select: false)) else {
            Issue.record("addCompanion refused")
            return (store, UUID())
        }
        return (store, logs.id)
    }

    @Test func aSessionMovesBesideAnotherOrIntoAWorkspace() {
        let (store, _) = store()
        let before = SidebarDrag.plan(store, dragging: .session(a.id), over: .session(d.id), zone: .before)
        #expect(before?.zone == .before && before?.steps.map(\.cmd) == [.sessionMove] && before?.steps.first?.before == d.id)
        let into = SidebarDrag.plan(store, dragging: .session(a.id), over: .workspace(opsID), zone: .before)
        #expect(into?.zone == .on && into?.steps.first?.workspace == opsID)
        #expect(SidebarDrag.plan(store, dragging: .session(d.id), over: .workspace(opsID), zone: .on) == nil)
        #expect(SidebarDrag.plan(store, dragging: .session(a.id), over: .session(a.id), zone: .after) == nil)
    }

    @Test func aTopLevelSessionNestsOnARowsMiddleAndSkipsAnOpenGroup() {
        let (store, logs) = store()
        let nest = SidebarDrag.plan(store, dragging: .session(a.id), over: .session(c.id), zone: .on)
        #expect(nest?.steps.first?.cmd == .sessionCompanionMove && nest?.steps.first?.parent == c.id && nest?.steps.first?.index == 0)
        #expect(SidebarDrag.plan(store, dragging: .session(a.id), over: .session(c.id), zone: .after) == nil)
        #expect(SidebarDrag.plan(store, dragging: .session(a.id), over: .session(logs), zone: .after)?.steps.first?.after == logs)
        #expect(SidebarDrag.plan(store, dragging: .session(a.id), over: .session(logs), zone: .before) == nil)
        c.isExpanded = false
        #expect(SidebarDrag.plan(store, dragging: .session(a.id), over: .session(c.id), zone: .after)?.steps.first?.after == logs)
    }

    @Test func aCompanionMovesUnderAnotherParentOrIsPromoted() {
        let (store, logs) = store()
        let under = SidebarDrag.plan(store, dragging: .session(logs), over: .session(d.id), zone: .on)
        #expect(under?.steps.first?.cmd == .sessionCompanionMove && under?.steps.first?.parent == d.id)
        let promoted = SidebarDrag.plan(store, dragging: .session(logs), over: .session(d.id), zone: .before)
        #expect(promoted?.steps.first?.cmd == .sessionCompanionPromote && promoted?.steps.first?.before == d.id)
        #expect(SidebarDrag.plan(store, dragging: .session(logs), over: .workspace(opsID), zone: .on)?.steps.first?.workspace == opsID)
        #expect(SidebarDrag.plan(store, dragging: .session(logs), over: .session(c.id), zone: .on) == nil)
    }

    @Test func aWorkspaceStepsToItsNewSlot() {
        let (store, _) = store()
        let down = SidebarDrag.plan(store, dragging: .workspace(devID), over: .workspace(opsID), zone: .after)
        #expect(down?.zone == .after && down?.steps.map(\.to) == ["down"])
        #expect(SidebarDrag.plan(store, dragging: .workspace(devID), over: .workspace(opsID), zone: .before) == nil)
        #expect(SidebarDrag.plan(store, dragging: .workspace(opsID), over: .workspace(devID), zone: .on)?.zone == .before)
        #expect(SidebarDrag.plan(store, dragging: .workspace(devID), over: .session(a.id), zone: .on) == nil)
    }

    @Test func theFlatFlaggedListReordersTheFlaggedOrder() {
        let (store, _) = store()
        store.setFlag(true, forSessions: [a.id, d.id])
        store.setSidebarMode(.flagged)
        store.useFlaggedLayout(.flat)
        let plan = SidebarDrag.plan(store, dragging: .session(a.id), over: .session(d.id), zone: .on)
        #expect(plan?.zone == .after && plan?.steps.first?.cmd == .sessionFlag && plan?.steps.first?.mode == "move" && plan?.steps.first?.after == d.id)
        #expect(SidebarDrag.plan(store, dragging: .workspace(devID), over: .workspace(opsID), zone: .after) == nil)
    }

    // several marked rows (#662, umputun/agterm#1227)

    @Test func severalTopLevelSessionsNestFirstInTheGroupInSidebarOrder() throws {
        let (store, logs) = store()
        let plan = try #require(SidebarDrag.plan(store, dragging: [b.id, a.id], over: .session(c.id), zone: .on))
        #expect(plan.zone == .on && plan.steps.map(\.target) == [b.id, a.id])
        #expect(plan.steps.allSatisfy { $0.cmd == .sessionCompanionMove && $0.parent == c.id && $0.index == 0 })
        for step in plan.steps { _ = store.moveCompanion(step.target, under: c.id, at: step.index) }
        #expect(store.companions(of: c.id).map(\.id) == [a.id, b.id, logs])
        #expect(SidebarDrag.plan(store, dragging: [a.id, b.id], over: .session(c.id), zone: .on) == nil, "already first: nothing to do")
    }

    @Test func aMarkedSetMixingTopLevelSessionsAndCompanionsIsRefused() {
        let (store, logs) = store()
        #expect(SidebarDrag.plan(store, dragging: [a.id, logs], over: .session(d.id), zone: .on) == nil)
        #expect(SidebarDrag.plan(store, dragging: [a.id, logs], over: .workspace(opsID), zone: .on) == nil)
    }

    @Test func severalCompanionsNestOrBecomeTopLevelTogether() throws {
        let (store, logs) = store()
        guard case .success(let tail) = store.addCompanion(to: c.id, options: CompanionOptions(name: "tail", select: false)) else {
            Issue.record("addCompanion refused")
            return
        }
        let under = try #require(SidebarDrag.plan(store, dragging: [tail.id, logs], over: .session(d.id), zone: .on))
        #expect(under.steps.map(\.target) == [tail.id, logs] && under.steps.allSatisfy { $0.parent == d.id && $0.index == 0 })
        let into = try #require(SidebarDrag.plan(store, dragging: [logs, tail.id], over: .workspace(opsID), zone: .on))
        #expect(into.steps.map(\.target) == [logs, tail.id] && into.steps.allSatisfy { $0.cmd == .sessionCompanionPromote && $0.workspace == opsID })
        let before = try #require(SidebarDrag.plan(store, dragging: [logs, tail.id], over: .session(d.id), zone: .before))
        #expect(before.zone == .before && before.steps.allSatisfy { $0.before == d.id })
        // after the open group's last companion is the end of dev's top-level rows
        let after = try #require(SidebarDrag.plan(store, dragging: [logs, tail.id], over: .session(a.id), zone: .after))
        #expect(after.steps.allSatisfy { $0.before == b.id }, "each goes before the same row, so they keep their order")
        #expect(SidebarDrag.plan(store, dragging: [logs, tail.id], over: .session(c.id), zone: .after) == nil, "inside c's open group")
    }

    @Test func severalTopLevelSessionsMoveTogetherInOrder() throws {
        let (store, _) = store()
        let into = try #require(SidebarDrag.plan(store, dragging: [b.id, a.id], over: .workspace(opsID), zone: .before))
        #expect(into.zone == .on && into.steps.map(\.target) == [a.id, b.id])
        #expect(into.steps[0].workspace == opsID && into.steps[1].after == a.id)
        let before = try #require(SidebarDrag.plan(store, dragging: [a.id, b.id], over: .session(d.id), zone: .before))
        #expect(before.steps[0].before == d.id && before.steps[1].after == a.id)
        #expect(SidebarDrag.plan(store, dragging: [a.id, b.id], over: .session(a.id), zone: .before) == nil)
        store.setFlag(true, forSessions: [a.id, b.id, d.id])
        store.setSidebarMode(.flagged)
        #expect(SidebarDrag.plan(store, dragging: [a.id, b.id], over: .session(d.id), zone: .before) == nil, "the flagged lists take one row")
    }
}
