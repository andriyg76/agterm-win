import agtermCore

/// NativeMenu is what the native window's menus hold: the terminal's context menu, the title-bar menus, and the
/// commands those add. Commands without a standard shortcut remain available from the menus.
public enum NativeMenu {
    public enum Command: Int, CaseIterable, Sendable {
        case copy = 1, paste, selectAll, clearScrollback, fontBigger, fontSmaller, fontReset, newSession, newServerSession, renameSession, restartSession, closeSession, nextSession, previousSession, find, quit,
             editKeymap, reloadKeymap, settings, sessionPalette, commandPalette, toggleSplit, toggleHorizontalSplit, closeSplit, swapPanes,
             focusLeftPane, focusRightPane, toggleScratch, quickTerminal, dashboard, toggleOverlay, newWorkspace, renameWorkspace,
             deleteWorkspace, toggleFlag, toggleFlaggedView, focusWorkspace, toggleWorkspaceFilter, previousWorkspace, nextWorkspace,
             newCompanion, convertCompanion, attentionPalette, selectTheme, about, toggleSidebar, editProfiles, copyName, revealSession,
             expandWorkspaces, collapseWorkspaces, toggleWorkspaceCollapse, toggleFullscreen, clearFlagged, editFlaggedSessions,
             flagAllSessions, addToFocus, clearFocus, editFocusedWorkspaces, toggleTerminalZoom, openDirectory, newRootSession,
             reopenRecent, undoClose, clearRecent, duplicateSession, duplicateCompanion, previousAttention, nextAttention,
             markForAttention, editRemotes, resetLiveSessions, editGhosttyConfig, reloadConfig, newWindow, renameWindow, deleteWindow,
             previousWindow, nextWindow, editHooks, reloadHooks, checkForUpdates, closeWindow, clearStatus, detachedSessions, customCommandPalette,
             newRemoteSession, openRemoteWindow, attachRemote, attachRemoteAttention, chooseDefaultFolder, clearDefaultFolder, setDefaultFolder,
             sessionBack, sessionForward, recreateContainer, openLog, pairPhone, editHostProfiles, exposeWindow,
             snooze1h, snooze4h, snooze8h, snooze1d, snooze2d, snooze1w, goToSnoozed, firstSession, lastSession, previousVisibleSession, nextVisibleSession, developerDocumentation, retryConnection, reloadPage,
             performanceCounters, logLevel

        public var title: String {
            switch self {
            case .copy: L10n.t("menu.command.copy")
            case .paste: L10n.t("menu.command.paste")
            case .selectAll: L10n.t("menu.command.selectAll")
            case .clearScrollback: L10n.t("menu.command.clearScrollback")
            case .fontBigger: L10n.t("menu.command.fontBigger")
            case .fontSmaller: L10n.t("menu.command.fontSmaller")
            case .fontReset: L10n.t("menu.command.fontReset")
            case .newSession: L10n.t("menu.command.newSession")
            case .newServerSession: L10n.t("menu.command.newServerSession")
            case .renameSession: L10n.t("menu.command.renameSession")
            case .restartSession: L10n.t("menu.command.restartSession")
            case .closeSession: L10n.t("menu.command.closeSession")
            case .nextSession: L10n.t("menu.command.nextSession")
            case .previousSession: L10n.t("menu.command.previousSession")
            case .find: L10n.t("menu.command.find")
            case .quit: L10n.t("menu.command.quit")
            case .editKeymap: L10n.t("menu.command.editKeymap")
            case .editProfiles: L10n.t("menu.command.editProfiles")
            case .reloadKeymap: L10n.t("menu.command.reloadKeymap")
            case .settings: L10n.t("menu.command.settings")
            case .selectTheme: L10n.t("menu.command.selectTheme")
            case .about: L10n.t("menu.command.about")
            case .toggleSidebar: L10n.t("menu.command.toggleSidebar")
            case .sessionPalette: L10n.t("menu.command.sessionPalette")
            case .commandPalette: L10n.t("menu.command.commandPalette")
            case .attentionPalette: L10n.t("menu.command.attentionPalette")
            case .toggleSplit: L10n.t("menu.command.toggleSplit")
            case .toggleHorizontalSplit: L10n.t("menu.command.toggleHorizontalSplit")
            case .closeSplit: L10n.t("menu.command.closeSplit")
            case .swapPanes: L10n.t("menu.command.swapPanes")
            case .focusLeftPane: L10n.t("menu.command.focusLeftPane")
            case .focusRightPane: L10n.t("menu.command.focusRightPane")
            case .toggleScratch: L10n.t("menu.command.toggleScratch")
            case .toggleOverlay: L10n.t("menu.command.toggleOverlay")
            case .reloadPage: L10n.t("menu.command.reloadPage")
            case .quickTerminal: L10n.t("menu.command.quickTerminal")
            case .dashboard: L10n.t("menu.command.dashboard")
            case .newWorkspace: L10n.t("menu.command.newWorkspace")
            case .renameWorkspace: L10n.t("menu.command.renameWorkspace")
            case .deleteWorkspace: L10n.t("menu.command.deleteWorkspace")
            case .toggleFlag: L10n.t("menu.command.toggleFlag")
            case .toggleFlaggedView: L10n.t("menu.command.toggleFlaggedView")
            case .clearFlagged: L10n.t("menu.command.clearFlagged")
            case .editFlaggedSessions: L10n.t("menu.command.editFlaggedSessions")
            case .flagAllSessions: L10n.t("menu.command.flagAllSessions")
            case .addToFocus: L10n.t("menu.command.addToFocus")
            case .clearFocus: L10n.t("menu.command.clearFocus")
            case .editFocusedWorkspaces: L10n.t("menu.command.editFocusedWorkspaces")
            case .focusWorkspace: L10n.t("menu.command.focusWorkspace")
            case .toggleWorkspaceFilter: L10n.t("menu.command.toggleWorkspaceFilter")
            case .previousWorkspace: L10n.t("menu.command.previousWorkspace")
            case .nextWorkspace: L10n.t("menu.command.nextWorkspace")
            case .newCompanion: L10n.t("menu.command.newCompanion")
            case .convertCompanion: L10n.t("menu.command.convertCompanion")
            case .copyName: L10n.t("menu.command.copyName")
            case .revealSession: L10n.t("menu.command.revealSession")
            case .expandWorkspaces: L10n.t("menu.command.expandWorkspaces")
            case .collapseWorkspaces: L10n.t("menu.command.collapseWorkspaces")
            case .toggleWorkspaceCollapse: L10n.t("menu.command.toggleWorkspaceCollapse")
            case .toggleFullscreen: L10n.t("menu.command.toggleFullscreen")
            case .toggleTerminalZoom: L10n.t("menu.command.toggleTerminalZoom")
            case .openDirectory: L10n.t("menu.command.openDirectory")
            case .newWindow: L10n.t("menu.command.newWindow")
            case .renameWindow: L10n.t("menu.command.renameWindow")
            case .exposeWindow: L10n.t("menu.command.exposeWindow")
            case .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w:
                L10n.t("menu.command.snoozeFor", ["duration": NativeMenu.snoozeDuration(snoozePreset ?? "")])
            case .goToSnoozed: L10n.t("menu.command.goToSnoozed")
            case .deleteWindow: L10n.t("menu.command.deleteWindow")
            case .closeWindow: L10n.t("menu.command.closeWindow")
            case .customCommandPalette: L10n.t("menu.command.customCommandPalette")
            case .newRemoteSession: L10n.t("menu.command.newRemoteSession")
            case .openRemoteWindow: L10n.t("menu.command.openRemoteWindow")
            case .attachRemote: L10n.t("menu.command.attachRemote")
            case .attachRemoteAttention: L10n.t("menu.command.attachRemoteAttention")
            case .chooseDefaultFolder: L10n.t("menu.command.chooseDefaultFolder")
            case .clearDefaultFolder: L10n.t("menu.command.clearDefaultFolder")
            case .setDefaultFolder: L10n.t("menu.command.setDefaultFolder")
            case .previousWindow: L10n.t("menu.command.previousWindow")
            case .nextWindow: L10n.t("menu.command.nextWindow")
            case .sessionBack: L10n.t("menu.command.sessionBack")
            case .sessionForward: L10n.t("menu.command.sessionForward")
            case .firstSession: L10n.t("menu.command.firstSession")
            case .lastSession: L10n.t("menu.command.lastSession")
            case .previousVisibleSession: L10n.t("menu.command.previousVisibleSession")
            case .nextVisibleSession: L10n.t("menu.command.nextVisibleSession")
            case .developerDocumentation: L10n.t("menu.command.developerDocumentation")
            case .recreateContainer: L10n.t("menu.command.recreateContainer")
            case .openLog: L10n.t("menu.command.openLog")
            case .performanceCounters: L10n.t("menu.command.performanceCounters")
            case .logLevel: L10n.t("menu.command.logLevel")
            case .newRootSession: L10n.t("menu.command.newRootSession")
            case .reopenRecent: L10n.t("menu.command.reopenRecent")
            case .undoClose: L10n.t("menu.command.undoClose")
            case .clearRecent: L10n.t("menu.command.clearRecent")
            case .duplicateSession: L10n.t("menu.command.duplicateSession")
            case .duplicateCompanion: L10n.t("menu.command.duplicateCompanion")
            case .previousAttention: L10n.t("menu.command.previousAttention")
            case .nextAttention: L10n.t("menu.command.nextAttention")
            case .markForAttention: L10n.t("menu.command.markForAttention")
            case .clearStatus: L10n.t("menu.command.clearStatus")
            case .editRemotes: L10n.t("menu.command.editRemotes")
            case .editGhosttyConfig: L10n.t("menu.command.editGhosttyConfig")
            case .reloadConfig: L10n.t("menu.command.reloadConfig")
            case .editHooks: L10n.t("menu.command.editHooks")
            case .reloadHooks: L10n.t("menu.command.reloadHooks")
            case .checkForUpdates: L10n.t("menu.command.checkForUpdates")
            case .resetLiveSessions: L10n.t("menu.command.resetLiveSessions")
            case .detachedSessions: L10n.t("menu.command.detachedSessions")
            case .pairPhone: L10n.t("menu.command.pairPhone")
            case .editHostProfiles: L10n.t("menu.command.editHostProfiles")
            case .retryConnection: L10n.t("menu.command.retryConnection")
            }
        }

