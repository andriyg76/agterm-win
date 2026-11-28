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
}
