import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct SessionSidebarTests {
    private func session(_ name: String, ended: Bool = false, command: String? = nil) -> Session {
        let session = Session(initialCwd: "/home/u", customName: name, remoteHost: "wsl-Ubuntu", remoteSessionID: name)
        session.ended = ended
        session.initialCommand = command
        return session
    }

    private func store(_ workspaces: [Workspace]) -> AppStore {
        AppStore(workspaces: workspaces,
                 persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                 paneFinalizer: nil, headless: true)
    }

    @Test func workspacesHoldTheirSessionsInOrder() {
        let api = session("api"), web = session("web", ended: true)
        let items = SessionSidebar.items(store([Workspace(name: "", isRoot: true), Workspace(name: "dev", sessions: [api, web]), Workspace(name: "empty")]))
        #expect(items.map(\.title) == ["dev", "empty"])
        #expect(items[0].isWorkspace)
        #expect(items[0].children.map(\.title) == ["api", "web (ended)"])
        #expect(items[0].children.map(\.ended) == [false, true])
        #expect(items[1].children.isEmpty)
    }

    @Test func selectionKeepsAPresentSessionAndOtherwiseTakesTheFirstLiveOne() {
        let gone = session("gone", ended: true), live = session("live")
        let workspaces = [Workspace(name: "a", sessions: [gone]), Workspace(name: "b", sessions: [live])]
        #expect(SessionSidebar.selection(current: gone.id, in: workspaces) == gone.id)
        #expect(SessionSidebar.selection(current: UUID(), in: workspaces) == live.id)
        #expect(SessionSidebar.selection(current: nil, in: workspaces) == live.id)
        #expect(SessionSidebar.selection(current: UUID(), in: [Workspace(name: "a", sessions: [gone])]) == gone.id)
        #expect(SessionSidebar.selection(current: nil, in: [Workspace(name: "a")]) == nil)
    }

    @Test func rootWorkspaceSessionsSitAtTheTopLevel() {
        let loose = session("loose"), held = session("held")
        let items = SessionSidebar.items(store([Workspace(name: "", sessions: [loose], isRoot: true), Workspace(name: "dev", sessions: [held])]))
        #expect(items.map(\.title) == ["loose", "dev"])
        #expect(items.map(\.isWorkspace) == [false, true])
        #expect(items[1].children.map(\.title) == ["held"])
    }

    @Test func aServerSessionShowsItsUnseenNotifications() {
        let api = session("api"), web = session("web")
        let items = SessionSidebar.items(store([Workspace(name: "", sessions: [api, web], isRoot: true)]), unseen: [web.id: 2])
        #expect(items.map(\.title) == ["api", "● 2 web"])
    }

    @Test func aSnoozedSessionLeavesTheSidebarUntilItIsUnsnoozed() {
        let api = session("api"), web = session("web")
        let tree = store([Workspace(name: "", sessions: [api, web], isRoot: true)])
        #expect(tree.snooze([web.id], until: Date().addingTimeInterval(3600)))
        #expect(SessionSidebar.items(tree).map(\.title) == ["api"])
        tree.unsnooze([web.id])
        #expect(SessionSidebar.items(tree).map(\.title) == ["api", "web"])
    }

    @Test func launchRunsTheAttachCommand() {
        #expect(SessionSidebar.launch(for: session("a", command: "wsl.exe -e zmx attach a"), hostLabel: "WSL Ubuntu")
            == .command("wsl.exe -e zmx attach a"))
    }

    @Test func launchShowsANoticeForTheEndedPlaceholderOrNoPane() {
        let ended = session("a", ended: true, command: RemoteSession.endedCommand(host: "wsl-Ubuntu"))
        #expect(SessionSidebar.launch(for: ended, hostLabel: "WSL Ubuntu") == .notice("Ended on WSL Ubuntu"))
        #expect(SessionSidebar.launch(for: session("b"), hostLabel: "WSL Ubuntu") == .notice("no pane to attach"))
    }

    @Test func neighborWrapsAroundTheSidebarOrder() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(SessionSidebar.neighbor(of: a, in: [a, b, c], forward: true) == b)
        #expect(SessionSidebar.neighbor(of: c, in: [a, b, c], forward: true) == a)
        #expect(SessionSidebar.neighbor(of: a, in: [a, b, c], forward: false) == c)
        #expect(SessionSidebar.neighbor(of: UUID(), in: [a, b], forward: false) == b)
        #expect(SessionSidebar.neighbor(of: nil, in: [], forward: true) == nil)
    }

    @Test func localTitlesMarkAttentionAndExit() {
        #expect(SessionSidebar.localTitle("PowerShell", exited: false, attention: false) == "PowerShell")
        #expect(SessionSidebar.localTitle("PowerShell", exited: false, attention: true) == "● PowerShell")
        #expect(SessionSidebar.localTitle("cmd", exited: true, attention: true) == "● cmd (exited)")
        #expect(SessionSidebar.localTitle("cmd", exited: false, attention: true, unseen: 3) == "● 3 cmd")
        #expect(SessionSidebar.localTitle("cmd", exited: false, attention: true, unseen: 120) == "● 99+ cmd")
    }

    @Test func aSessionIconFollowsItsContentHostSplitAndFlag() {
        let plain = Session(initialCwd: "/home/u", customName: "plain")
        #expect(SidebarIcon.session(plain, flagged: false) == SidebarIcon(.terminal))
        #expect(SidebarIcon.session(plain, flagged: true) == SidebarIcon(.terminal, filled: true))
        let split = Session(initialCwd: "/home/u", customName: "split")
        split.hasSplit = true
        #expect(SidebarIcon.session(split, flagged: false).shape == .splitLeftRight)
        split.splitAxis = .topBottom
        #expect(SidebarIcon.session(split, flagged: false).shape == .splitTopBottom)
        let page = Session(initialCwd: "/home/u", customName: "page", content: .page)
        #expect(SidebarIcon.session(page, flagged: true) == SidebarIcon(.page, filled: true))
        #expect(SidebarIcon.session(session("api"), flagged: false).shape == .remote)
        #expect(SidebarIcon.session(session("gone", ended: true), flagged: false).shape == .remoteDisconnected)
    }

    @Test func treeRowsCarryIconsAndTheFlagFillsInsteadOfMarkingTheName() {
        let flagged = Session(initialCwd: "/home/u", customName: "flagged"), held = Session(initialCwd: "/home/u", customName: "held")
        flagged.flagged = true
        let dev = UUID(), ops = UUID()
        let store = AppStore(workspaces: [Workspace(name: "", sessions: [flagged], isRoot: true), Workspace(id: dev, name: "dev", sessions: [held]),
                                          Workspace(id: ops, name: "ops")],
                             persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                             paneFinalizer: nil, headless: true)
        store.setFocusMembership(dev, member: true)
        let items = SessionSidebar.items(store)
        #expect(items.map(\.title) == ["flagged", "dev", "ops"])
        #expect(items.map(\.icon) == [SidebarIcon(.terminal, filled: true), .workspace(focused: true), .workspace(focused: false)])
        #expect(items[1].children.first?.icon == SidebarIcon(.terminal))
        store.useFlaggedLayout(.flat)
        store.setSidebarMode(.flagged)
        #expect(SessionSidebar.items(store).map(\.icon) == [SidebarIcon(.terminal)])
    }
}