        /// snoozePreset is a Snooze for item's `SessionSnooze.presets` name.
        public var snoozePreset: String? {
            switch self {
            case .snooze1h: "1h"
            case .snooze4h: "4h"
            case .snooze8h: "8h"
            case .snooze1d: "1d"
            case .snooze2d: "2d"
            case .snooze1w: "1w"
            default: nil
            }
        }

        /// isStructure is a workspace, flag, companion or snooze command, which acts on a sidebar row.
        public var isStructure: Bool {
            switch self {
            case .newWorkspace, .renameWorkspace, .deleteWorkspace, .focusWorkspace, .toggleWorkspaceFilter, .toggleFlaggedView,
                 .previousWorkspace, .nextWorkspace, .toggleFlag, .newCompanion, .duplicateSession, .duplicateCompanion, .convertCompanion,
                 .expandWorkspaces,
                 .collapseWorkspaces, .toggleWorkspaceCollapse, .clearFlagged, .flagAllSessions, .addToFocus, .clearFocus, .openDirectory,
                 .chooseDefaultFolder, .clearDefaultFolder, .setDefaultFolder: true
            default: snoozePreset != nil
            }
        }

        /// shortcut is the shipped first chord's label; the keymap's own come in as `Shortcuts`.
        public var shortcut: String {
            if let action = WindowsKeymap.actions.first(where: { $0.command == self })?.action {
                return action.windowsDefaultChord.map(WindowsKeymap.label) ?? ""
            }
            switch self {
            case .copy: return WindowsKeymap.label(.init(mods: [.control, .shift], key: "c"))
            case .paste: return WindowsKeymap.label(.init(mods: [.control, .shift], key: "v"))
            case .selectAll: return WindowsKeymap.label(.init(mods: [.control, .shift], key: "a"))
            case .settings: return WindowsKeymap.label(.init(mods: [.control], key: ","))
            case .closeWindow: return WindowsKeymap.label(.init(mods: [.option], key: "f4"))
            case .quit: return WindowsKeymap.label(.init(mods: [.control, .shift], key: "q"))
            default: return ""
            }
        }
    }

    /// rootLabel is `ControlWorkspaceNode.rootLabel` as the interface shows it; the control API keeps the English.
    public static var rootLabel: String { L10n.t("sidebar.rootLabel") }

    /// snoozeDuration is a `SessionSnooze.presets` name as the menus show it ("1 Hour", "2 Days"), the localized form of
    /// `SessionSnooze.presetTitle`.
    public static func snoozeDuration(_ name: String) -> String {
        guard let count = Int(name.dropLast()), let unit = name.last else { return name }
        let key = switch unit {
        case "h": "menu.snooze.hours"
        case "d": "menu.snooze.days"
        default: "menu.snooze.weeks"
        }
        return L10n.plural(key, count: count)
    }

    /// Pick is what choosing an entry does: run a command, start a new session from a launch profile, or start or open
    /// a session on one of the `servers` the menu was given, by index.
    public enum Pick: Equatable, Sendable {
        case command(Command)
        case profile(Int)
        case defaultProfile(Int)
        case startServer(Int)
        case serverSession(Int)
        case sidebarSession
        case moveToWorkspace(Int)
        /// moveUnder is a companion's Move Under item, by its index among the offered parents.
        case moveUnder(Int)
        case tint(TintChoice)
        /// windowTint is the window section's Tint submenu, for the window the menu belongs to.
        case windowTint(TintChoice)
        /// openWindow is an Open Window entry, by its index in the window library.
        case openWindow(Int)
        /// goToWindow is a Navigate window item, by its index among the open windows the menu was given.
        case goToWindow(Int)
        /// recent is an Open Recent item, by its index in the Recent Closed list the menu was given.
        case recent(Int)
        /// customCommand is a row of the Custom Commands button's menu, by the command's index in keymap.conf.
        case customCommand(Int)
        /// recentSession is a row of the recent-sessions button's menu, by its index among the sessions the menu was given.
        case recentSession(Int)
        /// recentRemote is an Open Recent Remote Sessions item, by its index among the attached rows' entries the menu was given.
        case recentRemote(Int)
        /// localProfile is New Session Elsewhere's Local Profiles item, by its index among this PC's profiles.
        case localProfile(Int)
        /// snoozed is an action on a row of the Snoozed list, by the row's index among those the menu was given.
        case snoozed(Int, SnoozedAction)
        /// reviewButton is a review strip button behind "…", by its index among those the menu was given.
        case reviewButton(Int)

        static let sidebarSessionID = 999
        static let profileBase = 1000
        static let defaultProfileBase = 2000
        static let startServerBase = 3000
        static let serverSessionBase = 4000
        static let moveToWorkspaceBase = 5000
        static let tintBase = 6000
        static let moveUnderBase = 7000
        static let recentBase = 8000
        static let openWindowBase = 9000
        static let goToWindowBase = 10000
        static let customCommandBase = 11000
        static let recentSessionBase = 12000
        static let windowTintBase = 13000
        static let recentRemoteBase = 14000
        static let localProfileBase = 15000
        static let snoozedBase = 16000
        // above the snoozed rows, below 0x10000, where a Win32 menu id ends
        static let reviewButtonBase = 60000

