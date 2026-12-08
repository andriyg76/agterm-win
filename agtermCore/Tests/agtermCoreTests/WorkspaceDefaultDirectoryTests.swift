import Foundation
import Testing
@testable import agtermCore

@MainActor
struct WorkspaceDefaultDirectoryTests {
    @Test func resolveTakesTheWorkspaceFolderOnlyWhileItExists() {
        #expect(WorkspaceDefaultDirectory.resolve(workspace: "/w", fallback: "/home", exists: { _ in true }) == "/w")
        #expect(WorkspaceDefaultDirectory.resolve(workspace: "/w", fallback: "/home", exists: { _ in false }) == "/home")
        #expect(WorkspaceDefaultDirectory.resolve(workspace: nil, fallback: "/home", exists: { _ in true }) == "/home")
        #expect(WorkspaceDefaultDirectory.resolve(workspace: "", fallback: "/home", exists: { _ in true }) == "/home")
    }

    @Test func remoteSendsTheWorkspaceFolderUnchecked() {
        #expect(WorkspaceDefaultDirectory.remote(workspace: "/srv", fallback: "/x") == "/srv")
        #expect(WorkspaceDefaultDirectory.remote(workspace: nil, fallback: "/x") == "/x")
        #expect(WorkspaceDefaultDirectory.remote(workspace: "", fallback: nil) == nil)
    }

    @Test(arguments: [
        (#"C:\src"#, true, true), ("c:/src", true, true), (#"\\server\share"#, true, true), ("src", true, false),
        (#"C:src"#, true, false), ("/home/me", true, false), ("/home/me", false, true), ("~/src", false, false),
        (#"C:\src"#, false, false),
    ])
    func isAbsoluteReadsEachPlatformsForm(path: String, windows: Bool, expected: Bool) {
        #expect(WorkspaceDefaultDirectory.isAbsolute(path, windows: windows) == expected)
    }

    @Test func replacePromptNamesTheWorkspaceOrTheWindow() {
        #expect(WorkspaceDefaultDirectory.replacePrompt(workspace: "api", current: "/a", new: "/b")
            == "“api” starts new sessions in /a. Change it to /b?")
        #expect(WorkspaceDefaultDirectory.replacePrompt(workspace: nil, current: "/a", new: "/b")
            == "This window starts new top-level sessions in /a. Change it to /b?")
    }

    @Test func setReportsOnlyARealChangeAndReachesTheRoot() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        store.ensureRoot()
        let root = try #require(store.rootWorkspace?.id)

        #expect(store.setDefaultDirectory("/w", forWorkspace: work.id))
        #expect(!store.setDefaultDirectory("/w", forWorkspace: work.id))
        #expect(store.setDefaultDirectory("/top", forWorkspace: root))
        #expect(store.defaultDirectory(ofWorkspace: work.id) == "/w" && store.defaultDirectory(ofWorkspace: root) == "/top")
        #expect(store.setDefaultDirectory("", forWorkspace: work.id))
        #expect(store.defaultDirectory(ofWorkspace: work.id) == nil)
        #expect(!store.setDefaultDirectory("/w", forWorkspace: UUID()))
    }

    @Test func folderSurvivesASnapshotRoundTripAndIsOmittedWhenUnset() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let plain = store.addWorkspace(name: "plain")
        store.setDefaultDirectory("/w", forWorkspace: work.id)

        let snapshot = store.snapshot()
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(Snapshot.self, from: data)
        #expect(decoded.workspaces.first { $0.id == work.id }?.defaultDir == "/w")
        let plainJSON = try JSONEncoder().encode(try #require(snapshot.workspaces.first { $0.id == plain.id }))
        #expect(!String(decoding: plainJSON, as: UTF8.self).contains("defaultDir"))

        let restored = makeStore()
        restored.restore(from: decoded)
        #expect(restored.defaultDirectory(ofWorkspace: work.id) == "/w")
    }

    @Test func treeReadsTheFolderBackOnWorkspaceAndRootNodes() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        store.ensureRoot()
        let root = try #require(store.rootWorkspace?.id)
        store.setDefaultDirectory("/w", forWorkspace: work.id)
        store.setDefaultDirectory("/top", forWorkspace: root)

        let tree = store.controlTree()
        #expect(tree.workspaces.first { $0.id == work.id.uuidString }?.defaultDir == "/w")
        #expect(tree.workspaces.first { $0.root == true }?.defaultDir == "/top")
        store.setDefaultDirectory(nil, forWorkspace: work.id)
        let node = try #require(store.controlTree().workspaces.first { $0.id == work.id.uuidString })
        #expect(!String(decoding: try JSONEncoder().encode(node), as: UTF8.self).contains("defaultDir"))
    }

    @Test func remoteViewStateKeepsTheFolders() throws {
        let id = UUID()
        let state = RemoteWindowViewState(workspaceDirectories: [id: "/srv/app"])
        let decoded = try JSONDecoder().decode(RemoteWindowViewState.self, from: JSONEncoder().encode(state))
        #expect(decoded.workspaceDirectories == [id: "/srv/app"])
        #expect(try JSONDecoder().decode(RemoteWindowViewState.self, from: Data("{}".utf8)).workspaceDirectories.isEmpty)
    }

    @Test func aRemoteNewSessionWithoutAFolderStartsInTheWorkspaces() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        store.setDefaultDirectory("/srv/app", forWorkspace: work.id)

        let filled = RemoteOperation.newSession(workspace: work.id).startingInWorkspaceDirectory(of: store)
        #expect(filled == .newSession(workspace: work.id, shell: RemoteShellOptions(cwd: "/srv/app")))
        let explicit = RemoteOperation.newSession(workspace: work.id, shell: RemoteShellOptions(cwd: "/tmp"))
        #expect(explicit.startingInWorkspaceDirectory(of: store) == explicit)
    }

    @Test func dispatcherParsesSetAndClear() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        #expect(await dispatcher.dispatch(ControlRequest(cmd: .workspaceDefaultDir, target: "ws",
                                                         args: ControlArgs(cwd: " /w ", mode: "set"))) == ControlResponse(ok: true))
        #expect(await dispatcher.dispatch(ControlRequest(cmd: .workspaceDefaultDir, target: "root",
                                                         args: ControlArgs(mode: "clear", window: "w1"))) == ControlResponse(ok: true))
        #expect(actions.calls == [
            .workspaceDefaultDir(target: "ws", window: nil, directory: "/w"),
            .workspaceDefaultDir(target: "root", window: "w1", directory: nil),
        ])
    }

    @Test(arguments: [
        (ControlArgs(mode: "set"), WorkspaceDefaultDirectory.blank),
        (ControlArgs(cwd: "  ", mode: "set"), WorkspaceDefaultDirectory.blank),
        (ControlArgs(cwd: "/w", mode: "clear"), "workspace.default-dir clear takes no folder"),
        (ControlArgs(cwd: "/w"), "invalid default-dir mode:  (set|clear)"),
    ])
    func dispatcherRefusesBeforeTheHostRuns(args: ControlArgs, error: String) async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .workspaceDefaultDir, args: args))
        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }
}
