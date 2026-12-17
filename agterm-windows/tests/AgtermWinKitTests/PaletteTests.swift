import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct PaletteTests {
    private func session(_ name: String, ended: Bool = false) -> Session {
        let session = Session(initialCwd: "/home/u", customName: name, remoteHost: "wsl-Ubuntu", remoteSessionID: name)
        session.ended = ended
        return session
    }

    @Test func sessionsListLocalAndServerAToZWithTheirWorkspace() {
        let api = session("api"), web = session("Web", ended: true)
        let mine = Palette.Local(id: UUID(), name: "build", exited: true, attention: false)
        let db = session("db")
        let rows = Palette.sessionRows(locals: [mine], servers: [("WSL Ubuntu", [Workspace(name: "", sessions: [web], isRoot: true),
                                                                                Workspace(name: "dev", sessions: [api])]),
                                                                 ("WSL Debian", [Workspace(name: "", sessions: [db], isRoot: true)])])
        #expect(rows.map(\.title) == ["api", "build", "db", "Web"])
        #expect(rows.map(\.subtitle) == ["WSL Ubuntu · dev", "", "WSL Debian", "WSL Ubuntu"])
        #expect(rows.map(\.detail) == ["", "exited", "", "ended"])
        #expect(rows[1].target == .session(mine.id))
    }

    @Test func aCompanionFollowsItsParentAsParentAndChild() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // a store opens companions only for local sessions; a server's arrive already linked in its catalog
        let parent = Session(initialCwd: "/home/u", customName: "zeta"), other = Session(initialCwd: "/home/u", customName: "alpha")
        let store = AppStore(workspaces: [Workspace(name: "dev", sessions: [parent, other])], persistence: PersistenceStore(directory: directory),
                             paneFinalizer: nil, headless: true)
        guard case .success = store.addCompanion(to: parent.id, options: CompanionOptions(name: "logs", select: false)) else {
            Issue.record("addCompanion refused")
            return
        }
        let rows = Palette.sessionRows(locals: [], servers: [("WSL Ubuntu", store.workspaces)])
        #expect(rows.map(\.title) == ["alpha", "zeta", "zeta › logs"])
    }

    @Test func theFlagEditorListsEverySessionMarkingTheFlaggedOnes() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let top = Session(initialCwd: "/home/u", customName: "top"), api = Session(initialCwd: "/home/u", customName: "api")
        api.flagged = true
        let local = AppStore(workspaces: [Workspace(name: "", sessions: [top], isRoot: true), Workspace(name: "dev", sessions: [api])],
                             persistence: PersistenceStore(directory: directory), paneFinalizer: nil, headless: true)
        guard case .success = local.addCompanion(to: api.id, options: CompanionOptions(name: "logs", select: false)) else {
            Issue.record("addCompanion refused")
            return
        }
        let server = AppStore(workspaces: [Workspace(name: "ops", sessions: [Session(initialCwd: "/home/u", customName: "db")])],
                              persistence: PersistenceStore(directory: directory, fileName: "server.json"), paneFinalizer: nil, headless: true)
        let rows = Palette.flagRows([(nil, local, true), ("WSL Ubuntu", server, false)])
        #expect(rows.map(\.title) == ["top", "api", "api › logs", "db"])
        #expect(rows.map(\.subtitle) == ["", "dev", "dev", "WSL Ubuntu · ops"])
        #expect(rows.map(\.detail) == ["", "\u{2691}", "", ""])
        #expect(rows.map(\.enabled) == [true, true, true, false])
        #expect(rows[1].target == .flag(api.id))
    }

    @Test func theFocusEditorListsEveryWorkspaceMarkingTheMembers() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dev = Workspace(name: "dev", sessions: [Session(initialCwd: "/home/u", customName: "api")])
        let ops = Workspace(name: "ops")
        let local = AppStore(workspaces: [dev, ops], persistence: PersistenceStore(directory: directory), paneFinalizer: nil, headless: true)
        local.setFocusMembership(ops.id, member: true)
        let server = AppStore(workspaces: [Workspace(name: "db", sessions: [Session(initialCwd: "/home/u", customName: "a"), Session(initialCwd: "/home/u", customName: "b")])],
                              persistence: PersistenceStore(directory: directory, fileName: "server.json"), paneFinalizer: nil, headless: true)
        let rows = Palette.focusRows([(nil, local, true), ("WSL Ubuntu", server, false)]).filter { $0.title != ControlWorkspaceNode.rootLabel }
        #expect(rows.map(\.title) == ["dev", "ops", "db"])
        #expect(rows.map(\.subtitle) == ["1 session", "0 sessions", "WSL Ubuntu · 2 sessions"])
        #expect(rows.map(\.detail) == ["", "\u{2713}", ""])
        #expect(rows.map(\.enabled) == [true, true, false])
        #expect(rows[1].target == .focus(ops.id))
    }

    @Test func unseenAndAttentionMarkASession() {
        let quiet = Palette.Local(id: UUID(), name: "a", exited: false, attention: true)
        let counted = Palette.Local(id: UUID(), name: "b", exited: false, attention: true, unseen: 3)
        let server = session("c")
        let rows = Palette.sessionRows(locals: [quiet, counted], servers: [("WSL", [Workspace(name: "dev", sessions: [server])])],
                                       unseen: [server.id: 120])
        #expect(rows.map(\.detail) == ["●", "● 3", "● 99+"])
    }

    @Test func commandsAreTheWindowMenuFlattenedAToZ() {
        let profiles = [LaunchProfile(name: "Windows PowerShell", commandLine: "powershell.exe")]
        let rows = Palette.commandRows(NativeMenu.window(host: .local(profiles, defaultProfile: 0), canCloseSession: false, sessionCount: 1, hasSelection: false,
                                                         canPaste: false))
        let titles = rows.map(\.title)
        #expect(titles == titles.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        #expect(titles.contains("New Session › Windows PowerShell") && titles.contains("Default Profile › Windows PowerShell")
                && titles.contains("New Session › Edit Profiles…") && titles.contains("Preferences › Edit Launch Profiles…"))
        #expect(titles.contains("Go to Session…") && !titles.contains("Command Palette…"))
        #expect(rows.first { $0.title == "Close Session" }?.enabled == false)
        #expect(rows.first { $0.title == "View › Find…" }?.detail == "Ctrl+Shift+F")
        #expect(rows.first { $0.title == "Quit" }?.target == .pick(.command(.quit)))
    }

    @Test func anOpenWindowIsOneWindowRowAndAClosedOneStaysUnderOpenWindow() {
        let windows = NativeMenu.windows([.init(name: "window 1", open: true), .init(name: "notes", open: false)], canDelete: true,
                                         canStepWindows: true, openWindows: ["window 1", "Ubuntu"], currentWindow: 0)
        let rows = Palette.commandRows(NativeMenu.window(canCloseSession: false, sessionCount: 1, hasSelection: false, canPaste: false,
                                                         windows: windows))
        let titles = rows.map(\.title)
        #expect(titles.contains("Window: window 1") && titles.contains("Window: Ubuntu"))
        #expect(!titles.contains("Open Window › window 1") && titles.contains("Open Window › notes"))
        #expect(rows.first { $0.title == "Window: Ubuntu" }?.target == .pick(.goToWindow(1)))
        #expect(rows.first { $0.title == "Window: window 1" }?.enabled == true)
        #expect(!titles.contains("window 1") && !titles.contains("Ubuntu"))
    }

    @Test func aBlankQueryKeepsTheOrderAndATypedOneRanks() {
        let rows = ["zeta", "api", "beta-api"].map { Palette.Row(title: $0, target: .pick(.command(.find))) }
        #expect(Palette.filter(rows, query: " \n").map(\.title) == ["zeta", "api", "beta-api"])
        #expect(Palette.filter(rows, query: "api").map(\.title) == ["api", "beta-api"])
        #expect(Palette.filter(rows, query: "zz").isEmpty)
    }

    @Test func theSubtitleIsSearchedToo() {
        let rows = [Palette.Row(title: "api", subtitle: "WSL Ubuntu · dev", target: .session(UUID())),
                    Palette.Row(title: "build", subtitle: "Local", target: .session(UUID()))]
        #expect(Palette.filter(rows, query: "local").map(\.title) == ["build"])
    }

    @Test func theHighlightStopsAtEitherEnd() {
        #expect(Palette.step(0, by: -1, count: 3) == 0)
        #expect(Palette.step(1, by: 1, count: 3) == 2)
        #expect(Palette.step(2, by: 10, count: 3) == 2)
        #expect(Palette.step(nil, by: 1, count: 0) == nil)
    }

    @Test func thePalettesAreInTheWindowMenuWithTheirChords() {
        let menu = NativeMenu.window(canCloseSession: false, sessionCount: 0, hasSelection: false, canPaste: false)
        #expect(menu.first { $0.pick == .command(.sessionPalette) }?.shortcut == "Ctrl+P")
        #expect(menu.first { $0.pick == .command(.commandPalette) }?.shortcut == "Ctrl+Shift+P")
        #expect(menu.first { $0.pick == .command(.attentionPalette) }?.shortcut == "Ctrl+Shift+I")
    }

    @Test func attentionOmitsIdleAndSortsByStatusThenRecency() {
        let time = Date(timeIntervalSince1970: 100)
        let rows = Palette.attentionRows([
            (UUID(), "idle", "", .idle, time),
            (UUID(), "old blocked", "", .blocked, nil),
            (UUID(), "active", "", .active, time),
            (UUID(), "new blocked", "", .blocked, time),
            (UUID(), "completed", "", .completed, time),
        ])
        #expect(rows.map(\.title) == ["new blocked", "old blocked", "active", "completed"])
    }

    @Test func customCommandsAreRowsInFileOrderWithTheirChordAndOpenFromNavigate() {
        let commands = parseKeymap("command \"zed\" ctrl+alt+z zed .\ncommand \"build\" make").0.commands
        let rows = Palette.customCommandRows(commands, badge: "custom", enabled: true)
        #expect(rows.map(\.title) == ["zed", "build"] && rows.map(\.detail) == ["ctrl+alt+z", ""] && rows.allSatisfy { $0.subtitle == "custom" })
        #expect(rows.map(\.target) == [.customCommand("zed"), .customCommand("build")])
        #expect(Palette.customCommandRows(commands, enabled: false).allSatisfy { !$0.enabled && $0.subtitle.isEmpty })
        let navigate = NativeMenu.navigate(.init(), sessionCount: 1).map(\.pick)
        #expect(navigate.firstIndex(of: .command(.customCommandPalette)) == navigate.firstIndex(of: .command(.commandPalette)).map { $0 + 1 })
        #expect(NativeMenu.Command.customCommandPalette.shortcut.isEmpty && Palette.Mode.customCommands.cue == "Run a custom command…")
    }
}