        /// id is the Win32 menu item id; 0 is reserved for a dismissed menu.
        public var id: Int {
            switch self {
            case .command(let command): command.rawValue
            case .profile(let index): Self.profileBase + index
            case .defaultProfile(let index): Self.defaultProfileBase + index
            case .startServer(let index): Self.startServerBase + index
            case .serverSession(let index): Self.serverSessionBase + index
            case .sidebarSession: Self.sidebarSessionID
            case .moveToWorkspace(let index): Self.moveToWorkspaceBase + index
            case .tint(let choice): Self.tintBase + choice.offset
            case .windowTint(let choice): Self.windowTintBase + choice.offset
            case .moveUnder(let index): Self.moveUnderBase + index
            case .openWindow(let index): Self.openWindowBase + index
            case .goToWindow(let index): Self.goToWindowBase + index
            case .recent(let index): Self.recentBase + index
            case .customCommand(let index): Self.customCommandBase + index
            case .recentSession(let index): Self.recentSessionBase + index
            case .recentRemote(let index): Self.recentRemoteBase + index
            case .localProfile(let index): Self.localProfileBase + index
            case .snoozed(let row, let action): Self.snoozedBase + row * SnoozedAction.stride + action.offset
            case .reviewButton(let index): Self.reviewButtonBase + index
            }
        }

        public init?(id: Int) {
            if id == Self.sidebarSessionID {
                self = .sidebarSession
            } else if id >= Self.reviewButtonBase {
                self = .reviewButton(id - Self.reviewButtonBase)
            } else if id >= Self.snoozedBase {
                let offset = id - Self.snoozedBase
                guard let action = SnoozedAction(offset: offset % SnoozedAction.stride) else { return nil }
                self = .snoozed(offset / SnoozedAction.stride, action)
            } else if id >= Self.localProfileBase {
                self = .localProfile(id - Self.localProfileBase)
            } else if id >= Self.recentRemoteBase {
                self = .recentRemote(id - Self.recentRemoteBase)
            } else if id >= Self.windowTintBase {
                guard let choice = TintChoice(offset: id - Self.windowTintBase) else { return nil }
                self = .windowTint(choice)
            } else if id >= Self.recentSessionBase {
                self = .recentSession(id - Self.recentSessionBase)
            } else if id >= Self.customCommandBase {
                self = .customCommand(id - Self.customCommandBase)
            } else if id >= Self.goToWindowBase {
                self = .goToWindow(id - Self.goToWindowBase)
            } else if id >= Self.openWindowBase {
                self = .openWindow(id - Self.openWindowBase)
            } else if id >= Self.recentBase {
                self = .recent(id - Self.recentBase)
            } else if id >= Self.moveUnderBase {
                self = .moveUnder(id - Self.moveUnderBase)
            } else if id >= Self.tintBase {
                guard let choice = TintChoice(offset: id - Self.tintBase) else { return nil }
                self = .tint(choice)
            } else if id >= Self.moveToWorkspaceBase {
                self = .moveToWorkspace(id - Self.moveToWorkspaceBase)
            } else if id >= Self.serverSessionBase {
                self = .serverSession(id - Self.serverSessionBase)
            } else if id >= Self.startServerBase {
                self = .startServer(id - Self.startServerBase)
            } else if id >= Self.defaultProfileBase {
                self = .defaultProfile(id - Self.defaultProfileBase)
            } else if id >= Self.profileBase {
                self = .profile(id - Self.profileBase)
            } else if let command = Command(rawValue: id) {
                self = .command(command)
            } else {
                return nil
            }
        }
    }

    /// Entry is a pick, a submenu when `children` is not empty, or a separator when it has neither.
    public struct Entry: Equatable, Sendable {
        public let title: String
        public let shortcut: String
        public let pick: Pick?
        public let enabled: Bool
        public let children: [Entry]
        public var checked = false
        /// swatch is a color the menu draws beside the title.
        public var swatch: TintValue?
        /// paletteTitle replaces the command palette's `Parent › Title` for this entry.
        public var paletteTitle: String?
        /// inPalette is false for an entry another row already offers there.
        public var inPalette = true
        /// help says why the entry is disabled; the palette shows it under the title, since a Win32 menu item has no tip.
        public var help: String?

        public static let separator = Entry(title: "", shortcut: "", pick: nil, enabled: false, children: [])

        static func command(_ command: Command, enabled: Bool = true, _ shortcuts: Shortcuts = [:]) -> Entry {
            Entry(title: command.title, shortcut: shortcuts[command] ?? command.shortcut, pick: .command(command), enabled: enabled,
                  children: [])
        }

        /// titled is this entry under another title, for an item whose label names what it acts on.
        func titled(_ title: String, enabled: Bool) -> Entry {
            var entry = Entry(title: title, shortcut: shortcut, pick: pick, enabled: enabled, children: children)
            entry.checked = checked
            return entry
        }
    }

    /// overflow is the title bar's "…" tab: each menu the bar had no room for, as a submenu under its own title.
    public static func overflow(_ menus: [(title: String, entries: [Entry])]) -> [Entry] {
        menus.map { Entry(title: $0.title, shortcut: "", pick: nil, enabled: !$0.entries.isEmpty, children: $0.entries) }
    }

    /// Shortcuts are the labels the keymap gives commands, "" for one it left unbound; a missing command shows its
    /// shipped `shortcut`.
    public typealias Shortcuts = [Command: String]

    public static func terminal(hasSelection: Bool, canPaste: Bool, shortcuts: Shortcuts = [:]) -> [Entry] {
        edit(hasSelection: hasSelection, canPaste: canPaste) + [.separator] + fontSizing(shortcuts)
    }

    /// edit is Edit: the terminal's clipboard and scrollback, then Preferences, Windows' place for Settings and the
    /// config files.
    public static func edit(hasSelection: Bool, canPaste: Bool, canResetLive: Bool = false) -> [Entry] {
        let preferences = Entry(title: L10n.t("menu.preferences"), shortcut: "", pick: nil, enabled: true,
                                children: [.command(.settings), .command(.editKeymap), .command(.editProfiles), .command(.editRemotes),
                                           .command(.editGhosttyConfig), .command(.editHooks), .command(.reloadKeymap), .command(.reloadConfig),
                                           .command(.reloadHooks), .separator, .command(.resetLiveSessions, enabled: canResetLive)])
        return [.command(.copy, enabled: hasSelection), .command(.paste, enabled: canPaste), .command(.selectAll), .command(.clearScrollback),
                .separator, preferences]
    }

    private static func fontSizing(_ shortcuts: Shortcuts) -> [Entry] {
        [.command(.fontBigger, shortcuts), .command(.fontSmaller, shortcuts), .command(.fontReset, shortcuts)]
    }

