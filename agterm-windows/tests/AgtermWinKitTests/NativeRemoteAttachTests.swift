import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct NativeRemoteAttachTests {
    private func session(_ id: String, name: String, parent: String? = nil, content: String? = nil,
                         panes: [ControlRemotePane] = [ControlRemotePane(pane: "left", daemon: "d-left", foreground: ["/usr/bin/claude"])],
                         companions: [ControlRemoteMember]? = nil, status: String? = nil) -> ControlRemoteSession {
        ControlRemoteSession(id: id, name: name, windowID: "W", windowName: "server", workspaceID: "WS", workspaceName: "ops",
                             cwd: "/home/agterm/work", splitAxis: nil, panes: panes, status: status, parent: parent, content: content,
                             companions: companions)
    }

    private func tree(_ sessions: [ControlRemoteSession]) -> ControlRemoteTree {
        ControlRemoteTree(host: "box", endpoint: ControlZmxEndpoint(executable: "/z", socketDirectory: "/s"), sessions: sessions)
    }

    @Test func panesMapThePrimaryAndSplitAndRefuseWhatAgtermCannotAddress() {
        let split = session("A", name: "a", panes: [ControlRemotePane(pane: "left", daemon: "l"), ControlRemotePane(pane: "right", daemon: "r")])
        #expect(NativeRemoteAttach.panes(split) == NativeRemoteAttach.Panes(left: "l", right: "r"))
        #expect(NativeRemoteAttach.panes(session("B", name: "b", panes: [ControlRemotePane(pane: "right", daemon: "r")])) == nil)
        #expect(NativeRemoteAttach.panes(session("C", name: "c", panes: [ControlRemotePane(pane: "middle", daemon: "m")])) == nil)
        let twice = [ControlRemotePane(pane: "left", daemon: "l"), ControlRemotePane(pane: "left", daemon: "l2")]
        #expect(NativeRemoteAttach.panes(session("D", name: "d", panes: twice)) == nil)
    }

    @Test func thePickerLeavesOutPageCompanionsAndLabelsCompanionsUnderTheirParent() {
        let listed = NativeRemoteAttach.offered(tree([
            session("P", name: "agent", status: "blocked"),
            session("C", name: "tests", parent: "P"),
            session("G", name: "docs", parent: "P", content: "page"),
        ]))
        #expect(listed.map(\.id) == ["P", "C"])
        let items = NativeRemoteAttach.pickItems(listed)
        #expect(items.map(\.label) == ["agent", "agent › tests"])
        #expect(items[0].status == "blocked")
        #expect(items[0].subtitle == "server/ops  ·  /home/agterm/work  ·  claude")
    }

    @Test func theAttentionPickerNamesACompanionByItsIdleParent() {
        let listed = NativeRemoteAttach.offered(tree([
            session("P", name: "agent"),
            session("C", name: "tests", parent: "P", status: "blocked"),
            session("D", name: "build", status: "completed"),
        ]))
        let items = NativeRemoteAttach.pickItems(RemoteAttachScope.attention.candidates(from: listed), names: listed)
        #expect(items.map(\.label) == ["agent › tests", "build"])
    }

    @Test func membersComeFromTheHostsListElseFromTheParentLinks() {
        let listed = session("P", name: "agent", companions: [ControlRemoteMember(id: "X", name: "x")])
        let linked = session("Q", name: "other")
        let remote = tree([listed, linked, session("C", name: "c", parent: "Q")])
        #expect(NativeRemoteAttach.members(of: listed, in: remote).map(\.id) == ["X"])
        #expect(NativeRemoteAttach.members(of: linked, in: remote).map(\.id) == ["C"])
    }

    @Test func aGroupReportsWhatDidNotAttachAndKeepsTheParent() {
        let parent = UUID()
        let remote = session("P", name: "agent")
        let members = [ControlRemoteMember(id: "A", name: "a"), ControlRemoteMember(id: "B", name: "b")]
        let whole = NativeRemoteAttach.groupResponse(parent: parent, remote: remote, members: members,
                                                     outcomes: [.init(origin: "A", id: "1"), .init(origin: "B", id: "2")], parentRemains: true)
        #expect(whole.ok && whole.result?.id == parent.uuidString)
        let partial = NativeRemoteAttach.groupResponse(parent: parent, remote: remote, members: members,
                                                       outcomes: [.init(origin: "A", id: "1"), .init(origin: "B", error: "gone")], parentRemains: true)
        #expect(!partial.ok && partial.error == "kept agent (\(parent.uuidString)) and 1 companion(s); not attached: b (gone)")
        let closed = NativeRemoteAttach.groupResponse(parent: parent, remote: remote, members: members,
                                                      outcomes: [.init(origin: "A", id: "1"), .init(origin: "B", error: "gone")], parentRemains: false)
        #expect(closed.error == "parent row \(parent.uuidString) was closed; not attached: b")
    }

    // umputun/agterm#1243 (#694): a companion the host does not list gets the hidden-split hint, once
    @Test func anUnavailableCompanionGetsTheHiddenSplitHint() {
        let parent = UUID()
        let members = [ControlRemoteMember(id: "A", name: "a"), ControlRemoteMember(id: "B", name: "b")]
        let reply = NativeRemoteAttach.groupResponse(parent: parent, remote: session("P", name: "agent"), members: members,
                                                     outcomes: [.init(origin: "A", error: NativeRemoteAttach.unavailable(on: "box")),
                                                                .init(origin: "B", error: NativeRemoteAttach.unavailable(on: "box"))],
                                                     parentRemains: true)
        #expect(reply.error == "kept agent (\(parent.uuidString)) and 0 companion(s); not attached: a (unavailable on box), "
                + "b (unavailable on box); if a split is hidden there, show it and attach that companion on its own")
    }

    @Test func theWorkspaceIsTheCurrentOneANamedOneOrOneCreatedOnRequest() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(workspaces: [Workspace(name: "dev", sessions: [Session(initialCwd: "/home/u")])],
                             persistence: PersistenceStore(directory: directory), paneFinalizer: nil, headless: true)
        let current = store.currentWorkspaceID
        #expect(try! NativeRemoteAttach.workspace(nil, in: store).get() == current)
        #expect(throws: NativeRemoteAttach.Failure.self) { try NativeRemoteAttach.workspace(.name("ops", create: false), in: store).get() }
        let created = try! NativeRemoteAttach.workspace(.name("ops", create: true), in: store).get()
        #expect(store.workspace(named: "ops")?.id == created)
        #expect(try! NativeRemoteAttach.workspace(.id(created.uuidString), in: store).get() == created)
    }
}
