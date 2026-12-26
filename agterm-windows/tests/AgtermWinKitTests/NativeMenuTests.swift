import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct NativeMenuTests {
    private let profiles = [LaunchProfile(name: "Windows PowerShell", commandLine: "powershell.exe"),
                            LaunchProfile(name: "WSL Ubuntu", commandLine: "wsl.exe -d Ubuntu")]

    @Test func terminalMenuEnablesCopyAndPasteByState() {
        let menu = NativeMenu.terminal(hasSelection: false, canPaste: true)
        #expect(menu.first { $0.pick == .command(.copy) }?.enabled == false)
        #expect(menu.first { $0.pick == .command(.paste) }?.enabled == true)
        #expect(NativeMenu.terminal(hasSelection: true, canPaste: false).first { $0.pick == .command(.copy) }?.enabled == true)
        #expect(!menu.contains { $0.pick == .command(.quit) || $0.pick == .command(.closeSession) })
    }

    @Test func newSessionListsTheHostsProfilesThenItsDefaultAndEdit() {
        let menu = NativeMenu.window(host: .local(profiles, defaultProfile: 0), canCloseSession: false, sessionCount: 1, hasSelection: false,
                                     canPaste: false)
        let newSession = menu.first { $0.title == "New Session" }!
        #expect(newSession.children.map(\.title) == ["Windows PowerShell", "WSL Ubuntu", "", "Default Profile", "", "Edit Profiles…"])
        #expect(newSession.children.prefix(2).map(\.pick) == [.profile(0), .profile(1)])
        #expect(newSession.children.map(\.shortcut).prefix(2) == ["Ctrl+N", ""])
        #expect(newSession.children.last?.pick == .command(.editHostProfiles) && newSession.children.last?.enabled == true)
        let empty = NativeMenu.newSession(NativeMenu.Host(profiles: [], canEditProfiles: true))
        #expect(empty.children.map(\.pick) == [.command(.editHostProfiles)])
        #expect(NativeMenu.newSession(NativeMenu.Host()).pick == .command(.newSession))
        #expect(menu.first { $0.pick == .command(.closeSession) }?.enabled == false)
        #expect(menu.first { $0.pick == .command(.nextSession) }?.enabled == false)
    }

    @Test func aServerWindowStartsItsOwnProfilesAndKeepsThisPCsElsewhere() {
        let host = NativeMenu.Host(profiles: ["bash", "zsh"], defaultProfile: 1, canEditProfiles: false)
        let servers = [NativeMenu.Server(label: "WSL Ubuntu", started: true, connected: true, own: true),
                       NativeMenu.Server(label: "WSL Debian", started: true, connected: false),
                       NativeMenu.Server(label: "WSL Arch")]
        let file = NativeMenu.sessionMenu(host: host, elsewhere: NativeMenu.Elsewhere(localProfiles: profiles.map(\.name), servers: servers),
                                   canCloseSession: false)
        let newSession = try! #require(file.first { $0.title == "New Session" })
        #expect(newSession.children.prefix(2).map(\.title) == ["bash", "zsh"] && newSession.children[1].shortcut == "Ctrl+N")
        #expect(newSession.children.last?.pick == .command(.editHostProfiles) && newSession.children.last?.enabled == false)
        let elsewhere = try! #require(file.first { $0.title == "New Session Elsewhere" }?.children)
        #expect(elsewhere.first?.children.map(\.pick) == [.localProfile(0), .localProfile(1)])
        let sessions = elsewhere.filter { if case .serverSession = $0.pick { true } else { false } }
        #expect(sessions.map(\.title) == ["WSL Debian (agterm-server)"] && sessions.map(\.pick) == [.serverSession(1)])
        #expect(sessions.map(\.enabled) == [false])
        #expect(elsewhere.last?.title == "Start agterm-server in" && elsewhere.last?.children.map(\.enabled) == [false, false, true])
        let local = NativeMenu.sessionMenu(host: .local(profiles, defaultProfile: 0), elsewhere: NativeMenu.Elsewhere(servers: servers),
                                    canCloseSession: false)
        #expect(local.first { $0.title == "New Session Elsewhere" }?.children.first?.title == "WSL Debian (agterm-server)")
    }
    @Test func fileGroupsWorkspaceAndCompanionActionsAndOwnsSettings() {
        let state = NativeMenu.Structure(workspace: true, flagged: false, canConvert: true)
        let file = NativeMenu.sessionMenu(canCloseSession: true, structure: state)
        #expect(file.prefix(3).map(\.pick) == [.command(.newWorkspace), .command(.renameWorkspace), .command(.deleteWorkspace)])
        #expect(file.first { $0.pick == .command(.newCompanion) }?.enabled == true)
        #expect(file.first { $0.pick == .command(.convertCompanion) }?.enabled == true)
        #expect(file.last?.pick == .command(.quit) && !file.contains { $0.pick == .command(.closeWindow) })
        #expect(!file.contains { $0.title == "Preferences" || $0.title == "Settings" })
        #expect(NativeMenu.edit(hasSelection: false, canPaste: false).last?.children.compactMap(\.pick) == [
            .command(.settings), .command(.editKeymap), .command(.editProfiles), .command(.editRemotes), .command(.editGhosttyConfig),
            .command(.editHooks), .command(.reloadKeymap), .command(.reloadConfig), .command(.reloadHooks), .command(.resetLiveSessions),
        ])
        #expect(!file.contains { $0.pick == .command(.copy) || $0.pick == .command(.nextSession) })
    }

    @Test func resetLiveSessionsEndsPreferencesAndIsEnabledOnlyInLive() {
        func reset(_ live: Bool) -> NativeMenu.Entry? {
            NativeMenu.edit(hasSelection: false, canPaste: false, canResetLive: live).first { $0.title == "Preferences" }?.children.last
        }
        #expect(reset(true)?.pick == .command(.resetLiveSessions) && reset(true)?.enabled == true)
        #expect(reset(false)?.enabled == false)
    }
    @Test func editAndHelpOwnTheirActions() {
        let edit = NativeMenu.edit(hasSelection: true, canPaste: true)
        #expect(edit.compactMap(\.pick) == [.command(.copy), .command(.paste), .command(.selectAll), .command(.clearScrollback)])
        #expect(edit.last?.title == "Preferences" && edit.last?.children.first?.shortcut == "Ctrl+,")
        let help = NativeMenu.help().filter { $0.pick != nil }
        #expect(help.compactMap(\.pick) == [.command(.developerDocumentation), .command(.checkForUpdates), .command(.about)])
        #expect(help.map(\.enabled) == [true, false, true])
        // Open Log and the counters are palette rows only; the counters' row says what choosing it does (#892)
        #expect(NativeMenu.diagnostics(perfCountersOn: false).map(\.title) == ["Open Log", "Start Performance Counters"])
        #expect(NativeMenu.diagnostics(perfCountersOn: true).map(\.title) == ["Open Log", "Stop Performance Counters"])
        #expect(NativeMenu.diagnostics().allSatisfy { $0.enabled })
        #expect(NativeMenu.help(canCheckForUpdates: true).first { $0.pick == .command(.checkForUpdates) }?.enabled == true)
    }

    @Test func picksRoundTripThroughMenuIDs() {
        for pick in NativeMenu.Command.allCases.map(NativeMenu.Pick.command) + [.profile(0), .profile(7), .defaultProfile(2), .startServer(0), .startServer(5), .serverSession(0), .serverSession(3), .localProfile(0), .localProfile(4), .sidebarSession, .recentSession(0), .recentSession(9)] {
            #expect(NativeMenu.Pick(id: pick.id) == pick)
        }
        #expect(NativeMenu.Pick(id: 0) == nil)
    }

    @Test func localSidebarOffersLocalLaunchWithoutSessionActionsOnTheWorkspace() {
        let menu = NativeMenu.sidebar(profiles: profiles, defaultProfile: 1, destination: nil,
                                       canLaunch: true, canRename: nil, canRestart: false, canClose: false)
        #expect(menu.map(\.title) == ["New Local Session", "Open Directory…", "Local Profiles", "Default Local Profile"])
        #expect(menu.first?.pick == .sidebarSession && menu.first?.enabled == true)
        #expect(menu[2].children.map(\.pick) == [.profile(0), .profile(1)])
        #expect(menu[3].children.map(\.checked) == [false, true])
    }

    @Test func openDirectoryIsOfferedForLocalWorkspacesOnly() {
        let local = NativeMenu.sidebar(profiles: profiles, defaultProfile: 0, destination: nil, canLaunch: true,
                                       canRename: nil, canRestart: false, canClose: false, canOpenDirectory: true)
        #expect(local.first { $0.pick == .command(.openDirectory) }?.enabled == true)
        let server = NativeMenu.sidebar(profiles: profiles, defaultProfile: 0, destination: "WSL Ubuntu", canLaunch: true,
                                        canRename: nil, canRestart: false, canClose: false, canOpenDirectory: false)
        #expect(!server.contains { $0.pick == .command(.openDirectory) })

        // the launch section above offers it once; the workspace section must not repeat it
        var row = NativeMenu.Structure(workspace: true)
        row.canOpenDirectory = true
        #expect(!NativeMenu.structure(row).contains { $0.pick == .command(.openDirectory) })

        var file = NativeMenu.Structure()
        file.canOpenDirectory = true
        let entry = NativeMenu.sessions(canCloseSession: false, structure: file).first { $0.pick == .command(.openDirectory) }
        #expect(entry?.title == "Open Directory…" && entry?.enabled == true && entry?.shortcut == "Ctrl+Shift+O")
        #expect(NativeMenu.Command.openDirectory.isStructure)
    }

    @Test func aServerSidebarOffersOnlyItsOwnLaunch() {
        let menu = NativeMenu.sidebar(profiles: profiles, defaultProfile: 0, destination: "WSL Debian / API",
                                       canLaunch: false, canRename: false, canRestart: false, canClose: false)
        #expect(menu.first?.title == "New Session in WSL Debian / API")
        #expect(menu.first?.pick == .sidebarSession && menu.first?.enabled == false)
        #expect(!menu.contains { $0.title == "Local Profiles" || $0.title == "New Session Elsewhere" })
        #expect(menu.last?.pick == .command(.closeSession) && menu.last?.enabled == false)
    }
    @Test func everyCommandNamesItsShortcut() {
        #expect(NativeMenu.Command.allCases.allSatisfy { !$0.title.isEmpty })
        #expect(NativeMenu.Command.allCases.filter { $0.shortcut.isEmpty } == [.clearScrollback, .newServerSession, .renameSession, .restartSession, .editKeymap, .reloadKeymap,
                                                                                      .toggleHorizontalSplit, .closeSplit, .swapPanes,
                                                                                      .newWorkspace, .renameWorkspace, .deleteWorkspace, .toggleFlaggedView,
                                                                                      .focusWorkspace, .toggleWorkspaceFilter, .previousWorkspace, .nextWorkspace,
                                                                                      .newCompanion, .convertCompanion, .selectTheme, .about, .toggleSidebar, .editProfiles,
                                                                                      .copyName, .revealSession, .expandWorkspaces, .collapseWorkspaces,
                                                                                      .toggleWorkspaceCollapse, .clearFlagged, .editFlaggedSessions,
                                                                                      .flagAllSessions, .addToFocus, .clearFocus, .editFocusedWorkspaces,
                                                                                      .newRootSession, .reopenRecent, .clearRecent, .duplicateSession, .duplicateCompanion,
                                                                                      .markForAttention, .editRemotes, .resetLiveSessions,
                                                                                      .editGhosttyConfig, .reloadConfig,
                                                                                      .newWindow, .renameWindow, .deleteWindow, .previousWindow, .nextWindow,
                                                                                      .editHooks, .reloadHooks, .checkForUpdates, .clearStatus, .detachedSessions, .customCommandPalette,
                                                                                      .newRemoteSession, .openRemoteWindow,
                                                                                      .chooseDefaultFolder, .clearDefaultFolder, .setDefaultFolder,
                                                                                      .recreateContainer, .openLog, .pairPhone, .editHostProfiles, .exposeWindow,
                                                                                      .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w, .goToSnoozed,
                                                                                      .firstSession, .lastSession, .previousVisibleSession, .nextVisibleSession, .developerDocumentation, .retryConnection,
                                                                                      .performanceCounters, .logLevel])
    }

    @Test func everyRowHasOneDefaultFolderSubmenuShowingTheFolderSet() {
        func submenu(_ structure: NativeMenu.Structure) -> NativeMenu.Entry? {
            NativeMenu.structure(structure).first { $0.title.hasSuffix("Default Folder") && !$0.children.isEmpty }
        }
        var row = NativeMenu.Structure(workspace: true)
        #expect(submenu(row)?.children.map(\.title) == ["Not Set", "", "Choose…", "Clear"])
        #expect(submenu(row)?.children.last?.enabled == false)

        var session = NativeMenu.Structure(flagged: false)
        session.defaultFolder = #"C:\api"#
        session.sessionFolder = true
        #expect(submenu(session)?.title == "Default Folder")
        #expect(submenu(session)?.children.map(\.title) == [#"C:\api"#, "", "Use This Session's Folder", "Choose…", "Clear"])
        #expect(submenu(session)?.children.first?.enabled == false && submenu(session)?.children.last?.enabled == true)
        #expect(!NativeMenu.structure(session).contains { $0.pick == .command(.setDefaultFolder) })

        session.topLevel = true
        session.sessionFolder = false
        #expect(submenu(session)?.title == "Window Default Folder")
        #expect(submenu(session)?.children.first { $0.pick == .command(.setDefaultFolder) }?.enabled == false)
        row.defaultFolder = #"C:\web"#
        #expect(submenu(row)?.children.first?.title == #"C:\web"#)
    }

    @Test func theIntegrationCasesPostTheseCommandValues() {
        #expect(NativeMenu.Command.editRemotes.rawValue == 71)
        #expect(NativeMenu.Command.resetLiveSessions.rawValue == 72)
        #expect(NativeMenu.Command.editGhosttyConfig.rawValue == 73 && NativeMenu.Command.reloadConfig.rawValue == 74)
        #expect(NativeMenu.Command.editHooks.rawValue == 80 && NativeMenu.Command.reloadHooks.rawValue == 81)
        #expect(NativeMenu.Command.checkForUpdates.rawValue == 82 && NativeMenu.Command.about.rawValue == 45)
        #expect(NativeMenu.Command.newRemoteSession.rawValue == 87 && NativeMenu.Command.openRemoteWindow.rawValue == 88)
        #expect(NativeMenu.Command.attachRemote.rawValue == 89 && NativeMenu.Command.attachRemoteAttention.rawValue == 90)
    }

    @Test func attentionStepsSitInNavigateAndAnIdleRowOffersMarkForAttention() {
        let navigate = NativeMenu.navigate(NativeMenu.View(), sessionCount: 1).map(\.pick)
        #expect(navigate.contains(.command(.previousAttention)) && navigate.contains(.command(.nextAttention)))
        let row = { (idle: Bool) in
            NativeMenu.sidebar(profiles: [], defaultProfile: 0, destination: nil, canLaunch: true, canRename: true,
                               canRestart: true, canClose: true, canMarkForAttention: idle).map(\.pick)
        }
        #expect(row(true).contains(.command(.markForAttention)) && !row(false).contains(.command(.markForAttention)))
    }

    @Test func aStreamedRowOffersRetryConnectionBeforeCloseSession() {
        let row = { (retry: Bool?) in
            NativeMenu.sidebar(profiles: [], defaultProfile: 0, destination: nil, canLaunch: true, canRename: true,
                               canRestart: true, canClose: true, canRetryConnection: retry)
        }
        #expect(!row(nil).contains { $0.pick == .command(.retryConnection) })
        let picks = row(true).map(\.pick)
        let close = picks.firstIndex(of: .command(.closeSession))
        #expect(close.map { picks[$0 - 1] } == .command(.retryConnection))
        #expect(row(true).first { $0.pick == .command(.retryConnection) }?.enabled == true)
        #expect(row(false).first { $0.pick == .command(.retryConnection) }?.enabled == false)
        #expect(NativeMenu.Command.retryConnection.title == "Retry Connection")
    }

    @Test func clearStatusPrecedesCloseSessionAndARowWithAStatusOffersIt() {
        let file = { (status: Bool) in NativeMenu.sessionMenu(canCloseSession: true, canClearStatus: status) }
        let picks = file(true).map(\.pick)
        let close = picks.firstIndex(of: .command(.closeSession))
        #expect(close.map { picks[$0 - 1] } == .command(.clearStatus))
        #expect(file(true).first { $0.pick == .command(.clearStatus) }?.enabled == true)
        #expect(file(false).first { $0.pick == .command(.clearStatus) }?.enabled == false)
        let row = { (status: Bool) in
            NativeMenu.sidebar(profiles: [], defaultProfile: 0, destination: nil, canLaunch: true, canRename: true,
                               canRestart: true, canClose: true, canClearStatus: status).map(\.pick)
        }
        #expect(row(true).contains(.command(.clearStatus)) && !row(false).contains(.command(.clearStatus)))
        let palette = NativeMenu.window(canCloseSession: true, sessionCount: 1, hasSelection: false, canPaste: false,
                                        canClearStatus: true)
        #expect(Palette.commandRows(palette).first { $0.target == .pick(.command(.clearStatus)) }?.enabled == true)
        #expect(WindowsKeymap.actions.contains { $0.command == .clearStatus && $0.action == .clearStatus })
        #expect(NativeMenu.Command.clearStatus.rawValue == NativeMenu.Command.closeWindow.rawValue + 1)
    }

    @Test func thePaletteEnablesTheRemoteAndLiveItemsTheMenusEnable() {
        let commands: [NativeMenu.Command] = [.newRemoteSession, .openRemoteWindow, .attachRemote, .resetLiveSessions]
        let enabled = { (on: Bool) in
            let palette = NativeMenu.window(canCloseSession: false, sessionCount: 1, hasSelection: false, canPaste: false,
                                            canNewRemoteSession: on, canAttachRemote: on,
                                            windows: NativeMenu.windows([], canDelete: false, canOpenRemoteWindow: on), canResetLive: on)
            let rows = Palette.commandRows(palette)
            return commands.map { command in rows.first { $0.target == .pick(.command(command)) }?.enabled }
        }
        #expect(enabled(true) == [true, true, true, true])
        #expect(enabled(false) == [false, false, false, false])
    }
    @Test func openRecentListsClosedSessionsThenWorkspacesAndReopensByIndex() {
        let items = [RecentClosedItem(kind: .workspace, title: "dev", subtitle: nil),
                     RecentClosedItem(kind: .session, title: "build", subtitle: "dev"),
                     RecentClosedItem(kind: .session, title: "docs", subtitle: "")]
        let recent = NativeMenu.recent(items, canUndoClose: false)
        #expect(recent.map(\.title) == ["Open Recent", "Reopen Last Closed Item", "Reopen Closed Item"])
        #expect(recent[0].children.map(\.title) == ["build - dev", "docs", "", "dev", "", "Clear Menu"])
        #expect(recent[0].children.map(\.pick) == [.recent(1), .recent(2), nil, .recent(0), nil, .command(.clearRecent)])
        #expect(recent[1].enabled && !recent[2].enabled && recent[1].shortcut.isEmpty && recent[2].shortcut == "Ctrl+Shift+Z")
        #expect(NativeMenu.Pick(id: NativeMenu.Pick.recent(2).id) == .recent(2))
        let empty = NativeMenu.recent([], canUndoClose: true)
        #expect(!empty[0].enabled && empty[0].children.isEmpty && !empty[1].enabled && empty[2].enabled)
        let file = NativeMenu.sessionMenu(canCloseSession: false, recent: items)
        #expect(file.contains { $0.title == "Open Recent" })
    }

    @Test func openRecentListsAttachedRowsAfterTheLocalEntries() {
        let placement = RemoteRecentClosedItem.Placement(workspaceID: UUID(), workspaceName: "", workspaceIndex: 0, sessionIndex: 0, parentID: nil)
        let remote = [RemoteRecentClosedItem(host: "box", originSessionID: "s1", name: "build", placement: placement)]
        let recent = NativeMenu.recent([RecentClosedItem(kind: .session, title: "docs", subtitle: nil)], remote: remote, canUndoClose: false)
        #expect(recent[0].children.map(\.title) == ["docs", "", "build - box", "", "Clear Menu"])
        #expect(recent[0].children.map(\.pick) == [.recent(0), nil, .recentRemote(0), nil, .command(.clearRecent)])
        #expect(NativeMenu.Pick(id: NativeMenu.Pick.recentRemote(3).id) == .recentRemote(3))
        let only = NativeMenu.recent([], remote: remote, canUndoClose: false)
        #expect(only[0].enabled && only[1].enabled && only[0].children.map(\.pick) == [.recentRemote(0), nil, .command(.clearRecent)])
    }

    @Test func newTopLevelSessionFollowsNewSessionInFile() {
        let titles = NativeMenu.sessionMenu(canCloseSession: false, canNewRootSession: true).map(\.title)
        #expect(titles.firstIndex(of: "New Top-Level Session") == titles.firstIndex(of: "New Session").map { $0 + 1 })
        #expect(NativeMenu.sessionMenu(canCloseSession: false).first { $0.pick == .command(.newRootSession) }?.enabled == false)
        #expect(WindowsKeymap.actions.contains { $0.command == .newRootSession && $0.action == .newRootSession })
        let palette = NativeMenu.window(canCloseSession: false, sessionCount: 1, hasSelection: false, canPaste: false,
                                        canNewRootSession: true)
        #expect(palette.first { $0.pick == .command(.newRootSession) }?.enabled == true)
    }

    @Test func aCompanionMovesUnderAnotherParentByWorkspace() {
        var structure = NativeMenu.Structure(flagged: false, moveTargets: ["Top Level", "dev"])
        #expect(!NativeMenu.structure(structure).contains { $0.title == "Move Under" })
        structure.parents = [NativeMenu.ParentGroup(workspace: "Top Level", sessions: ["a"]), NativeMenu.ParentGroup(workspace: "dev", sessions: ["b", "c"])]
        let under = try! #require(NativeMenu.structure(structure).first { $0.title == "Move Under" })
        #expect(under.children.map(\.title) == ["Top Level", "a", "dev", "b", "c"])
        #expect(under.children.map(\.pick) == [nil, .moveUnder(0), nil, .moveUnder(1), .moveUnder(2)])
        #expect(under.children.map(\.enabled) == [false, true, false, true, true])
        #expect(NativeMenu.Pick(id: NativeMenu.Pick.moveUnder(2).id) == .moveUnder(2))
        #expect(NativeMenu.Pick(id: NativeMenu.Pick.tint(.parts([.icon, .name])).id) == .tint(.parts([.icon, .name])))
    }

    @Test func viewAndTheWorkspaceRowEditTheFocusedSet() {
        var structure = NativeMenu.Structure(workspace: true)
        structure.canFilter = false
        let pick = { (entries: [NativeMenu.Entry], command: NativeMenu.Command) in entries.first { $0.pick == .command(command) } }
        var view = NativeMenu.view(NativeMenu.View(), structure: structure)
        #expect(pick(view, .addToFocus)?.enabled == true && pick(view, .clearFocus)?.enabled == false)
        #expect(pick(view, .editFocusedWorkspaces)?.title == "Edit Focused Workspaces…")
        #expect(pick(NativeMenu.structure(structure), .addToFocus)?.title == "Add to Focus")
        structure.focused = true
        structure.canFilter = true
        view = NativeMenu.view(NativeMenu.View(), structure: structure)
        #expect(pick(view, .addToFocus)?.enabled == false && pick(view, .clearFocus)?.enabled == true)
        #expect(pick(NativeMenu.structure(structure), .addToFocus)?.title == "Remove from Focus")
    }

    @Test func aTopLevelSessionFocusesTheTopLevelSessions() {
        var structure = NativeMenu.Structure(workspace: false, flagged: false)
        structure.rootFocus = false
        let titles = { (entries: [NativeMenu.Entry]) in entries.filter { [.command(.focusWorkspace), .command(.addToFocus)].contains($0.pick) }.map(\.title) }
        #expect(titles(NativeMenu.view(NativeMenu.View(), structure: structure)) == ["Focus Top-Level Sessions", "Add Top-Level Sessions to Focus"])
        var row = structure
        row.workspace = nil
        #expect(titles(NativeMenu.structure(row)) == ["Focus Top-Level Sessions", "Add Top-Level Sessions to Focus"])
        row.rootFocus = true
        #expect(titles(NativeMenu.structure(row)) == ["Focus Top-Level Sessions", "Remove Top-Level Sessions from Focus"])
        structure.rootFocus = true
        #expect(NativeMenu.view(NativeMenu.View(), structure: structure).first { $0.pick == .command(.addToFocus) }?.enabled == false)
    }

    @Test func viewTogglesTerminalZoomWithItsChord() {
        let zoom = { (view: NativeMenu.View) in NativeMenu.view(view).first { $0.pick == .command(.toggleTerminalZoom) } }
        #expect(zoom(NativeMenu.View())?.enabled == false)
        var view = NativeMenu.View()
        view.canZoom = true
        #expect(zoom(view)?.enabled == true && zoom(view)?.checked == false && zoom(view)?.shortcut == "Ctrl+Shift+Enter")
        view.zoomed = true
        #expect(zoom(view)?.checked == true)
    }

    @Test func viewEditsAndClearsTheFlaggedSetAndAWorkspaceFlagsAll() {
        var structure = NativeMenu.Structure(workspace: true)
        let view = NativeMenu.view(NativeMenu.View(), structure: structure)
        let flag = try! #require(view.firstIndex { $0.pick == .command(.toggleFlag) })
        #expect(view[flag + 1].pick == .command(.clearFlagged) && !view[flag + 1].enabled)
        #expect(view[flag + 2].title == "Edit Flagged Sessions…" && view[flag + 2].enabled)
        let flagAll = { NativeMenu.structure(structure).first { $0.pick == .command(.flagAllSessions) } }
        #expect(flagAll()?.title == "Flag All Sessions" && flagAll()?.enabled == false)
        structure.workspaceSessions = true
        structure.allFlagged = true
        #expect(flagAll()?.title == "Unflag All Sessions" && flagAll()?.enabled == true)
        #expect(!NativeMenu.structure(NativeMenu.Structure(workspace: false)).contains { $0.pick == .command(.flagAllSessions) })
    }

    @Test func revealSitsBeforeCloseOnTheRowAndInTheFileMenu() {
        let row = NativeMenu.sidebar(profiles: profiles, defaultProfile: 0, destination: nil, canLaunch: true,
                                     canRename: true, canRestart: false, canClose: true, canReveal: true)
        #expect(Array(row.compactMap(\.pick).suffix(2)) == [.command(.revealSession), .command(.closeSession)])
        #expect(row.first { $0.pick == .command(.revealSession) }?.enabled == true)
        let file = NativeMenu.sessionMenu(canCloseSession: true).compactMap { $0.pick == .command(.revealSession) ? $0 : nil }
        #expect(file.count == 1 && file.first?.enabled == false)
    }

    @Test func workspaceFoldIsTitledForWhatItDoesAndNeedsWorkspaceRows() {
        var structure = NativeMenu.Structure(workspace: true)
        structure.workspaceRows = true
        structure.collapsed = true
        let view = NativeMenu.view(NativeMenu.View(), structure: structure)
        #expect(view.first { $0.pick == .command(.toggleWorkspaceCollapse) }?.title == "Expand Workspace")
        let bulk = view.filter { $0.pick == .command(.expandWorkspaces) || $0.pick == .command(.collapseWorkspaces) }.map(\.enabled)
        #expect(bulk == [true, true])
        let row = NativeMenu.structure(structure).first { $0.pick == .command(.toggleWorkspaceCollapse) }
        #expect(row?.title == "Expand Workspace" && row?.enabled == true)
        structure.collapsed = false
        structure.workspaceRows = false
        let flat = NativeMenu.view(NativeMenu.View(), structure: structure)
        let fold = flat.first { $0.pick == .command(.toggleWorkspaceCollapse) }
        #expect(fold?.title == "Collapse Workspace" && fold?.enabled == false)
        #expect(flat.first { $0.pick == .command(.expandWorkspaces) }?.enabled == false)
    }

    @Test func fullScreenIsTitledForWhatItDoesOnF11() {
        var view = NativeMenu.View()
        let enter = NativeMenu.view(view).first { $0.pick == .command(.toggleFullscreen) }
        #expect(enter?.title == "Enter Full Screen" && enter?.shortcut == "F11")
        view.fullscreen = true
        #expect(NativeMenu.view(view).first { $0.pick == .command(.toggleFullscreen) }?.title == "Exit Full Screen")
    }

    @Test func tintSubmenuChecksTheRowsColorAndPlacement() {
        var structure = NativeMenu.Structure(flagged: false)
        structure.tints = [nil]
        structure.tintPlacement = [.name]
        let untinted = try! #require(NativeMenu.structure(structure).first { $0.title == "Tint" }?.children)
        #expect(untinted.first { $0.checked }?.title == "None")
        let showOn = untinted.filter { if case .tint(.parts) = $0.pick { true } else { false } }
        #expect(showOn.map(\.title) == ["Icon", "Name", "Icon and Name"] && showOn.allSatisfy { !$0.enabled })
        #expect(showOn.first { $0.checked }?.title == "Name")
        #expect(untinted.first { $0.title == "Teal" }?.swatch == .named(.teal))
        structure.tints = [SidebarTint(color: TintValue(rawValue: "#ab12cd")!, parts: [.icon, .name])]
        let tinted = try! #require(NativeMenu.structure(structure).first { $0.title == "Tint" }?.children)
        #expect(tinted.filter(\.checked).map(\.title) == ["Custom #ab12cd", "Icon and Name"])
        #expect(!NativeMenu.structure(NativeMenu.Structure(workspace: false)).contains { $0.title == "Tint" })
    }

    @Test func pinkIsAgtermsOwnSoItStaysApartFromRed() {
        #expect(TintValue.named(.pink).rgb(dark: false) == 0xF050B0 && TintValue.named(.pink).rgb(dark: true) == 0xFF7AC6)
        #expect(TintValue.named(.red).rgb(dark: false) == 0xFF3B30)
    }

    @Test func tintPicksRoundTripTheirMenuIds() {
        let choices: [TintChoice] = TintColor.allCases.map { .color($0) } + [.color(nil), .custom, .parts([.icon]), .parts([.name]), .parts([.icon, .name])]
        let picks = choices.map { NativeMenu.Pick.tint($0) }
        #expect(picks.map { NativeMenu.Pick(id: $0.id) } == picks)
        #expect(Set(picks.map(\.id)).count == picks.count)
        let current = SidebarTint(color: .blue, parts: [.name])
        #expect(TintChoice.color(.red).applied(to: current, startingOn: [.icon]) == SidebarTint(color: .red, parts: [.name]))
        #expect(TintChoice.color(.red).applied(to: nil, startingOn: [.icon, .name]) == SidebarTint(color: .red, parts: [.icon, .name]))
        #expect(TintChoice.parts([.icon]).applied(to: nil, startingOn: [.name]) == nil)
    }

    @Test func copyNameFollowsRenameOnSessionAndWorkspaceRows() {
        let session = NativeMenu.sidebar(profiles: profiles, defaultProfile: 0, destination: nil,
                                         canLaunch: true, canRename: true, canRestart: true, canClose: true).compactMap(\.pick)
        let rename = try! #require(session.firstIndex(of: .command(.renameSession)))
        #expect(session[rename + 1] == .command(.copyName))
        let named = NativeMenu.structure(NativeMenu.Structure(workspace: true))
        let index = try! #require(named.firstIndex { $0.pick == .command(.renameWorkspace) })
        #expect(named[index + 1].pick == .command(.copyName) && named[index + 1].enabled)
        #expect(NativeMenu.structure(NativeMenu.Structure(workspace: false)).first { $0.pick == .command(.copyName) }?.enabled == false)
        #expect(!NativeMenu.structure(NativeMenu.Structure(flagged: false)).contains { $0.pick == .command(.copyName) })
    }

    // umputun/agterm#1240 (#693): Dashboard is disabled with nothing in scope, and stays enabled while open so it closes
    @Test func dashboardIsDisabledWithNothingToShowButNotWhileOpen() {
        let dashboard: (NativeMenu.View) -> NativeMenu.Entry? = { view in
            NativeMenu.navigate(view, sessionCount: 1).first { $0.pick == .command(.dashboard) }
        }
        #expect(dashboard(.init(canDashboard: false))?.enabled == false)
        #expect(dashboard(.init(canDashboard: true))?.enabled == true)
        #expect(dashboard(.init(canDashboard: false, dashboardOpen: true))?.enabled == true)
    }

    @Test func viewOwnsDisplayActionsAndNavigateOwnsSessionAndPaneMovement() {
        let state = NativeMenu.View(canSplit: true, hasSplit: true, scratchShown: true, canDashboard: true)
        let view = NativeMenu.view(state)
        #expect(view.first { $0.pick == .command(.toggleSplit) }?.shortcut == "Ctrl+Shift+D")
        #expect(view.first { $0.pick == .command(.toggleScratch) }?.checked == true)
        #expect(view.contains { $0.pick == .command(.find) })
        #expect(view.first { $0.pick == .command(.toggleSidebar) }?.title == "Hide Sidebar")
        #expect(NativeMenu.view(.init(sidebarVisible: false)).first { $0.pick == .command(.toggleSidebar) }?.title == "Show Sidebar")
        #expect(view.contains { $0.pick == .command(.selectTheme) })
        #expect(!view.contains { $0.pick == .command(.dashboard) || $0.pick == .command(.focusRightPane) })
        let nav = NativeMenu.navigate(state, sessionCount: 2)
        for command: NativeMenu.Command in [.dashboard, .focusRightPane, .previousSession, .nextSession] {
            #expect(nav.first { $0.pick == .command(command) }?.enabled == true)
        }
        #expect(!nav.contains { $0.pick == .command(.find) })
        #expect(NativeMenu.view(.init()).first { $0.pick == .command(.toggleSplit) }?.enabled == false)
    }

    @Test func fontStepsStayInRange() {
        #expect(NativeMenu.points(after: .fontBigger, from: 11) == 12)
        #expect(NativeMenu.points(after: .fontBigger, from: 36) == 36)
        #expect(NativeMenu.points(after: .fontSmaller, from: 6) == 6)
        #expect(NativeMenu.points(after: .fontReset, from: 20) == NativeMenu.defaultPoints)
        #expect(NativeMenu.points(after: .copy, from: 14) == 14)
    }

    @Test func quitAsksOnlyWhileLocalSessionsRun() throws {
        #expect(NativeMenu.quitQuestion(runningLocalSessions: 0) == nil)
        let one = try #require(NativeMenu.quitQuestion(runningLocalSessions: 1))
        #expect(one.title == "Quit agterm?")
        #expect(one.detail.hasPrefix("A local session is still running and will end."))
        #expect(one.detail.hasSuffix("You can turn this confirmation back on in Settings ▸ General."))
        #expect(NativeMenu.quitQuestion(runningLocalSessions: 3)?.detail.hasPrefix("3 local sessions") == true)
    }

    @Test func altF4ClosesTheWindowAndCtrlShiftQQuits() {
        #expect(WindowsKeymap.fixedCommand(for: Chord(mods: [.option], key: "f4"), hasSelection: false) == .closeWindow)
        #expect(WindowsKeymap.fixedCommand(for: Chord(mods: [.control, .shift], key: "q"), hasSelection: false) == .quit)
        #expect(NativeMenu.Command.closeWindow.shortcut == "Alt+F4" && NativeMenu.Command.quit.shortcut == "Ctrl+Shift+Q")
    }

    @Test func quitAndSettingsChordsWorkOutsideATerminalButEditingAndAltF4DoNot() {
        #expect(WindowsKeymap.fixedWindowCommand(for: Chord(mods: [.control, .shift], key: "q")) == .quit)
        #expect(WindowsKeymap.fixedWindowCommand(for: Chord(mods: [.control], key: ",")) == .settings)
        #expect(WindowsKeymap.fixedWindowCommand(for: Chord(mods: [.option], key: "f4")) == nil)
        #expect(WindowsKeymap.fixedWindowCommand(for: Chord(mods: [.control, .shift], key: "v")) == nil)
    }

    @Test func windowCloseAsksAboutTheWindowNotTheApp() throws {
        #expect(NativeMenu.windowCloseQuestion(window: "Work", runningLocalSessions: 0) == nil)
        let one = try #require(NativeMenu.windowCloseQuestion(window: "Work", runningLocalSessions: 1))
        #expect(one.title == "Close \u{201C}Work\u{201D}?")
        #expect(one.detail == NativeMenu.quitQuestion(runningLocalSessions: 1)?.detail)
    }

    @Test func closingAServerSessionOffersDetachAndTerminateAsOnAMac() {
        let open = AppDialog.detachOrTerminate("“api”", host: "WSL Ubuntu", terminateBlocked: nil, undoable: true)
        #expect(open.title == "Close “api” on WSL Ubuntu?")
        #expect(open.buttons.map(\.id) == ["detach", "terminate", "cancel"] && open.defaultID == "detach" && open.cancelID == "cancel")
        #expect(open.destructiveID == "terminate" && open.message?.contains("Session > Remote > Detached Sessions brings it back") == true)
        let offline = AppDialog.detachOrTerminate("“api”", host: "WSL Ubuntu", terminateBlocked: "Terminate needs a connection to WSL Ubuntu.",
                                                  undoable: true)
        #expect(offline.buttons.map(\.id) == ["detach", "cancel"] && offline.destructiveID == nil)
        #expect(offline.message?.hasSuffix("Terminate needs a connection to WSL Ubuntu.") == true)
    }

    @Test func remoteGathersTheRemotePickersAndDetachedSessions() {
        let remote = { (on: Bool) in
            NativeMenu.sessions(canCloseSession: true, canOpenDetached: on, canNewRemoteSession: on, canAttachRemote: on,
                                canRecreateContainer: on).first { $0.title == "Remote" }?.children ?? []
        }
        #expect(remote(true).map(\.pick) == [.command(.newRemoteSession), .command(.attachRemote), .command(.attachRemoteAttention),
                                             .command(.detachedSessions), nil, .command(.recreateContainer)])
        #expect(remote(true).filter { $0.pick != nil }.allSatisfy(\.enabled) && remote(false).filter { $0.pick != nil }.allSatisfy { !$0.enabled })
        #expect(remote(true).dropFirst().prefix(2).map(\.shortcut) == ["Ctrl+Shift+R", "Ctrl+Alt+Shift+R"])
        for command: NativeMenu.Command in [.attachRemote, .attachRemoteAttention, .newRemoteSession, .openRemoteWindow, .detachedSessions] {
            #expect(WindowsKeymap.actions.contains { $0.command == command })
        }
    }
    @Test func renameIsEnabledByTheCaller() {
        #expect(NativeMenu.sessions(canCloseSession: true)
            .first { $0.pick == .command(.renameSession) }?.enabled == false)
        #expect(NativeMenu.sessions(canCloseSession: true, canRenameSession: true)
            .first { $0.pick == .command(.renameSession) }?.enabled == true)
    }

    @Test func theDefaultProfileCarriesTheShortcutAndTheCheck() {
        let menu = NativeMenu.sessions(host: .local(profiles, defaultProfile: 1), canCloseSession: false)[0].children
        #expect(menu.prefix(2).map(\.shortcut) == profiles.indices.map { $0 == 1 ? "Ctrl+N" : "" })
        let defaults = try! #require(menu.first { $0.title == "Default Profile" })
        #expect(defaults.children.map(\.checked) == profiles.indices.map { $0 == 1 })
        #expect(defaults.children[1].pick == .defaultProfile(1))
        #expect(NativeMenu.Pick(id: NativeMenu.Pick.defaultProfile(1).id) == .defaultProfile(1))
    }

    @Test func aRemotesChosenDefaultWinsWhileListed() {
        let remote = RemoteProfiles(names: ["bash", "zsh"], serverDefault: "bash", editorCommand: nil)
        #expect(remote.defaultIndex(chosen: "ZSH") == 1 && remote.defaultIndex(chosen: "gone") == 0)
    }

    @Test func aMissingDefaultProfileFallsBackToTheFirst() {
        #expect(NativeMenu.defaultProfile(named: profiles[1].name.uppercased(), in: profiles) == 1)
        #expect(NativeMenu.defaultProfile(named: "Gone", in: profiles) == 0)
        #expect(NativeMenu.defaultProfile(named: nil, in: profiles) == 0)
    }

    @Test func restartIsEnabledByTheCaller() {
        let menu = { (restart: Bool) in
            NativeMenu.window(canCloseSession: true, sessionCount: 1, canRestartSession: restart, hasSelection: false,
                              canPaste: false).first { $0.pick == .command(.restartSession) }
        }
        #expect(menu(false)?.enabled == false)
        #expect(menu(true)?.enabled == true && menu(true)?.shortcut == "")
    }

    @Test func windowTintIsInTheMenuAndOnlyItsNamedRowsInThePalette() {
        let windows = NativeMenu.windows([.init(name: "prod", open: true)], canDelete: false, tint: SidebarTint(color: .named(.red), parts: [.name]))
        let tint = windows.first { $0.title == "Tint" }
        #expect(tint?.children.first { $0.pick == .windowTint(.color(.red)) }?.checked == true)
        #expect(tint?.children.first { $0.pick == .windowTint(.parts([.name])) }?.checked == true)
        let rows = Palette.commandRows(windows + NativeMenu.windowTints()).map(\.title)
        #expect(rows.contains("Tint Window: Red") && !rows.contains { $0.hasPrefix("Tint ›") })
    }

    @Test func paletteShowOnRowsActOnlyOnATintedWindow() {
        let showOn = { (tint: SidebarTint?) in NativeMenu.windowTints(tint).filter { $0.title.hasPrefix("Tint Window: Show On") } }
        #expect(showOn(nil).map(\.title) == ["Tint Window: Show On Icon", "Tint Window: Show On Name", "Tint Window: Show On Icon and Name"])
        #expect(showOn(nil).allSatisfy { !$0.enabled })
        #expect(showOn(SidebarTint(color: .red)).allSatisfy { $0.enabled })
        #expect(showOn(SidebarTint(color: .red))[1].pick == .windowTint(.parts([.name])))
    }

    @Test func anUntintedWindowStartsOnItsName() {
        let tint = NativeMenu.windows([.init(name: "prod", open: true)], canDelete: false).first { $0.title == "Tint" }
        #expect(tint?.children.first { $0.pick == .windowTint(.parts([.name])) }?.checked == true)
        #expect(TintChoice.color(.red).applied(to: nil, startingOn: SidebarTint.windowPlacement) == SidebarTint(color: .red, parts: [.name]))
    }

    @Test func theTitleBarMenuActsOnItsWindow() {
        let menu = NativeMenu.windowContext(canRename: false, canDelete: true, tint: nil)
        #expect(menu.map(\.title) == ["New Session", "New Window", "", "Rename Window…", "Show to Other Hosts", "Tint", "", "Close Window",
                                      "Delete Window"])
        #expect(menu.first { $0.title == "Rename Window…" }?.enabled == false)
        #expect(menu.first { $0.title == "Tint" }?.children.contains { $0.pick == .windowTint(.color(.blue)) } == true)
    }

    @Test func theWindowMenuOpensWithTheWindowLibrary() {
        let menu = NativeMenu.windows([.init(name: "window 1", open: true), .init(name: "notes", open: false)], canDelete: false)
        #expect(menu.contains { $0.pick == .command(.closeWindow) })
        #expect(menu.compactMap(\.pick).prefix(4) == [.command(.newWindow), .command(.openRemoteWindow), .command(.renameWindow),
                                                       .command(.exposeWindow)])
        let library = menu[1].children
        #expect(menu[1].title == "Open Window" && library.map(\.title) == ["window 1", "notes"] && library.map(\.checked) == [true, false])
        #expect(library.map(\.pick) == [.openWindow(0), .openWindow(1)])
        #expect(menu.first { $0.pick == .command(.deleteWindow) }?.enabled == false)
        let server = NativeMenu.windows([.init(name: "window 1", open: true)], canRename: false, canDelete: false)
        #expect(server.first { $0.pick == .command(.renameWindow) }?.enabled == false)
        #expect(!NativeMenu.sessionMenu(canCloseSession: false).contains { $0.pick == .command(.newWindow) || $0.pick == .command(.pairPhone) })
    }
    @Test func openWindowPicksRoundTripThroughTheirMenuIDs() {
        for pick: NativeMenu.Pick in [.openWindow(0), .openWindow(7), .goToWindow(0), .goToWindow(3), .moveUnder(2), .command(.nextWindow)] {
            #expect(NativeMenu.Pick(id: pick.id) == pick)
        }
    }

    @Test func theWindowMenuListsTheOpenWindowsAfterTheWindowSteps() {
        let menu = NativeMenu.windows([], canDelete: false, canStepWindows: true, openWindows: ["window 1", "notes", "Ubuntu"], currentWindow: 1)
        guard let next = menu.firstIndex(where: { $0.pick == .command(.nextWindow) }) else { Issue.record("no Next Window"); return }
        let section = Array(menu[(next + 1)...])
        #expect(section.map(\.title) == ["", "window 1", "notes", "Ubuntu"])
        #expect(section.map(\.pick) == [nil, .goToWindow(0), .goToWindow(1), .goToWindow(2)])
        #expect(section.map(\.checked) == [false, false, true, false])
        let lone = NativeMenu.windows([], canDelete: false, openWindows: ["window 1"], currentWindow: 0)
        #expect(!lone.contains { if case .goToWindow? = $0.pick { true } else { false } })
        #expect(!NativeMenu.navigate(.init(), sessionCount: 1).contains { $0.pick == .command(.nextWindow) })
    }
    @Test func backAndForwardFollowTheNextSessionAndTheWindowsHistory() {
        var view = NativeMenu.View()
        view.canGoBack = true
        let nav = NativeMenu.navigate(view, sessionCount: 2)
        guard let next = nav.firstIndex(where: { $0.pick == .command(.nextSession) }) else { Issue.record("no Next Session"); return }
        #expect(nav[next + 1].pick == .command(.sessionBack) && nav[next + 2].pick == .command(.sessionForward))
        #expect(nav[next + 1].enabled && !nav[next + 2].enabled)
        #expect(NativeMenu.Command.sessionBack.shortcut == "Ctrl+Shift+[" && NativeMenu.Command.sessionForward.shortcut == "Ctrl+Shift+]")
    }

    @Test func windowSteppingNeedsAnotherOpenWindow() {
        for steps in [false, true] {
            let menu = NativeMenu.windows([], canDelete: false, canStepWindows: steps)
            #expect(menu.first { $0.pick == .command(.previousWindow) }?.enabled == steps)
            #expect(menu.first { $0.pick == .command(.nextWindow) }?.enabled == steps)
        }
    }
    @Test func theCustomCommandsMenuPutsTheMostRunOnTopOnceTheyOutnumberTheLimit() {
        let few = (1...3).map { CustomCommand(name: "c\($0)", command: "x", shortcut: $0 == 1 ? "ctrl+alt+1" : "") }
        var usage = CustomCommandUsage()
        usage.record(few[2])
        #expect(NativeMenu.customCommands(few, usage: usage).map(\.title) == ["c1", "c2", "c3"])
        #expect(NativeMenu.customCommands(few, usage: usage).first?.shortcut == "ctrl+alt+1")
        let many = (1...7).map { CustomCommand(name: "c\($0)", command: "x", shortcut: "") }
        usage.record(many[5])
        usage.record(many[2])
        let menu = NativeMenu.customCommands(many, usage: usage)
        #expect(menu.map(\.title) == ["c3", "c6", "", "c1", "c2", "c4", "c5", "c7"])
        #expect(menu[0].pick == .customCommand(2) && NativeMenu.Pick(id: NativeMenu.Pick.customCommand(6).id) == .customCommand(6))
    }
}