    /// defaultProfile is the index of the profile named `name`, the one New Session's shortcut starts; the first profile
    /// when none is named or the named one is gone.
    public static func defaultProfile(named name: String?, in profiles: [LaunchProfile]) -> Int {
        name.flatMap { name in profiles.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame } } ?? 0
    }

    /// Server is a WSL distribution's agterm-server as the menu shows it: its label, whether it was started this launch
    /// and is connected, whether New Session on Server's shortcut opens a session on it, and whether it is the server
    /// of the window the menu belongs to, which New Session itself covers.
    public struct Server: Equatable, Sendable {
        public var label: String
        public var started: Bool
        public var connected: Bool
        public var current: Bool
        public var own: Bool

        public init(label: String, started: Bool = false, connected: Bool = false, current: Bool = false, own: Bool = false) {
            self.label = label
            self.started = started
            self.connected = connected
            self.current = current
            self.own = own
        }
    }

    /// Host is the window's own host as New Session offers it: its launch profiles by name, nil for a host that starts
    /// only its shell, which gets a plain New Session.
    public struct Host: Equatable, Sendable {
        public var profiles: [String]?
        public var defaultProfile: Int?
        public var canEditProfiles: Bool
        public var canLaunch: Bool

        public init(profiles: [String]? = nil, defaultProfile: Int? = nil, canEditProfiles: Bool = false, canLaunch: Bool = true) {
            self.profiles = profiles
            self.defaultProfile = defaultProfile
            self.canEditProfiles = canEditProfiles
            self.canLaunch = canLaunch
        }

        /// local is this PC in a local window: its profiles, the setting's default, and its profiles.properties.
        public static func local(_ profiles: [LaunchProfile], defaultProfile: Int) -> Host {
            Host(profiles: profiles.map(\.name), defaultProfile: profiles.indices.contains(defaultProfile) ? defaultProfile : nil,
                 canEditProfiles: true)
        }
    }

    /// Elsewhere is what New Session Elsewhere starts on: this PC's profiles from a server window, and the servers.
    public struct Elsewhere: Equatable, Sendable {
        public var localProfiles: [String]
        public var servers: [Server]

        public init(localProfiles: [String] = [], servers: [Server] = []) {
            self.localProfiles = localProfiles
            self.servers = servers
        }
    }

    /// Window is a window library entry as Window ▸ Open Window lists it, checked while open.
    public struct Window: Equatable, Sendable {
        public var name: String
        public var open: Bool

        public init(name: String, open: Bool) {
            self.name = name
            self.open = open
        }
    }

    /// windows is the Window menu, as a Mac's: Open Window picks a closed window to open or an open one to raise, Delete is
    /// disabled with one window left, and the open windows follow Previous/Next Window once there are two, the palette
    /// offering each as a `Window:` row. `tint` is this window's tint, offered as the Tint submenu sessions have;
    /// `currentWindow` indexes `openWindows`.
    public static func windows(_ windows: [Window], canRename: Bool = true, canDelete: Bool, tint: SidebarTint? = nil,
                               exposed: Bool = false, canExpose: Bool = true,
                               canOpenRemoteWindow: Bool = false, canPairPhone: Bool = false, pairingHost: PhonePairingHost = .thisPC,
                               canStepWindows: Bool = false,
                               openWindows: [String] = [], currentWindow: Int? = nil, shortcuts: Shortcuts = [:]) -> [Entry] {
        let library = windows.enumerated().map { index, window in
            var entry = Entry(title: window.name, shortcut: "", pick: .openWindow(index), enabled: true, children: [])
            entry.checked = window.open
            entry.inPalette = !window.open
            return entry
        }
        let open: [Entry] = openWindows.count < 2 ? [] : [.separator] + openWindows.enumerated().map { index, name -> Entry in
            var entry = Entry(title: name, shortcut: "", pick: .goToWindow(index), enabled: true, children: [])
            entry.checked = index == currentWindow
            entry.paletteTitle = L10n.t("menu.palette.window", ["name": name])
            return entry
        }
        return [.command(.newWindow, shortcuts), Entry(title: L10n.t("menu.openWindow"), shortcut: "", pick: nil, enabled: !library.isEmpty, children: library),
                .command(.openRemoteWindow, enabled: canOpenRemoteWindow, shortcuts), .separator,
                .command(.renameWindow, enabled: canRename, shortcuts), exposeEntry(exposed, enabled: canExpose, shortcuts)]
            + paletteHidden(windowTint(tint))
            + [.command(.deleteWindow, enabled: canDelete, shortcuts), .command(.pairPhone, shortcuts).titled(pairingHost.menuTitle, enabled: canPairPhone), .separator,
               .command(.closeWindow, shortcuts), .separator,
               .command(.previousWindow, enabled: canStepWindows, shortcuts), .command(.nextWindow, enabled: canStepWindows, shortcuts)]
            + open
    }

    /// windowContext is the title bar's right-click menu for its own window; the app icon keeps the system menu. Its New
    /// Session is File's, on the window's own host.
    public static func windowContext(host: Host = Host(), canRename: Bool, canDelete: Bool, tint: SidebarTint?,
                                     exposed: Bool = false, canExpose: Bool = true, shortcuts: Shortcuts = [:]) -> [Entry] {
        [newSession(host, shortcuts), .command(.newWindow, shortcuts), .separator, .command(.renameWindow, enabled: canRename, shortcuts),
         exposeEntry(exposed, enabled: canExpose, shortcuts)]
            + windowTint(tint)
            + [.separator, .command(.closeWindow, shortcuts), .command(.deleteWindow, enabled: canDelete, shortcuts)]
    }

    /// exposeEntry is Show to Other Hosts, checked while other hosts are offered the window and disabled for a relayed
    /// window, since a relay goes one hop; the palette names the state it sets.
    private static func exposeEntry(_ exposed: Bool, enabled: Bool, _ shortcuts: Shortcuts) -> Entry {
        var entry = Entry.command(.exposeWindow, enabled: enabled, shortcuts)
        entry.checked = exposed
        entry.help = enabled ? nil : WindowInfo.relayedExposeHelp
        entry.paletteTitle = exposed ? L10n.t("menu.hideFromOtherHosts") : Command.exposeWindow.title
        return entry
    }

    private static func windowTint(_ tint: SidebarTint?) -> [Entry] {
        tintMenu(current: [tint], placement: SidebarTint.windowPlacement, enabled: true, pick: Pick.windowTint)
    }

    // the palette lists `windowTints()` instead, named as a Mac's palette names them
    private static func paletteHidden(_ entries: [Entry]) -> [Entry] {
        entries.map { entry in
            var hidden = Entry(title: entry.title, shortcut: entry.shortcut, pick: entry.pick, enabled: entry.enabled,
                               children: paletteHidden(entry.children))
            hidden.checked = entry.checked
            hidden.swatch = entry.swatch
            hidden.paletteTitle = entry.paletteTitle
            hidden.help = entry.help
            hidden.inPalette = false
            return hidden
        }
    }

    /// sidebar is the sidebar's menu for a row or the New Session button: New Session in the row's place, with this PC's
    /// profiles in a local one; other hosts are Session ▸ New Session Elsewhere's.
    public static func sidebar(profiles: [LaunchProfile], defaultProfile: Int, destination: String?,
                               canLaunch: Bool, canRename: Bool?, canRestart: Bool, canClose: Bool, canReveal: Bool = false,
                               canOpenDirectory: Bool = false, canMarkForAttention: Bool = false, canClearStatus: Bool = false,
                               canRetryConnection: Bool? = nil, count: Int = 1, shortcuts: Shortcuts = [:]) -> [Entry] {
        var menu = [Entry(title: destination.map { L10n.t("menu.newSessionIn", ["place": $0]) } ?? L10n.t("menu.newLocalSession"), shortcut: "",
                          pick: .sidebarSession, enabled: canLaunch, children: [])]
        if destination == nil {
            let local = profiles.enumerated().map { index, profile in
                Entry(title: profile.name, shortcut: "", pick: .profile(index), enabled: true, children: [])
            }
            let defaults = profiles.enumerated().map { index, profile in
                Entry(title: profile.name, shortcut: "", pick: .defaultProfile(index), enabled: true,
                      children: [], checked: index == defaultProfile)
            }
            menu += [.command(.openDirectory, enabled: canOpenDirectory, shortcuts),
                     Entry(title: L10n.t("menu.localProfiles"), shortcut: "", pick: nil, enabled: !local.isEmpty, children: local),
                     Entry(title: L10n.t("menu.defaultLocalProfile"), shortcut: "", pick: nil, enabled: !defaults.isEmpty, children: defaults)]
        }
        if let canRename {
            // a row with a status offers Clear Status, an idle one Mark for Attention, as on a Mac
            menu.append(.separator)
            if canClearStatus { menu.append(.command(.clearStatus, shortcuts).titled(count > 1 ? L10n.t("menu.clearStatuses") : Command.clearStatus.title, enabled: true)) }
            if canMarkForAttention { menu.append(.command(.markForAttention, shortcuts)) }
            // several marked sessions keep the actions that take them all, as a Mac's selection does
            if count <= 1 {
                menu += [.command(.renameSession, enabled: canRename, shortcuts), .command(.copyName, shortcuts),
                         .command(.restartSession, enabled: canRestart, shortcuts), .command(.revealSession, enabled: canReveal, shortcuts)]
                // a row with a stream to its origin, as on a Mac: enabled while the stream waits and the logins it needs are not paused
                if let canRetryConnection { menu.append(.command(.retryConnection, enabled: canRetryConnection, shortcuts)) }
            }
            menu.append(.command(.closeSession, shortcuts).titled(count > 1 ? L10n.plural("menu.closeSessions", count: count) : Command.closeSession.title, enabled: canClose))
        }
        return menu
    }

    /// sessions is the Session menu's session section: New Session on the window's own host, New Session Elsewhere on any
    /// other, the Remote submenu, then the selected session's actions ending with Close Session.
    public static func sessions(host: Host = Host(), elsewhere: Elsewhere = Elsewhere(), canCloseSession: Bool,
                                canRenameSession: Bool = false, canRestartSession: Bool = false, canRevealSession: Bool = false,
                                canNewRootSession: Bool = false, structure: Structure = Structure(), canOpenDetached: Bool = false,
                                canNewRemoteSession: Bool = false, canAttachRemote: Bool = false, canRecreateContainer: Bool = false,
                                canClearStatus: Bool = false, shortcuts: Shortcuts = [:]) -> [Entry] {
        var launch = [newSession(host, shortcuts), .command(.newRootSession, enabled: canNewRootSession, shortcuts),
                      .command(.openDirectory, enabled: structure.canOpenDirectory, shortcuts)]
        if let elsewhere = newSessionElsewhere(elsewhere) { launch.append(elsewhere) }
        let remote = Entry(title: L10n.t("menu.remote"), shortcut: "", pick: nil, enabled: true, children: [
            .command(.newRemoteSession, enabled: canNewRemoteSession, shortcuts), .command(.attachRemote, enabled: canAttachRemote, shortcuts),
            .command(.attachRemoteAttention, enabled: canAttachRemote, shortcuts), .command(.detachedSessions, enabled: canOpenDetached, shortcuts),
            .separator, .command(.recreateContainer, enabled: canRecreateContainer, shortcuts),
        ])
        return launch + [remote, .separator,
                         .command(.renameSession, enabled: canRenameSession, shortcuts), .command(.restartSession, enabled: canRestartSession, shortcuts),
                         .command(.newCompanion, enabled: structure.flagged != nil, shortcuts),
                         .command(.duplicateSession, enabled: structure.flagged != nil, shortcuts),
                         .command(.duplicateCompanion, enabled: structure.flagged != nil, shortcuts),
                         .command(.convertCompanion, enabled: structure.canConvert, shortcuts),
                         .command(.revealSession, enabled: canRevealSession, shortcuts), snooze(enabled: structure.flagged != nil, shortcuts),
                         .command(.clearStatus, enabled: canClearStatus, shortcuts), .command(.closeSession, enabled: canCloseSession, shortcuts)]
    }

    /// snooze is the Snooze submenu: one item per `SessionSnooze.presets` duration, named "Snooze for …" in the palette.
    public static func snooze(enabled: Bool, _ shortcuts: Shortcuts = [:]) -> Entry {
        let presets = Command.allCases.filter { $0.snoozePreset != nil }.map { command in
            var entry = Entry.command(command, enabled: enabled, shortcuts).titled(NativeMenu.snoozeDuration(command.snoozePreset ?? ""), enabled: enabled)
            entry.paletteTitle = command.title
            return entry
        }
        return Entry(title: L10n.t("menu.snoozeMenu"), shortcut: "", pick: nil, enabled: enabled, children: presets)
    }

    /// newSession starts a session on the window's own host: one of its profiles, the default on New Session's shortcut,
    /// then Default Profile and Edit Profiles, which a host with profiles keeps even when it lists none.
    public static func newSession(_ host: Host, _ shortcuts: Shortcuts = [:]) -> Entry {
        guard let names = host.profiles else { return .command(.newSession, enabled: host.canLaunch, shortcuts) }
        let shortcut = shortcuts[.newSession] ?? Command.newSession.shortcut
        var children = names.enumerated().map { index, name in
            Entry(title: name, shortcut: index == host.defaultProfile ? shortcut : "", pick: .profile(index), enabled: host.canLaunch, children: [])
        }
        if !names.isEmpty {
            let defaults = names.enumerated().map { index, name in
                Entry(title: name, shortcut: "", pick: .defaultProfile(index), enabled: true, children: [], checked: index == host.defaultProfile)
            }
            children += [.separator, Entry(title: L10n.t("menu.defaultProfile"), shortcut: "", pick: nil, enabled: true, children: defaults), .separator]
        }
        children.append(.command(.editHostProfiles, enabled: host.canEditProfiles, shortcuts))
        return Entry(title: Command.newSession.title, shortcut: "", pick: nil, enabled: true, children: children)
    }

    /// newSessionElsewhere starts a session on another host than the window's: this PC's profiles, each other started
    /// server while connected, and Start agterm-server in, enabled until a server is started. nil with nothing to offer.
    static func newSessionElsewhere(_ elsewhere: Elsewhere) -> Entry? {
        var items: [Entry] = []
        if !elsewhere.localProfiles.isEmpty {
            items.append(Entry(title: L10n.t("menu.localProfiles"), shortcut: "", pick: nil, enabled: true,
                               children: elsewhere.localProfiles.enumerated().map { index, name in
                                   Entry(title: name, shortcut: "", pick: .localProfile(index), enabled: true, children: [])
                               }))
        }
        let started = elsewhere.servers.enumerated().filter { $0.element.started && !$0.element.own }.map { index, server in
            Entry(title: "\(server.label) (agterm-server)", shortcut: "", pick: .serverSession(index), enabled: server.connected, children: [])
        }
        if !started.isEmpty {
            if !items.isEmpty { items.append(.separator) }
            items += started
        }
        let starts = elsewhere.servers.enumerated().map { index, server in
            Entry(title: server.label, shortcut: "", pick: .startServer(index), enabled: !server.started, children: [])
        }
        if !starts.isEmpty {
            if !items.isEmpty { items.append(.separator) }
            items.append(Entry(title: L10n.t("menu.startServerIn"), shortcut: "", pick: nil, enabled: starts.contains(where: \.enabled), children: starts))
        }
        return items.isEmpty ? nil : Entry(title: L10n.t("menu.newSessionElsewhere"), shortcut: "", pick: nil, enabled: true, children: items)
    }

    /// View is what the View submenu reads from the window: what the selected session can do and what is shown.
    public struct View: Equatable, Sendable {
        /// canSplit is a selected session that takes a split and a scratch: a local one.
        public var canSplit = false
        public var hasSplit = false
        public var scratchShown = false
        public var quickShown = false
        public var canDashboard = false
        public var dashboardOpen = false
        public var canToggleOverlay = false
        public var overlayShown = false
        /// canReloadPage is a page in front of the selected session for reload_page (F5) to reload.
        public var canReloadPage = false
        public var sidebarVisible = true
        public var fullscreen = false
        /// canZoom is a surface to zoom in view; zoomed is a zoom up.
        public var canZoom = false
        public var zoomed = false
        /// canGoBack and canGoForward are whether the window's history has a session to step to.
        public var canGoBack = false
        public var canGoForward = false
        /// attentionAcrossWindows keeps attention navigation enabled in a window with no session, as a Mac's Navigate menu does.
        public var attentionAcrossWindows = false
        /// hasSnoozed is whether an open window has a snoozed session, for Go to Snoozed….
        public var hasSnoozed = false

        public init(canSplit: Bool = false, hasSplit: Bool = false, scratchShown: Bool = false, quickShown: Bool = false,
                    canDashboard: Bool = false, dashboardOpen: Bool = false, canToggleOverlay: Bool = false, overlayShown: Bool = false,
                    sidebarVisible: Bool = true) {
            self.canSplit = canSplit
            self.hasSplit = hasSplit
            self.scratchShown = scratchShown
            self.quickShown = quickShown
            self.canDashboard = canDashboard
            self.dashboardOpen = dashboardOpen
            self.canToggleOverlay = canToggleOverlay
            self.overlayShown = overlayShown
            self.sidebarVisible = sidebarVisible
        }
    }

    public static func view(_ view: View, structure: Structure = Structure(), shortcuts: Shortcuts = [:]) -> [Entry] {
        let scratch = toggle(.toggleScratch, checked: view.scratchShown, enabled: view.canSplit, shortcuts)
        let overlay = toggle(.toggleOverlay, checked: view.overlayShown, enabled: view.canToggleOverlay, shortcuts)
        let quick = toggle(.quickTerminal, checked: view.quickShown, enabled: true, shortcuts)
        let zoom = toggle(.toggleTerminalZoom, checked: view.zoomed, enabled: view.zoomed || view.canZoom, shortcuts)
        let flag = toggle(.toggleFlag, checked: structure.flagged == true, enabled: structure.flagged != nil, shortcuts)
        var focus = toggle(.focusWorkspace, checked: structure.focused, enabled: structure.workspace == true, shortcuts)
        var addToFocus = Entry.command(.addToFocus, enabled: structure.workspace == true && !structure.focused, shortcuts)
        if let member = structure.rootFocus {
            (focus, addToFocus) = rootFocus(member: member, shortcuts)
            addToFocus = addToFocus.titled(L10n.t("menu.addNamedToFocus", ["name": NativeMenu.rootLabel]), enabled: !member)
        }
        let sidebar = Entry(title: view.sidebarVisible ? L10n.t("menu.hideSidebar") : L10n.t("menu.showSidebar"),
                            shortcut: shortcuts[.toggleSidebar] ?? Command.toggleSidebar.shortcut, pick: .command(.toggleSidebar), enabled: true,
                            children: [])
        return [sidebar, .separator]
            + fontSizing(shortcuts) + [.separator, .command(.selectTheme), .separator, flaggedView(structure, shortcuts), flag,
                .command(.clearFlagged, enabled: structure.canClearFlagged, shortcuts), .command(.editFlaggedSessions, shortcuts),
                .separator, focus, addToFocus,
                workspaceFilter(structure, shortcuts), .command(.clearFocus, enabled: structure.canFilter, shortcuts),
                .command(.editFocusedWorkspaces, shortcuts), .command(.expandWorkspaces, enabled: structure.workspaceRows, shortcuts),
                .command(.collapseWorkspaces, enabled: structure.workspaceRows, shortcuts), workspaceFold(structure, shortcuts), .separator,
                .command(.toggleSplit, enabled: view.canSplit, shortcuts), .command(.toggleHorizontalSplit, enabled: view.canSplit, shortcuts),
                .command(.swapPanes, enabled: view.hasSplit), .command(.closeSplit, enabled: view.hasSplit), scratch, overlay,
                .command(.reloadPage, enabled: view.canReloadPage, shortcuts),
                zoom, .separator, .command(.find, shortcuts), quick, fullscreen(view, shortcuts)]
    }

    /// sessionMenu is the menu bar's first menu: workspace and session actions, then Recent, then Quit; Close Window is
    /// the Window menu's, Settings Edit's.
    public static func sessionMenu(host: Host = Host(), elsewhere: Elsewhere = Elsewhere(), canCloseSession: Bool,
                            canRenameSession: Bool = false, canRestartSession: Bool = false, canRevealSession: Bool = false,
                            canNewRootSession: Bool = false, structure: Structure = Structure(), recent: [RecentClosedItem] = [],
                            remoteRecent: [RemoteRecentClosedItem] = [], canUndoClose: Bool = false, canClearStatus: Bool = false,
                            canOpenDetached: Bool = false, canNewRemoteSession: Bool = false, canAttachRemote: Bool = false,
                            canRecreateContainer: Bool = false, shortcuts: Shortcuts = [:]) -> [Entry] {
        let named = structure.workspace == true
        return [.command(.newWorkspace, shortcuts), .command(.renameWorkspace, enabled: named, shortcuts),
                .command(.deleteWorkspace, enabled: named, shortcuts), .separator]
            + sessions(host: host, elsewhere: elsewhere, canCloseSession: canCloseSession, canRenameSession: canRenameSession,
                       canRestartSession: canRestartSession, canRevealSession: canRevealSession, canNewRootSession: canNewRootSession,
                       structure: structure, canOpenDetached: canOpenDetached, canNewRemoteSession: canNewRemoteSession,
                       canAttachRemote: canAttachRemote, canRecreateContainer: canRecreateContainer, canClearStatus: canClearStatus,
                       shortcuts: shortcuts)
            + [.separator] + Self.recent(recent, remote: remoteRecent, canUndoClose: canUndoClose, shortcuts: shortcuts)
            + [.separator, .command(.quit)]
    }

    /// recent is the Session menu's Recent Closed section, as on a Mac: Open Recent lists the closed sessions, then the closed
    /// workspaces, then the closed rows attached from other hosts as `name - host`, newest first, then Clear Menu; Reopen
    /// Last Closed Item reopens the newest, and Reopen Closed Item undoes a close still inside its grace period.
    public static func recent(_ items: [RecentClosedItem], remote: [RemoteRecentClosedItem] = [], canUndoClose: Bool,
                              shortcuts: Shortcuts = [:]) -> [Entry] {
        let rows = items.enumerated().map { index, item in
            (item.kind, Entry(title: item.subtitle.map { $0.isEmpty ? item.title : "\(item.title) - \($0)" } ?? item.title, shortcut: "",
                              pick: .recent(index), enabled: true, children: []))
        }
        let sessions = rows.filter { $0.0 == .session }.map(\.1), workspaces = rows.filter { $0.0 == .workspace }.map(\.1)
        var open = sessions
        if !sessions.isEmpty, !workspaces.isEmpty { open.append(.separator) }
        open += workspaces
        let attached = remote.enumerated().map { index, item in
            Entry(title: "\(item.name) - \(item.host)", shortcut: "", pick: .recentRemote(index), enabled: true, children: [])
        }
        if !open.isEmpty, !attached.isEmpty { open.append(.separator) }
        open += attached
        if !open.isEmpty { open += [.separator, .command(.clearRecent, shortcuts)] }
        return [Entry(title: L10n.t("menu.openRecent"), shortcut: "", pick: nil, enabled: !open.isEmpty, children: open),
                .command(.reopenRecent, enabled: !items.isEmpty || !remote.isEmpty, shortcuts), .command(.undoClose, enabled: canUndoClose, shortcuts)]
    }

    /// mostUsedCommandLimit is how many most-run commands lead the Custom Commands menu, and the count above which they do.
    public static let mostUsedCommandLimit = 5

    /// customCommands is the Custom Commands button's menu, the Mac's popover: every command with its chord, the most-run
    /// ones above a separator once there are more than the limit. Both groups keep file order.
    public static func customCommands(_ commands: [CustomCommand], usage: CustomCommandUsage) -> [Entry] {
        let leading = commands.count > mostUsedCommandLimit ? Set(usage.mostUsed(of: commands, limit: mostUsedCommandLimit).map(\.id)) : []
        let entry = { (index: Int) in
            Entry(title: commands[index].name, shortcut: commands[index].shortcut, pick: .customCommand(index), enabled: true, children: [])
        }
        let top = commands.indices.filter { leading.contains(commands[$0].id) }.map(entry)
        let rest = commands.indices.filter { !leading.contains(commands[$0].id) }.map(entry)
        return top.isEmpty ? rest : top + [.separator] + rest
    }

    /// reviewButtons are the review strip buttons behind "…": each label with its key, dimmed when it cannot act, and its
    /// tip, which a Win32 menu item cannot show, for the palette.
    public static func reviewButtons(_ rows: [(label: String, key: String, enabled: Bool, tip: String)]) -> [Entry] {
        rows.enumerated().map { index, row in
            var entry = Entry(title: row.label, shortcut: row.key, pick: .reviewButton(index), enabled: row.enabled, children: [])
            entry.help = row.tip
            return entry
        }
    }

    /// recentSessions are the recent-sessions button's rows, most recent first: the session's name, with its place and
    /// status in the trailing column.
    public static func recentSessions(_ rows: [(title: String, detail: String)]) -> [Entry] {
        rows.enumerated().map { index, row in Entry(title: row.title, shortcut: row.detail, pick: .recentSession(index), enabled: true, children: []) }
    }

    /// navigate moves between sessions, workspaces and panes; the Window menu steps between windows.
    public static func navigate(_ view: View, sessionCount: Int, shortcuts: Shortcuts = [:]) -> [Entry] {
        let dashboard = toggle(.dashboard, checked: view.dashboardOpen, enabled: view.canDashboard || view.dashboardOpen, shortcuts)
        return [.command(.sessionPalette, shortcuts), .command(.commandPalette, shortcuts), .command(.customCommandPalette, shortcuts),
                .command(.attentionPalette, shortcuts), .command(.goToSnoozed, enabled: view.hasSnoozed, shortcuts), dashboard,
                .separator, .command(.previousSession, enabled: sessionCount > 1, shortcuts),
                .command(.nextSession, enabled: sessionCount > 1, shortcuts),
                .command(.sessionBack, enabled: view.canGoBack, shortcuts), .command(.sessionForward, enabled: view.canGoForward, shortcuts),
                .command(.previousAttention, enabled: sessionCount > 0 || view.attentionAcrossWindows, shortcuts),
                .command(.nextAttention, enabled: sessionCount > 0 || view.attentionAcrossWindows, shortcuts),
                .command(.firstSession, enabled: sessionCount > 1, shortcuts), .command(.lastSession, enabled: sessionCount > 1, shortcuts),
                .command(.previousVisibleSession, enabled: sessionCount > 0, shortcuts),
                .command(.nextVisibleSession, enabled: sessionCount > 0, shortcuts), .separator,
                .command(.previousWorkspace, shortcuts), .command(.nextWorkspace, shortcuts), .separator,
                .command(.focusLeftPane, enabled: view.hasSplit, shortcuts), .command(.focusRightPane, enabled: view.hasSplit, shortcuts)]
    }

    /// Structure is what the sidebar's workspace section acts on: a workspace row (`workspace` not nil, true for a named
    /// one) or a session (`flagged` not nil), the workspaces a session can move to, and the view's flagged and filter state.
    /// ParentGroup is one workspace's sessions in a companion's Move Under, under the workspace's name.
    public struct ParentGroup: Equatable, Sendable {
        public let workspace: String
        public let sessions: [String]

        public init(workspace: String, sessions: [String]) {
            self.workspace = workspace
            self.sessions = sessions
        }
    }

    public struct Structure: Equatable, Sendable {
        public var workspace: Bool?
        public var focused = false
        public var flagged: Bool?
        public var canConvert = false
        public var moveTargets: [String] = []
        public var flaggedView = false
        public var filtered = false
        public var canToggleFlaggedView = true
        public var canFilter = true
        /// collapsed is whether the workspace row is folded; workspaceRows is a tree with a named workspace to fold.
        public var collapsed = false
        public var workspaceRows = false
        /// parents are a companion row's Move Under targets, the window's other top-level sessions by workspace; nil on
        /// any other row, whose Move to moves it rather than promoting it.
        public var parents: [ParentGroup]?
        /// canClearFlagged is a flagged session to clear; workspaceSessions and allFlagged are the workspace row's sessions
        /// and whether each is flagged, for Flag All or Unflag All.
        public var canClearFlagged = false
        /// rootFocus is whether the top-level sessions are in the focused set, for a top-level session; nil elsewhere.
        public var rootFocus: Bool?
        public var workspaceSessions = false
        public var allFlagged = false
        /// tints are the row's tint, one per target, when it offers Tint; tintPlacement is the last Show On pick.
        public var tints: [SidebarTint?]?
        public var tintPlacement: Set<TintPart> = [.icon]
        public var canTint = true
        /// canOpenDirectory is a local workspace for Open Directory… to start a session in.
        public var canOpenDirectory = false
        /// defaultFolder is the folder new sessions start in: the workspace row's, or a top-level session's window's.
        public var defaultFolder: String?
        /// sessionFolder is whether the session row knows its folder, for Use This Session's Folder; topLevel names the window.
        public var sessionFolder = false
        public var topLevel = false
        /// sessionCount is how many marked sessions the row's actions take: several drop the ones made for one session.
        public var sessionCount = 1

        public init(workspace: Bool? = nil, focused: Bool = false, flagged: Bool? = nil, canConvert: Bool = false, moveTargets: [String] = [],
                    flaggedView: Bool = false, filtered: Bool = false) {
            self.workspace = workspace
            self.focused = focused
            self.flagged = flagged
            self.canConvert = canConvert
            self.moveTargets = moveTargets
            self.flaggedView = flaggedView
            self.filtered = filtered
        }
    }

    /// structure is the sidebar's workspace section, as the Mac's sidebar menu has it: the workspace row's rename,
    /// delete and focus, or the session's flag, companions and move, then the flagged view and focus filter.
    public static func structure(_ structure: Structure, shortcuts: Shortcuts = [:]) -> [Entry] {
        var menu = [Entry.command(.newWorkspace, shortcuts)]
        if let named = structure.workspace {
            var focus = Entry.command(.focusWorkspace, enabled: named, shortcuts)
            focus.checked = structure.focused
            let member = Command.addToFocus
            menu += [.command(.renameWorkspace, enabled: named, shortcuts), .command(.copyName, enabled: named, shortcuts),
                     .command(.deleteWorkspace, enabled: named, shortcuts), workspaceFold(structure, shortcuts), focus,
                     Entry(title: structure.focused ? L10n.t("menu.removeFromFocus") : member.title, shortcut: shortcuts[member] ?? member.shortcut,
                           pick: .command(member), enabled: named, children: [])]
            if named {
                let flagAll = Command.flagAllSessions
                menu.append(Entry(title: structure.allFlagged ? L10n.t("menu.unflagAllSessions") : flagAll.title,
                                  shortcut: shortcuts[flagAll] ?? flagAll.shortcut, pick: .command(flagAll),
                                  enabled: structure.workspaceSessions && structure.canTint, children: []))
                menu += tint(structure)
                menu.append(defaultFolder(structure, shortcuts))
            }
        }
        if let flagged = structure.flagged {
            let batch = structure.sessionCount > 1
            var flag = Entry.command(.toggleFlag, shortcuts)
            flag.checked = flagged
            if batch { flag = flag.titled(flagged ? L10n.t("menu.unflagSessions") : L10n.t("menu.flagSessions"), enabled: true); flag.checked = false }
            let targets = structure.moveTargets.enumerated().map { index, name in
                Entry(title: name, shortcut: "", pick: .moveToWorkspace(index), enabled: true, children: [])
            }
            if let member = structure.rootFocus {
                // a top-level session's row is where the top-level sessions are focused, as on a Mac
                let (focus, membership) = rootFocus(member: member, shortcuts)
                menu += [focus, membership]
            }
            var snoozed = snooze(enabled: true, shortcuts)
            if batch { snoozed = snoozed.titled(L10n.plural("menu.snoozeSessions", count: structure.sessionCount), enabled: true) }
            snoozed.inPalette = false
            let moveTo = Entry(title: L10n.t("menu.moveTo"), shortcut: "", pick: nil, enabled: !targets.isEmpty, children: targets)
            if batch {
                menu += [flag] + tint(structure) + [snoozed, moveTo]
            } else {
                menu += [flag] + tint(structure) + [snoozed, defaultFolder(structure, shortcuts)] + [.command(.newCompanion, shortcuts), .command(.duplicateSession, shortcuts),
                                                    .command(.duplicateCompanion, shortcuts), .command(.convertCompanion, enabled: structure.canConvert, shortcuts), moveTo]
            }
            if !batch, let parents = structure.parents {
                var index = 0
                let items = parents.flatMap { group in
                    [Entry(title: group.workspace, shortcut: "", pick: nil, enabled: false, children: [])] + group.sessions.map { name in
                        defer { index += 1 }
                        return Entry(title: name, shortcut: "", pick: .moveUnder(index), enabled: true, children: [])
                    }
                }
                menu.append(Entry(title: L10n.t("menu.moveUnder"), shortcut: "", pick: nil, enabled: !items.isEmpty, children: items))
            }
        }
        return menu + [.separator, flaggedView(structure, shortcuts), workspaceFilter(structure, shortcuts)]
    }

    /// defaultFolder is the row's Default Folder submenu, for its workspace or, on a top-level session, its window: the
    /// folder set or Not Set, a session row's own folder, Choose… and Clear.
    private static func defaultFolder(_ structure: Structure, _ shortcuts: Shortcuts) -> Entry {
        let shown = Entry(title: structure.defaultFolder ?? L10n.t("menu.notSet"), shortcut: "", pick: nil, enabled: false, children: [])
        let own = structure.flagged == nil ? [] : [Entry.command(.setDefaultFolder, enabled: structure.sessionFolder, shortcuts)]
        let clear = Entry.command(.clearDefaultFolder, shortcuts).titled(L10n.t("menu.clear"), enabled: structure.defaultFolder != nil)
        return Entry(title: structure.topLevel ? L10n.t("menu.windowDefaultFolder") : L10n.t("menu.defaultFolder"), shortcut: "", pick: nil, enabled: true,
                     children: [shown, .separator] + own + [.command(.chooseDefaultFolder, shortcuts), clear])
    }

    /// rootFocus is Focus and Add or Remove from Focus for the top-level sessions.
    private static func rootFocus(member: Bool, _ shortcuts: Shortcuts) -> (focus: Entry, membership: Entry) {
        let label = NativeMenu.rootLabel
        var focus = Entry.command(.focusWorkspace, shortcuts).titled(L10n.t("menu.focusNamed", ["name": label]), enabled: true)
        focus.checked = member
        let membership = Entry.command(.addToFocus, shortcuts).titled(member ? L10n.t("menu.removeNamedFromFocus", ["name": label]) : L10n.t("menu.addNamedToFocus", ["name": label]), enabled: true)
        return (focus, membership)
    }

    private static func toggle(_ command: Command, checked: Bool, enabled: Bool, _ shortcuts: Shortcuts) -> Entry {
        var entry = Entry.command(command, enabled: enabled, shortcuts)
        entry.checked = checked
        return entry
    }

    /// workspaceFold folds or unfolds the workspace, titled for what it will do, as the Mac's Collapse/Expand Workspace.
    private static func workspaceFold(_ structure: Structure, _ shortcuts: Shortcuts) -> Entry {
        let command = Command.toggleWorkspaceCollapse
        return Entry(title: structure.collapsed ? L10n.t("menu.expandWorkspace") : command.title, shortcut: shortcuts[command] ?? command.shortcut,
                     pick: .command(command), enabled: structure.workspace == true && structure.workspaceRows, children: [])
    }

    private static func fullscreen(_ view: View, _ shortcuts: Shortcuts) -> Entry {
        let command = Command.toggleFullscreen
        return Entry(title: view.fullscreen ? L10n.t("menu.exitFullScreen") : command.title, shortcut: shortcuts[command] ?? command.shortcut,
                     pick: .command(command), enabled: true, children: [])
    }

    private static func flaggedView(_ structure: Structure, _ shortcuts: Shortcuts) -> Entry {
        toggle(.toggleFlaggedView, checked: structure.flaggedView, enabled: structure.canToggleFlaggedView, shortcuts)
    }

    private static func workspaceFilter(_ structure: Structure, _ shortcuts: Shortcuts) -> Entry {
        toggle(.toggleWorkspaceFilter, checked: structure.filtered, enabled: structure.canFilter, shortcuts)
    }

    /// help is Developer Documentation…, then Check for Updates… beside About; a build with no install channel has no
    /// updater, so that item is disabled. Open Log and the performance counters are in the command palette only
    /// (diagnostics).
    public static func help(canCheckForUpdates: Bool = false) -> [Entry] {
        [.command(.developerDocumentation), .separator, .command(.checkForUpdates, enabled: canCheckForUpdates), .command(.about)]
    }

    /// diagnostics are the palette's rows with no menu: Open Log (Windows-only: agterm-win logs to a file where macOS uses
    /// the unified log) and Performance Counters, which reads Stop while they are on (#892).
    public static func diagnostics(perfCountersOn: Bool = PerfCounters.on) -> [Entry] {
        let counters = Entry.command(.performanceCounters)
        return [.command(.openLog), perfCountersOn ? counters.titled(L10n.t("menu.stopPerformanceCounters"), enabled: true) : counters]
    }

    /// developerDocumentation is what Help ▸ Developer Documentation… opens: agterm-win's command reference.
    public static let developerDocumentation = "https://agterm-win.gushuley.com/commands"


    /// window is every menu-bar menu in one list, which the command palette reads.
    public static func window(host: Host = Host(), elsewhere: Elsewhere = Elsewhere(), canCloseSession: Bool, sessionCount: Int,
                              canRenameSession: Bool = false, canRestartSession: Bool = false, canRevealSession: Bool = false,
                              hasSelection: Bool, canPaste: Bool, view: View = View(), canNewRootSession: Bool = false,
                              structure: Structure = Structure(), recent: [RecentClosedItem] = [],
                              remoteRecent: [RemoteRecentClosedItem] = [], canUndoClose: Bool = false, canClearStatus: Bool = false,
                              canOpenDetached: Bool = false, canNewRemoteSession: Bool = false, canAttachRemote: Bool = false,
                              canRecreateContainer: Bool = false, windows: [Entry] = [], canResetLive: Bool = false,
                              canCheckForUpdates: Bool = false, shortcuts: Shortcuts = [:]) -> [Entry] {
        sessionMenu(host: host, elsewhere: elsewhere, canCloseSession: canCloseSession, canRenameSession: canRenameSession,
             canRestartSession: canRestartSession, canRevealSession: canRevealSession, canNewRootSession: canNewRootSession,
             structure: structure, recent: recent, remoteRecent: remoteRecent, canUndoClose: canUndoClose, canClearStatus: canClearStatus,
             canOpenDetached: canOpenDetached, canNewRemoteSession: canNewRemoteSession, canAttachRemote: canAttachRemote,
             canRecreateContainer: canRecreateContainer, shortcuts: shortcuts)
            + edit(hasSelection: hasSelection, canPaste: canPaste, canResetLive: canResetLive)
            + [Entry(title: L10n.t("menu.view"), shortcut: "", pick: nil, enabled: true, children: Self.view(view, structure: structure, shortcuts: shortcuts))]
            + navigate(view, sessionCount: sessionCount, shortcuts: shortcuts) + windows
            + help(canCheckForUpdates: canCheckForUpdates)
    }

    /// closeLocalQuestion is what closing a local session asks while Settings ▸ General asks first.
    public static func closeLocalQuestion(session name: String) -> String {
        L10n.t("menu.question.closeSession", ["name": name])
    }

    public static func closeSessionsQuestion(count: Int) -> String {
        L10n.plural("menu.question.closeSessions", count: count)
    }

    /// QuitQuestion is what quitting or closing a window asks while local sessions still run: the question, what ends,
    /// and where its "Don't ask again" is undone, as macOS's quit alert says (upstream #1115).
    public struct QuitQuestion: Equatable, Sendable {
        public let title: String
        public let detail: String
        public static var dontAsk: String { L10n.t("menu.question.dontAsk") }
    }

    /// quitQuestion is what closing the window asks while local sessions still run, nil when nothing would be lost;
    /// agterm-server's sessions keep running on the server.
    public static func quitQuestion(runningLocalSessions count: Int) -> QuitQuestion? {
        guard count > 0 else { return nil }
        return QuitQuestion(title: L10n.t("menu.question.quit"), detail: endingDetail(count))
    }

    /// windowCloseQuestion is what a window's close box asks: it closes that window alone, as upstream's
    /// "Close “name”?" sheet does, and the app ends only with its last window.
    public static func windowCloseQuestion(window name: String, runningLocalSessions count: Int) -> QuitQuestion? {
        guard count > 0 else { return nil }
        return QuitQuestion(title: L10n.t("menu.question.closeWindow", ["name": name]), detail: endingDetail(count))
    }

    private static func endingDetail(_ count: Int) -> String {
        L10n.plural("menu.question.ending", count: count) + "\n\n" + L10n.t("menu.question.turnBackOn")
    }

    public static let defaultPoints: Float = 11
    public static let pointRange: ClosedRange<Float> = 6...36

    /// points is the font size a font command leaves: one point a step, within 6 to 36.
    public static func points(after command: Command, from current: Float) -> Float {
        switch command {
        case .fontBigger: min(current + 1, pointRange.upperBound)
        case .fontSmaller: max(current - 1, pointRange.lowerBound)
        case .fontReset: defaultPoints
        default: current
        }
    }
}
