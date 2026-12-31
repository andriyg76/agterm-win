import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// NativeApp is what agterm-win's windows share, as a Mac app's `WindowLibrary` and `AppDelegate` do: the window library,
/// settings, the Live sessions launch, the control socket, the quick terminal, banners, launch profiles, and the open
/// windows. A local window holds local sessions only; each started agterm-server has a window of its own.
@MainActor
enum NativeApp {
    static private(set) var shells: [NativeShell] = []
    /// reviewHosts names the server that keeps each review a window showed, where `agtermctl review` about it goes until
    /// agterm quits, after the window closes and after the review ends.
    static var reviewHosts: [Foundation.UUID: String] = [:]
    /// creating is the shell whose window CreateWindowExW is making; its first messages arrive before it has the handle.
    static var creating: NativeShell?
    /// active is the window last activated, which a request naming no window and the quick terminal act on.
    static var active: NativeShell?
    static var book = WindowBook(entries: [])
    static private(set) var settingsURL = URL(fileURLWithPath: "native.json")
    static var settings = NativeSettings()
    /// installedIcon is the app icon the installer chose, the icon file beside agterm.exe; nil for a portable copy.
    static let installedIcon = AppIconColor.installed(try? String(
        contentsOf: (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
            .appendingPathComponent("icon"), encoding: .utf8))
    static private(set) var version = "dev"
    /// zmx is this launch's restore decision, frozen for the process as on macOS, and zmxClient reaches its daemons.
    static private(set) var zmx: ZmxLaunch!
    static private(set) var zmxClient: ZmxClient!
    static var liveReset = LiveResetState()
    /// events is the `events.read` history every window records into.
    static let events = NativeEvents()
    /// hooks is hooks.conf, run against every event `events` records.
    static let hooks = NativeHooks(launcher: WindowsHookLauncher(), configDirectory: { Keys.configDirectory })
    /// agentHooks serves the agents' `agtermctl agent-hook` events against agent_hooks.conf.
    static let agentHooks = AgentHookEngine(configFile: { ConfigPaths.agentHooksPath(configDirectory: Keys.configDirectory) },
                                            lineage: WindowsProcessList.lineage)
    static private(set) var control: ControlSocket?
    /// quick is the quick terminal's panel, one per app, made on its first show.
    static var quick: QuickWindow?
    static private(set) var toastsReady = false
    /// detectedProfiles is what this launch found; `profiles` is that with profiles.properties over it.
    static private(set) var detectedProfiles = LaunchProfiles.available(wslDistributions: [], powerShell7: NativeShell.powerShell7(),
                                                                        gitBash: NativeShell.gitBash())
    static private(set) var profiles = detectedProfiles
    /// asking are the remotes whose first start is asking whether it starts at launch.
    static var asking: Set<String> = []
    /// ensuring are the remotes whose server a probe, question or install is preparing: one at a time per remote, since two
    /// installs would race on one `.new` folder.
    static var ensuring: Set<String> = []
    // set while Session ▸ Quit closes every window, which then all stay open in the library for the next launch
    private static var quitting = false
    // the hidden window banners and the global hotkey answer to, which outlives any one agterm window
    private static var messageWindow: HWND?

    static var stateDirectory: URL { settingsURL.deletingLastPathComponent() }

    static var socketPath: String { ControlResolve.socketPath(stateDir: stateDirectory.path, appSupport: stateDirectory.path) }

    /// front is the window a person is looking at: the active one, else the last opened.
    static var front: NativeShell? {
        if let active, shells.contains(where: { $0 === active }) { return active }
        return shells.last
    }

    static func shell(for window: HWND?) -> NativeShell? {
        guard let window else { return nil }
        return shells.first { $0.window == window } ?? (creating?.window == nil || creating?.window == window ? creating : nil)
    }

    static func serverShell(_ name: String) -> NativeShell? { shells.first { $0.serverName == name } }

    static var localShells: [NativeShell] { shells.filter { $0.serverName == nil } }

    /// reviews routes the reviews this PC keeps, open or closed: a local window's, and one shown over a server window's
    /// session, which that window's copy of its server's sessions holds (`reviewStore`).
    static let reviews = HostReviews { Dictionary(shells.map { ($0.windowID, $0.reviewStore) }) { first, _ in first } }

    /// frontLocal is the local window last in front.
    static var frontLocal: NativeShell? {
        localShells.first { $0.windowID == book.frontmost } ?? localShells.last
    }

    // MARK: launch

    /// launch opens the library's open windows, each starting its saved sessions; `profiles` name launch profiles to
    /// start in the front window once they are known. `server` (`--wsl`) opens that remote's server window, installing
    /// the server first when `installServer`; the others open as agterm starts only where the user chose that.
    static func launch(settings url: URL, profiles requested: [String], version: String, server requestedServer: String?, installServer: Bool) {
        nt_init_process()
        settingsURL = url
        self.version = version
        let loaded = NativeSettings.loadChecked(from: url)
        settings = loaded.settings
        // markdown pages search and list their headings in the text viewer's bar (text.js markdown mode)
        AppStore.searchesMarkdown = true
        PageOverlayFrame.zoom = PageOverlayFrame.bounded(settings.general.pageZoom ?? 1)
        PageOverlayFrame.onZoom = { zoom in
            NativeApp.settings.general.pageZoom = zoom == 1 ? nil : zoom
            NativeApp.saveSettings()
        }
        settingsUnreadable = !loaded.restoreModeKnown
        if settingsUnreadable { log(.error, "native shell: \(url.path) could not be read; no settings are saved until a restore mode is picked") }
        let directory = stateDirectory
        let isolated = Keys.isolatedState != nil
        let prior = FileManager.default.fileExists(atPath: url.path) || FirstRunWelcome.hasPriorState(in: directory)
        let onboarding = loaded.restoreModeKnown && (!isolated || TestHooks.enabled(.welcome))
        if onboarding {
            let progress = OnboardingStep.progress(saved: settings.lastOnboardingStep,
                                                   welcomeShown: settings.installAgentHooks != nil,
                                                   hasPriorState: !isolated && prior)
            if settings.lastOnboardingStep != progress {
                settings.lastOnboardingStep = progress
                if progress == 0 { settings.installAgentHooks = false }
                saveSettings()
            }
        }
        if loaded.restoreModeKnown,
           OnboardingStep.shouldInstallHooks(progress: settings.lastOnboardingStep, choice: settings.installAgentHooks) {
            installAgentHooks(version: version)
        }
        // a broken settings.json reads as Fresh shells, which must not end the shells Live mode kept (umputun/agterm#1211)
        zmx = ZmxLaunch(executablePath: localZmx(), stateDirectory: directory.path, requested: settings.general.restoreMode,
                        modeKnown: loaded.restoreModeKnown)
        let client = ZmxClient(executablePath: zmx.executablePath, socketDirectory: zmx.socketDirectory, runner: NativeShell.runZmx,
                               log: { log($0) })
        zmxClient = client
        log("native shell: restore mode \(zmx.decision.requested.rawValue), active \(zmx.decision.active.rawValue)"
            + (zmx.decision.liveUnavailableReason.map { ", live unavailable: \($0)" } ?? "") + ", zmx \(zmx.executablePath) in \(zmx.socketDirectory)")
        Startup.phase("startup.readingWindows")
        book = WindowBook.load(stateDirectory: directory, legacySessions: !settings.localSessions.isEmpty)
        let starting = serversAtLaunch(requested: requestedServer)
        // remotes.conf defines the names a server window starts, so without it (a first launch) they wait for
        // discovery to write it and a local window holds the launch meanwhile, as it does for requested profiles
        let serversNow = requested.isEmpty && remoteCommandsExist ? starting.all : []
        // a remote dropped from remotes.conf leaves the library; the rest stay until their windows open, so a launch
        // that ends before discovery keeps them for the next one
        if remoteCommandsExist {
            let defined = RemoteCommands.current.names
            for name in book.servers + book.closedServers where !defined.contains(NativeControl.serverParts(name).name) { book.forgetServer(name) }
        }
        let opening = book.launchIDs(serversOpening: !serversNow.isEmpty)
        // every window's panes are known daemons, a closed window's included, so a Live launch reaps only orphans
        var known: Set<Foundation.UUID>? = []
        var stores: [Foundation.UUID: AppStore] = [:]
        ReviewRegistry.shared.load(from: directory.appendingPathComponent("reviews", isDirectory: true))
        var held: [Foundation.UUID: Set<Foundation.UUID>?] = [:]
        for entry in book.entries {
            let loaded = loadWindow(entry.id)
            if let identities = loaded.paneIdentities { known?.formUnion(identities) } else { known = nil }
            if opening.contains(entry.id) { stores[entry.id] = loaded.store }
            held[entry.id] = loaded.paneIdentities == nil ? .some(nil) : Set(loaded.store.workspaces.flatMap(\.sessions).map(\.id))
        }
        // a server window's sessions are known only once its server answers, which keeps or ends their reviews then
        for name in book.servers + book.closedServers { held[NativeControl.remoteWindowID(name)] = .some(nil) }
        reviews.adopt(held: held)
        if !settings.localSessions.isEmpty || settings.selectedLocal != nil {
            settings.localSessions = []
            settings.selectedLocal = nil
            saveSettings()
        }
        events.localWindows = Set(book.entries.map(\.id))
        TerminalAppearance.use(settings.appearance)
        ClipboardWrites.shared.mode = { settings.general.clipboardWrite }
        NativeTerminal.rightClickPastes = settings.general.rightClickPastes
        NativeTerminal.scrollLines = settings.general.scrollLines
        Startup.phase("startup.preparingHooks")
        makeMessageWindow()
        try? FileManager.default.createDirectory(atPath: ControlResolve.windowsSocketRoot, withIntermediateDirectories: true)
        hooks.scheduler.onFailure = { entry, detail in
            log(.warn, "hooks: on \(entry.kind.rawValue) \(entry.command) failed: \(detail)")
            front?.reportHookFailure(entry, detail: detail)
        }
        events.onEvent = { hooks.scheduler.dispatch($0) }
        log("hooks: \(hooks.path.path), \(hooks.reload()) diagnostic(s), \(hooks.list().hooks.count) hook(s)")
        AgentHooksConf.ensure(at: ConfigPaths.agentHooksPath(configDirectory: Keys.configDirectory))
        agentHooks.onDiagnostics = { diagnostics in
            let lines = diagnostics.map { "agent_hooks.conf line \($0.line): \($0.message)" }
            for line in lines { log(.warn, line) }
            let notice = lines.isEmpty ? nil : NoticeBar.Message(source: "agent_hooks.conf", text: lines.joined(separator: "; "), severity: .error,
                                                                 actions: [.openLog])
            guard notice != agentHooksNotice else { return }
            agentHooksNotice = notice
            shells.forEach { $0.noticesChanged() }
        }
        agentHooks.table()
        startToasts()
        installJumpList()
        WinKeyHook.owns = { window in shells.contains { $0.window == window } }
        Keys.onReload = {
            applyProfileFile()
            WinKeyHook.update()
            registerGlobalHotkey()
            shells.forEach { $0.updateTips() }
            agentHooks.table()
        }
        WinKeyHook.update()
        registerGlobalHotkey()
        // the windows paint before their sessions start: the reap below must finish first, and runs zmx.exe off the main thread
        Startup.phase("startup.openingWindows")
        for id in opening { book.setOpen(id, true) }
        let frontmost = book.frontmost.flatMap { opening.contains($0) ? $0 : nil } ?? opening.last
        var pending: [NativeShell] = []
        for id in opening where id != frontmost { pending.append(openLocal(id, store: stores[id], starting: false)) }
        if let frontmost { pending.append(openLocal(frontmost, store: stores[frontmost], starting: false)) }
        saveBook()
        pending.forEach { shell in
            shell.showRestoring()
            UpdateWindow(shell.window)
        }
        Startup.windowShown()
        Startup.background = true
        Startup.refreshCursor()
        Startup.phase("startup.checkingLive")
        let launchKnown = known
        // posted, so the windows' first paint is handled before anything else runs
        DispatchQueue.main.async {
            Startup.blocking {
                consumeLiveReset()
                client.endLegacyDaemons(in: ZmxSupport.legacyWindowsSocketDirectory(forStateDirectory: legacyStateDirectory.path))
            }
            reapInBackground(client, known: launchKnown) {
                guard !quitting else { return }
                settleRestoredCompletions()
                Startup.phase("startup.startingSessions")
                Startup.background = false
                Startup.blocking {
                    for shell in pending where shells.contains(where: { $0 === shell }) { shell.started() }
                }
                finishLaunch(version: version, requested: requested, requestedServer: requestedServer, installServer: installServer,
                             starting: starting, serversNow: serversNow)
                if onboarding { front?.continueOnboarding() }
            }
        }
    }

    /// reapInBackground is ZmxClient.reap with both zmx calls off the main thread. Which daemons it ends is decided on
    /// the main thread once the listing is in, adding the panes the open windows claim by then, so a session made
    /// meanwhile is never reaped; the windows' saved panes attach only in `then`, after the reap.
    private static func reapInBackground(_ client: ZmxClient, known saved: Set<Foundation.UUID>?, then done: @escaping @MainActor () -> Void) {
        let decision = zmx.decision
        let background = ZmxBackground(executablePath: client.executablePath, socketDirectory: client.socketDirectory,
                                       runner: NativeShell.runZmxInBackground, log: { log($0) })
        if decision.requested == .live, saved == nil {
            log(.warn, "zmx: skipping the live reap because the saved pane inventory is incomplete")
            return done()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let sessions = background.listSessions()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let sessions else { return done() }
                    let known = saved.map { saved in
                        localShells.reduce(into: saved) { known, shell in
                            known.formUnion(NativeZmx.claims(shell.localStore).claims.map(\.paneIdentity))
                        }
                    }
                    guard let names = ZmxClient.reapNames(sessions: sessions, knownPaneIdentities: known, decision: decision, log: { log($0) }) else {
                        return done()
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        background.kill(names: names)
                        DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
                    }
                }
            }
        }
    }

    /// finishLaunch is what follows the windows' sessions: the control socket, the servers and the launch profiles.
    private static func finishLaunch(version: String, requested: [String], requestedServer: String?, installServer: Bool,
                                     starting: (all: [String], saved: Set<String>), serversNow: [String]) {
        control = ControlSocket.start(path: socketPath, version: version) { await handle($0) }
        if control != nil { events.launched() }
        for name in serversNow { openStartingServer(name, saved: starting.saved, installing: installServer && name == requestedServer) }
        DispatchQueue.main.async { Keys.report(front?.window) }
        discoverProfiles { [front] in
            if serversNow.isEmpty {
                for name in starting.all { openStartingServer(name, saved: starting.saved, installing: installServer && name == requestedServer) }
            }
            for name in requested {
                if let profile = LaunchProfiles.named(name, in: profiles) {
                    front?.newSession(profile)
                } else {
                    log(.warn, "native shell: no launch profile named \(name)")
                }
            }
        }
        if starting.all.isEmpty { log("native shell: no agterm-server starts at launch") }
        NativeUpdates.shared.launched()
        Startup.finished()
    }

    /// serversAtLaunch are the server windows a launch opens: `--wsl`'s, those chosen to start at launch, then those open
    /// at the last quit that `remotes.conf` still defines. `saved` are the last, which reopen without asking.
    private static func serversAtLaunch(requested: String?) -> (all: [String], saved: Set<String>) {
        var all = (requested.map { [$0] } ?? []) + ServerLaunch.atLaunch(settings.serverLaunch).filter { $0 != requested }
        let defined = RemoteCommands.current.names
        let saved = book.servers.filter { !all.contains($0) && defined.contains(NativeControl.serverParts($0).name) }
        all += saved
        return (all, Set(saved))
    }

    private static var remoteCommandsExist: Bool {
        FileManager.default.fileExists(atPath: RemoteCommands.path(configDirectory: Keys.configDirectory).path)
    }

    private static func openStartingServer(_ name: String, saved: Set<String>, installing: Bool) {
        _ = openServerWindow(name, installing: installing, asking: !saved.contains(name), claiming: false)
    }

    /// loadWindow reads local window `id`'s tree; the first window imports the sessions a build before workspaces kept.
    /// Only a Live launch gives the store a daemon probe, as a Mac's does.
    private static func loadWindow(_ id: Foundation.UUID) -> (store: AppStore, paneIdentities: Set<Foundation.UUID>?) {
        let client = zmxClient!
        let directory = client.socketDirectory
        let loaded = LocalWindow.load(stateDirectory: stateDirectory, window: id, legacy: settings.localSessions, legacySelected: settings.selectedLocal,
                                      controlEventSink: events.sink(window: id),
                                      paneFinalizer: { identities in MainActor.assumeIsolated { _ = client.kill(paneIdentities: identities) } },
                                      daemonProbe: zmx.decision.active == .live ? { ZmxDaemonProbe.probe(directory: directory, pane: $0) } : nil)
        if let problem = LocalWindow.problems[id] { log(.error, "native shell: local window \(id): \(problem.logLine)") }
        return loaded
    }

    /// settleRestoredCompletions keeps each open local window's saved completions only where the daemon that wrote them
    /// still runs, once the launch reap has ended the orphans, and before the windows' panes attach. The event ring
    /// records nothing yet, and the sidebar's sync takes the restored status as its baseline, so no hook runs again.
    private static func settleRestoredCompletions() {
        for shell in localShells {
            shell.localStore.settleRestoredCompletions()
            shell.setNeedsRebuild()
        }
    }

    @discardableResult
    private static func openLocal(_ id: Foundation.UUID, store: AppStore? = nil, starting: Bool = true) -> NativeShell {
        // a window reopened later has no launch reap to wait for, and settles before its shell first reads the tree
        let store = store ?? {
            let loaded = loadWindow(id).store
            loaded.settleRestoredCompletions()
            return loaded
        }()
        NativeOrigin.shared.attachHeldQuestions(to: store)
        store.takeReviews(window: id)
        let shell = NativeShell(windowID: id, serverName: nil, store: store)
        open(shell, starting: starting)
        return shell
    }

    /// open lists and shows `shell`; with `starting` false the caller runs `started()` later, as the launch does.
    private static func open(_ shell: NativeShell, starting: Bool = true) {
        creating = shell
        shell.create()
        creating = nil
        shells.append(shell)
        active = shell
        // the window that was in front hides its sidebar now, even when Windows does not activate the new one
        if settings.interface.activeWindowOnly { applyActiveWindowOnly(reshowing: false) }
        if starting { shell.started() }
        if shell.serverName == nil { NativeOrigin.shared.windowsMayHaveChanged() }
    }

    static func saveSettings() {
        if settingsUnreadable {
            log(.error, "native shell: not saving \(settingsURL.path), which could not be read")
        } else {
            do {
                try settings.save(to: settingsURL)
            } catch {
                log(.error, "native shell: saving \(settingsURL.path) failed: \(error)")
            }
        }
        NativeOrigin.shared.settingsChanged()
    }

    /// settingsUnreadable is whether native.json exists but could not be read or names an unknown restore mode: its
    /// stand-in defaults must not replace it, so nothing is saved until the user picks a restore mode (#832).
    static private(set) var settingsUnreadable = false

    /// recoverSettings is the explicit pick of a restore mode on an unreadable native.json: it backs the file up and
    /// lets saves through again; false, still blocking, when the copy fails.
    static func recoverSettings() -> Bool {
        guard settingsUnreadable else { return true }
        do {
            let copy = try NativeSettings.backUp(settingsURL)
            log(.warn, "native shell: kept the unreadable \(settingsURL.path) as \(copy.path)")
            settingsUnreadable = false
            return true
        } catch {
            log(.error, "native shell: backing up \(settingsURL.path) failed: \(error)")
            return false
        }
    }

    static var unreadableSettingsNotice: NoticeBar.Message? {
        guard settingsUnreadable else { return nil }
        return NoticeBar.Message(source: "settings",
                                 text: "\(TerminalLink.native(settingsURL.path)) could not be read, so agterm saves no settings until you pick a restore mode in Settings ▸ General",
                                 severity: .error, actions: [.openSettings])
    }

    static func saveBook() {
        do {
            try book.save(stateDirectory: stateDirectory)
        } catch {
            log(.error, "native shell: saving the window library failed: \(error)")
        }
        NativeOrigin.shared.windowsMayHaveChanged()
    }

    // MARK: windows

    /// activated records `shell` as the front window and the library's frontmost local one.
    static func activated(_ shell: NativeShell) {
        let changed = active !== shell
        active = shell
        if settings.interface.activeWindowOnly { applyActiveWindowOnly(reshowing: changed) }
        guard shell.serverName == nil, book.frontmost != shell.windowID else { return }
        book.frontmost = shell.windowID
        saveBook()
    }

    /// applyActiveWindowOnly lays every window out again for Settings ▸ Interface ▸ Active window only, after the frontmost
    /// window or the window count changed; `reshowing` brings back a sidebar Hide Sidebar took away, as a Mac's frontmost
    /// window shows its own (agtermCore `InactiveWindowSidebar.reshows`).
    static func applyActiveWindowOnly(reshowing: Bool) {
        if InactiveWindowSidebar.reshows(activeOnly: settings.interface.activeWindowOnly, frontmostChanged: reshowing), !settings.sidebarVisible {
            settings.sidebarVisible = true
            saveSettings()
        }
        shells.forEach { $0.layout() }
    }

    /// newWindow adds an empty local window to the library and opens it; nil when the name is blank.
    @discardableResult
    static func newWindow(name: String? = nil, minimized: Bool = false, tint: SidebarTint? = nil) -> NativeShell {
        let entry = book.add(name: name)
        if let tint { book.setTint(entry.id, tint) }
        events.localWindows.insert(entry.id)
        saveBook()
        log("native shell: new window \(entry.name)")
        let shell = openLocal(entry.id)
        if minimized { ShowWindow(shell.window, SW_MINIMIZE) }
        return shell
    }

    /// openWindow opens a closed local window or raises an open one.
    static func openWindow(_ id: Foundation.UUID) {
        if let open = shells.first(where: { $0.windowID == id }) {
            raise(open)
            return
        }
        guard book.entry(id) != nil else { return }
        book.setOpen(id, true)
        book.frontmost = id
        saveBook()
        openLocal(id)
    }

    /// localForSession is where a local session started from a server window goes: the local window last in front, else
    /// the library's frontmost closed one reopened, so closing every local window does not grow the library.
    static func localForSession() -> NativeShell {
        if let open = frontLocal { return open }
        guard let id = book.launchIDs.first else { return newWindow() }
        openWindow(id)
        return frontLocal ?? newWindow()
    }

    static func raise(_ shell: NativeShell) {
        if IsIconic(shell.window) { ShowWindow(shell.window, SW_RESTORE) }
        SetForegroundWindow(shell.window)
        active = shell
        shell.focus()
    }

    /// windowOrder is every open window in the library's order, the server windows after the local ones.
    static var windowOrder: [NativeShell] {
        book.entries.compactMap { entry in shells.first { $0.windowID == entry.id } } + shells.filter { $0.serverName != nil }
    }

    /// stepWindow raises the next or previous open window, wrapping, as a Mac's Previous/Next Window.
    @discardableResult
    static func stepWindow(_ direction: WorkspaceNavigation, from current: NativeShell? = nil) -> NativeShell? {
        let order = windowOrder
        guard let id = WindowBook.step(order.map(\.windowID), from: (current ?? front)?.windowID, direction),
              let target = order.first(where: { $0.windowID == id }) else { return nil }
        raise(target)
        return target
    }

    /// tint is a window's tint from the library: this PC's own, for a server window too (#847).
    static func tint(_ id: Foundation.UUID) -> SidebarTint? {
        book.entry(id)?.tint ?? book.serverTints.first { NativeControl.remoteWindowID($0.key) == id }?.value
    }

    /// setWindowTint tints a local window, open or closed, or a listed server window, which its server never learns of.
    static func setWindowTint(_ id: Foundation.UUID, _ tint: SidebarTint?) async -> ControlResponse {
        if book.entry(id) != nil {
            book.setTint(id, tint)
        } else if let key = (book.servers + book.closedServers).first(where: { NativeControl.remoteWindowID($0) == id }) {
            book.setServerTint(key, tint)
        } else {
            return ControlResponse(ok: false, error: "a closed server window keeps no tint: open it first")
        }
        saveBook()
        shells.first { $0.windowID == id }?.windowMarkChanged()
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
    }

    /// isExposed is `window.list`'s `exposed` for window `id`: a local window's flag, or whether a server window is
    /// offered for other hosts to open through this one (#763).
    static func isExposed(_ id: Foundation.UUID) -> Bool {
        if book.entry(id) != nil { return book.isExposed(id) }
        return serverKey(of: id).map(book.exposedServers.contains) ?? false
    }

    /// serverKey(of:) is the server window whose id is `id`.
    static func serverKey(of id: Foundation.UUID) -> String? { serverKeys.first { NativeControl.remoteWindowID($0) == id } }

    /// setExposed records `window.expose`; a viewer streaming a window hidden here is refused at once. False for a server
    /// window whose catalog its server relays from another host, since a relay goes one hop.
    static func setExposed(_ id: Foundation.UUID, _ exposed: Bool) -> Bool {
        if book.entry(id) != nil {
            book.setExposed(id, exposed)
        } else {
            guard let key = serverKey(of: id) else { return false }
            if exposed, serverShell(key)?.serverRemote?.mirror.catalog?.relay == true { return false }
            book.setServerExposed(key, exposed)
        }
        saveBook()
        shells.first { $0.windowID == id }?.windowMarkChanged()
        if !exposed { NativeOrigin.shared.windowWithdrawn(id) }
        return true
    }

    /// renameWindow renames a local window or asks a server window's server nothing: a server's window is named after it.
    static func renameWindow(_ id: Foundation.UUID, to name: String) -> Bool {
        guard book.rename(id, to: name) else { return false }
        saveBook()
        shells.first { $0.windowID == id }?.windowMarkChanged()
        return true
    }

    /// closeWindow closes `shell` after asking about the local sessions it would end, as its close box does; the window
    /// stays while the question is up and when the user keeps it. A local window is marked closed in the library unless
    /// it is the last open one.
    static func closeWindow(_ shell: NativeShell, asking: Bool = true) {
        guard asking else { return close(shell) }
        shell.confirmClose { if $0 { close(shell) } }
    }

    private static func close(_ shell: NativeShell) {
        guard shells.contains(where: { $0 === shell }) else { return }
        DestroyWindow(shell.window)
    }

    /// closed runs once a window is destroyed: the library forgets it as open, and the app ends with the last window.
    static func closed(_ shell: NativeShell) {
        shells.removeAll { $0 === shell }
        shells.forEach { $0.keepReconnectTimer() }
        NativeOrigin.shared.windowClosed(shell.windowID)
        // a closed window's reviews stay open and come back when it opens again
        shell.reviewStore.keepReviews()
        if let key = shell.serverName {
            let name = NativeControl.serverParts(key).name
            if !shells.contains(where: { $0.serverName.map { NativeControl.serverParts($0).name } == name }) { RemoteForwards.stop(name) }
        }
        if active === shell { active = shells.last }
        if settings.interface.activeWindowOnly { applyActiveWindowOnly(reshowing: false) }
        // the last window stays open in the library, as every window does on Session ▸ Quit, so the next launch has it back
        if !quitting, !shells.isEmpty {
            if let name = shell.serverName { book.setServerOpen(name, false) } else { book.setOpen(shell.windowID, false) }
            saveBook()
        }
        guard shells.isEmpty else { return }
        RemoteForwards.stopAll()
        WinKeyHook.remove()
        UnregisterHotKey(messageWindow, NativeShell.quickHotkey)
        saveBook()
        finishLiveReset()
        stopPerfCountersAtExit()
        control?.close()
        PostQuitMessage(0)
    }

    /// quit closes every window once each agrees to end its local sessions, or without asking when `confirmed`. The
    /// windows ask one at a time, frontmost first, and the first Cancel stops it.
    static func quit(confirmed: Bool = false) {
        guard !confirmed else { return quitNow() }
        var asking = shells
        if let front, let index = asking.firstIndex(where: { $0 === front }) { asking.insert(asking.remove(at: index), at: 0) }
        func ask(_ remaining: ArraySlice<NativeShell>) {
            guard let shell = remaining.first else { return quitNow() }
            guard shells.contains(where: { $0 === shell }) else { return ask(remaining.dropFirst()) }
            shell.confirmClose(quitting: true) { if $0 { ask(remaining.dropFirst()) } }
        }
        ask(asking[...])
    }

    private static func quitNow() {
        quitting = true
        LiveInvites.shared.revokeAll()
        for shell in shells { DestroyWindow(shell.window) }
    }

    /// heldFile is window `id`'s file problem when this run keeps that file as it is.
    private static func heldFile(_ id: Foundation.UUID) -> LocalWindow.LoadProblem? {
        LocalWindow.problems[id].flatMap { $0.keepsFile ? $0 : nil }
    }

    /// deleteWindow removes a local window from the library with its sessions, ending their Live sessions daemons; never
    /// the last window.
    static func deleteWindow(_ id: Foundation.UUID) -> Bool {
        guard book.canRemove, book.entry(id) != nil else { return false }
        if let open = shells.first(where: { $0.windowID == id }) {
            quitting = true
            DestroyWindow(open.window)
            quitting = false
        }
        // a file this run could not read stays with its sessions, as its notice promised: they were never shown here to
        // delete. One that held is not read again, since a read that works now would hand them to the delete.
        let held = heldFile(id)
        let loaded = held == nil ? loadWindow(id).store : nil
        if let kept = held ?? heldFile(id) {
            log(.warn, "native shell: deleting window \(id) leaves \(kept.path) and its sessions, which this run did not read")
        } else if let loaded {
            let claims = NativeZmx.claims(loaded, window: id).claims.map(\.paneIdentity)
            if !claims.isEmpty { _ = zmxClient.kill(paneIdentities: claims) }
            try? FileManager.default.removeItem(at: LocalWindow.file(stateDirectory: stateDirectory, window: id))
        }
        reviews.cancelReviews(ofWindow: id)
        _ = book.remove(id)
        events.localWindows.remove(id)
        saveBook()
        if shells.isEmpty, let next = book.launchIDs.first { openWindow(next) }
        log("native shell: deleted window \(id)")
        return true
    }

    // MARK: server windows

    /// catalogBindings are the catalogs the open server windows show, so a second name for one server is refused.
    static let catalogBindings = ServerCatalogBindings()

    /// catalogDuplicate replaces server window `key`, whose server turned out to be `existing`'s, with `existing`, as a
    /// Mac's `remoteCatalogDuplicate` does: that window opens or comes forward, and `key`'s closes and is not kept for the
    /// next launch. Deferred one turn: the mirror is still inside the snapshot that found it.
    static func catalogDuplicate(_ key: String, of existing: String) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let open = serverShell(existing) { raise(open) } else { openServerWindow(existing) }
                if let duplicate = serverShell(key) { close(duplicate) }
                book.forgetServer(key)
                saveBook()
            }
        }
    }

    /// openServerWindow opens `name`'s server window and connects it, installing the server first when `installing`, or
    /// raises an open one and probes it again while it is not connected; nil once open, else why not. While nothing is
    /// chosen for the name, a first start that is `asking` first asks whether the server starts at launch. A window
    /// the user opens is `claiming`: on a Mac origin its first rows take the lead.
    @discardableResult
    static func openServerWindow(_ name: String, installing: Bool = false, asking ask: Bool = true, raising: Bool = true,
                                 timeout: Double? = nil, claiming: Bool = true) -> String? {
        if let open = serverShell(name) {
            if asking.contains(name) { return "agterm-server on \(name) is asking whether it starts at launch" }
            RemoteForwards.start(NativeControl.serverParts(name).name)
            open.reconnect(timeout: timeout)
            if raising { raise(open) }
            return nil
        }
        catalogBindings.opening(name)
        let shell = NativeShell(windowID: NativeControl.remoteWindowID(name), serverName: name, store: serverWindowStore(name))
        open(shell)
        book.setServerOpen(name, true)
        saveBook()
        RemoteForwards.start(NativeControl.serverParts(name).name)
        shell.connect(installing: installing, asking: ask, timeout: timeout, claiming: claiming)
        return nil
    }

    // a server window lists its server's sessions only; this tree stays empty and is never saved where a window's is
    private static func serverWindowStore(_ name: String) -> AppStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-win-server-windows")
        let store = AppStore(persistence: PersistenceStore(directory: directory, fileName: "\(NativeControl.remoteWindowID(name).uuidString).json"),
                             controlEventSink: nil, paneFinalizer: nil)
        store.ensureRoot()
        return store
    }

    /// remoteServers are the `remotes.conf` remotes, then any started that it no longer defines.
    static var remoteNames: [String] {
        let defined = RemoteCommands.current.names
        return defined + shells.compactMap(\.serverName).filter { !defined.contains($0) && NativeControl.serverParts($0).origin == nil }
    }

    /// serverKeys are every server window's key: the remotes, then the open or kept windows mirroring a Live sessions
    /// host's windows.
    static var serverKeys: [String] {
        let origins = (shells.compactMap(\.serverName) + book.liveWindows).filter { NativeControl.serverParts($0).origin != nil }
        // a Live sessions host lists its own windows only, as a Mac's library does, never an agterm-server window it has none of
        let liveHosts = Set(origins.map { NativeControl.serverParts($0).name })
        return remoteNames.filter { !liveHosts.contains($0) || serverShell($0) != nil }
            + origins.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    /// nameOrigin records the name of the host's window `key` mirrors, as its host reported it, for the title and reopen.
    static func nameOrigin(_ key: String, _ name: String) {
        book.setServerName(key, origin: name)
        saveBook()
        serverShell(key)?.serverRemote?.store.relayedHost = relayedHost(key)
    }

    /// relayedHost is the server the window `key` mirrors would be relayed from, read out of its name: a host names its
    /// server window after the server (#763).
    static func relayedHost(_ key: String) -> String? {
        book.serverNames[key].flatMap { RelayedChain.relayedHost(windowLabel: $0, via: NativeControl.serverParts(key).name) }
    }

    /// serverLabel is a server window's title: its remote, and for a Live sessions host `host · window`, as
    /// `WindowLibrary.newRemoteWindow` names it.
    static func serverLabel(_ key: String) -> String {
        let parts = NativeControl.serverParts(key)
        guard let origin = parts.origin else { return key }
        return book.serverNames[key] ?? "\(parts.name) · \(String(origin.uuidString.prefix(8)).lowercased())"
    }

    /// liveWindows asks `name` (`agtermctl version`) whether it is a Mac or agterm-linux in Live sessions and, if so, lists
    /// its windows, as agterm-linux's `remoteOrigin` does; nil for agterm-server or a host that does not answer, which the
    /// agterm-server path then probes and installs.
    static let probeDeadline = TestHooks.deadline(15)

    static func liveWindows(_ name: String, requested: String?, timeout: Double? = nil) async -> Result<[ControlWindowNode]?, NativeControl.Refusal> {
        let ask: @Sendable ([String]) -> ControlResponse? = { arguments in
            guard let argv = try? RemoteSession.controlCommand(host: name, arguments: arguments),
                  let ran = try? RemoteHost(name: name).run(argv, deadline: timeout ?? probeDeadline) else { return nil }
            if ran.status != 0 { log(.warn, "remote probe \(arguments.joined(separator: " ")) on \(name) exited \(ran.status): \(RemoteLink.lastLines(ran.stderr))") }
            return try? JSONDecoder().decode(ControlResponse.self, from: Data(ran.stdout.utf8))
        }
        let version = await Task.detached { ask(["version"]) }.value
        guard let version, version.ok else {
            return requested == nil ? .success(nil) : .failure(NativeControl.Refusal(message: "\(name) did not answer which windows it has"))
        }
        switch RemoteSessionCreate.originKind(version.result, host: name) {
        case .failure(let refusal): return version.result?.macCatalog == nil && requested == nil ? .success(nil) : .failure(NativeControl.Refusal(message: refusal.message))
        case .success(.server):
            return requested == nil ? .success(nil) : .failure(NativeControl.Refusal(message: "\(name) runs agterm-server, which has no windows to name"))
        case .success(.mac):
            return .success(await Task.detached { ask(["window", "list"]) }.value?.result?.windows ?? [])
        }
    }

    /// remoteOrigin is the window of `name` to mirror, through `RemoteOriginWindow.choose`; nil for agterm-server.
    static func remoteOrigin(_ name: String, requested: String?, timeout: Double?) async -> Result<ControlWindowNode?, NativeControl.Refusal> {
        switch await liveWindows(name, requested: requested, timeout: timeout) {
        case .failure(let refusal): return .failure(refusal)
        case .success(nil): return .success(nil)
        case .success(let windows?):
            return RemoteOriginWindow.choose(host: name, windows: windows, requested: requested).map(Optional.some).mapError { NativeControl.Refusal(message: $0.message) }
        }
    }

    // MARK: profiles

    /// applyProfileFile puts profiles.properties over the detected profiles, writing the commented starter when there
    /// is none; it runs once WSL has listed its distributions and again on Reload Keymap.
    static func applyProfileFile() {
        let url = LaunchProfiles.path(configDirectory: Keys.configDirectory)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: Keys.configDirectory, withIntermediateDirectories: true)
            try? Data(LaunchProfiles.template(detected: detectedProfiles).utf8).write(to: url, options: .withoutOverwriting)
        }
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let (overrides, diagnostics) = LaunchProfiles.overrides(fromProperties: text)
        for diagnostic in diagnostics { log(.warn, "profiles: line \(diagnostic.line): \(diagnostic.message)") }
        let resolved = LaunchProfiles.resolvingRemotes(LaunchProfiles.applying(overrides, to: detectedProfiles), conf: RemoteCommands.current.conf)
        for problem in resolved.problems { log(.warn, "profiles: \(problem)") }
        profiles = resolved.profiles
        log("native shell: \(profiles.count) launch profile(s): \(profiles.map(\.name).joined(separator: ", "))")
        shells.forEach { $0.profilesChanged() }
    }

    /// discoverProfiles adds the WSL distributions once `wsl.exe` lists them, off the UI thread: the first call can
    /// wait for the WSL service.
    private static func discoverProfiles(then done: @escaping @MainActor () -> Void) {
        let powerShell7 = NativeShell.powerShell7(), gitBash = NativeShell.gitBash()
        DispatchQueue.global().async {
            // without WSL, or with no distribution, wsl.exe prints why on stdout and fails; that text names none
            var listing = Data()
            if WSLRegistry.hasDistributions(), let wsl = try? HiddenProcess(commandLine: "wsl.exe --list --quiet", captureErrors: false) {
                wsl.closeInput()
                let output = wsl.readToEnd()
                wsl.waitUntilExit()
                if wsl.terminationStatus == 0 { listing = output }
            }
            let distributions = LaunchProfiles.distributions(fromWSLList: listing)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    detectedProfiles = LaunchProfiles.available(wslDistributions: distributions, powerShell7: powerShell7, gitBash: gitBash)
                    // first, so a `remote:` profile resolves against the seeded or repaired file
                    seedRemoteCommands(LaunchProfiles.serverDistributions(distributions), wslList: listing)
                    applyProfileFile()
                    done()
                }
            }
        }
    }

    /// agentHooksNotice names agent_hooks.conf's skipped lines while the file has any.
    static var agentHooksNotice: NoticeBar.Message?

    /// remotesNotice says what this launch's move into remotes.conf did, until dismissed.
    static var remotesNotice: NoticeBar.Message?

    static let defaultShellNotice: NoticeBar.Message? = {
        var units = [UInt16](repeating: 0, count: 1024)
        var size = DWORD(units.count * 2)
        let read = RegGetValueW(HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0002))), Array(#"SOFTWARE\OpenSSH"#.utf16) + [0], Array("DefaultShell".utf16) + [0],
                                DWORD(RRF_RT_REG_SZ), nil, &units, &size) == 0
        let text = SshDefaultShell.formerNotice(defaultShell: read ? String(decoding: units.prefix { $0 != 0 }, as: UTF16.self) : nil)
        return text.map { NoticeBar.Message(source: "sshd", text: $0, severity: .error) }
    }()

    /// seedRemoteCommands writes `remotes.conf` with a `wsl` record per WSL distribution when the file does not exist;
    /// an existing file is the user's and is never rewritten, but for the one a build before 0.50.0 seeded with
    /// misread names from `wslList`, still unchanged, which gets the names it should have had.
    static func seedRemoteCommands(_ distributions: [String], wslList: Data = Data()) {
        let configDirectory = Keys.configDirectory
        let url = RemoteCommands.path(configDirectory: configDirectory)
        if FileManager.default.fileExists(atPath: url.path) {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let repaired = LaunchProfiles.repairedRemotesConf(text, wslList: wslList) else { return }
            do {
                try Data(repaired.utf8).write(to: url, options: .atomic)
                log("native shell: rewrote \(url.path), seeded with misread WSL distribution names")
            } catch {
                log(.error, "native shell: could not rewrite \(url.path): \(error)")
            }
            for shell in shells { shell.rebuild() }
            return
        }
        let text = RemotesConf.template(distributions.map { RemotesConf.Record(name: $0, kind: .wsl, target: $0) })
        do {
            try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .withoutOverwriting)
            log("native shell: wrote \(url.path) with \(distributions.count) WSL distribution(s)")
        } catch {
            log(.error, "native shell: could not write \(url.path): \(error)")
        }
        for shell in shells { shell.rebuild() }
    }

    // MARK: settings

    /// settingsChanged shows Settings' kept values in every window but `source`, which already shows them.
    static func settingsChanged(from source: NativeShell) {
        for shell in shells where shell !== source { shell.settingsApplied() }
    }

    // MARK: banners and the global hotkey

    private static func makeMessageWindow() {
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-app".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = appWindowProcedure
            windowClass.hInstance = instance
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        // HWND_MESSAGE: a window with no surface, which receives what is posted or sent to it
        // named for the state directory, so a Jump List task's process finds the agterm serving its state (#833)
        let name = Array(JumpListTask.windowName(stateDirectory: stateDirectory.path).utf16) + [0]
        messageWindow = CreateWindowExW(0, className, name, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, instance, nil)
        if messageWindow == nil { log(.error, "native shell: the app message window failed: \(GetLastError())") }
        // an elevated agterm still takes a task a non-elevated taskbar started
        ChangeWindowMessageFilterEx(messageWindow, UINT(WM_COPYDATA), DWORD(MSGFLT_ALLOW), nil)
    }

    /// installJumpList writes the taskbar Jump List's tasks (#833). An isolated instance leaves the user's list alone
    /// unless a case asks for it with the `jump-list` test hook.
    private static func installJumpList() {
        guard Keys.isolatedState == nil || TestHooks.enabled(.jumpList) else { return }
        let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
        nt_set_jump_list(Array(NativeShell.appUserModelID.utf16) + [0], Array(executable.replacingOccurrences(of: "/", with: "\\").utf16) + [0],
                         Array(JumpListTask.entries.utf16) + [0])
        log("jump list: \(JumpListTask.allCases.count) task(s) for \(executable)")
    }

    /// perform runs a Jump List task (#833) as its command does in the window in front, which comes forward; New Window
    /// opens one, as the Mac's Dock menu does.
    static func perform(_ task: JumpListTask) {
        log("jump list: \(task.rawValue)")
        if task == .newWindow {
            raise(newWindow())
            return
        }
        guard let shell = front else { return }
        raise(shell)
        switch task {
        case .newSession: shell.windowCommand(.newSession)
        case .quickTerminal: shell.windowCommand(.quickTerminal)
        case .dashboard: shell.windowCommand(.dashboard)
        case .recentSessions: shell.showRecentSessions(under: .recent)
        case .attention: shell.windowCommand(.attentionPalette)
        case .newWindow: break
        }
    }

    /// openHandoff shows a console Windows handed agterm as its default terminal (#908) as a new session in the window in
    /// front, named after the program's title.
    static func openHandoff(_ handoff: ConsoleHandoff, command: String) {
        let shell = localForSession()
        if handoff.show != SW_SHOWMINNOACTIVE, handoff.show != SW_SHOWMINIMIZED, handoff.show != SW_MINIMIZE { raise(shell) }
        let title = handoff.title.isEmpty ? "Console" : (handoff.title as NSString).lastPathComponent
        if shell.newLocal(command: command, name: title) == nil {
            log(.warn, "default terminal: no session for a handed-over console")
            if DefaultTerminal.take(command) != nil { handoff.discard() }
        }
    }

    /// openSshLink opens an `ssh://` link Windows handed agterm (#909) in the window in front, which comes forward.
    static func openSshLink(_ raw: String) {
        guard let link = SshLink.parse(raw) else { return log(.warn, "ssh links: refused a link agterm cannot pass to ssh safely") }
        let shell = localForSession()
        raise(shell)
        shell.openSshLink(link)
    }

    private static func startToasts() {
        let icon = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
            .appendingPathComponent("agterm.png")
        let iconPath = FileManager.default.fileExists(atPath: icon.path) ? icon.path : ""
        toastsReady = nt_toast_init(UnsafeMutableRawPointer(messageWindow), toastMessage, Array(NativeShell.appUserModelID.utf16) + [0],
                                    Array("agterm".utf16) + [0], Array(iconPath.utf16) + [0]) != 0
        log("notification: banners \(toastsReady ? "ready" : "unavailable")\(nt_is_packaged() != 0 ? " (packaged)" : "")")
    }

    fileprivate static let toastMessage = UINT(WM_APP + 22)

    static func registerGlobalHotkey() {
        UnregisterHotKey(messageWindow, NativeShell.quickHotkey)
        guard let hotkey = Keys.keymap.globalHotkey else { return }
        if !RegisterHotKey(messageWindow, NativeShell.quickHotkey, UINT(hotkey.modifiers), UINT(hotkey.key)) {
            log(.warn, "native shell: global-hotkey is taken by another application (\(GetLastError()))")
        }
    }

    /// reveal answers a clicked banner: the window holding the session comes to the front with it selected.
    fileprivate static func reveal(_ id: Foundation.UUID) {
        _ = shells.first { $0.reveal(id) }
    }

    // MARK: control

    // the window commands act on no tree; the dispatcher's actions need one
    private static let libraryStore = serverWindowStore("")

    private static let windowCommands: Set<agtermCore.Command> = [.windowNew, .windowList, .windowSelect, .windowGo, .windowClose,
                                                                  .windowRename, .windowDelete, .windowResize, .windowMove,
                                                                  .windowZoom, .windowMinimize, .windowExpose, .windowTint, .zmxRelay]
    /// appCommands take no window, so a server window in front must not name itself on them
    // app-wide: a server window in front must not stamp its id on them, which they refuse (remote.list: #713)
    private static let appCommands: Set<agtermCore.Command> = [.updateCheck, .browserClear, .browserLinks, .browserProfile, .serverUpdates,
                                                               .hooksReload, .hooksList, .remoteList]

    /// handle runs a control request on the window it names: `--window`, else the window holding its target session or
    /// workspace, else the front one. The library's own commands run here.
    /// runCustomCommand starts a command a terminal's chord fired, in the window holding that terminal (the quick
    /// terminal's is the front one).
    static func runCustomCommand(_ command: CustomCommand, from terminal: NativeTerminal) {
        let shell = shells.first { $0.paneOrigin(terminal) != nil } ?? front
        shell?.runCustomCommand(command, from: shell?.paneOrigin(terminal) == nil ? nil : terminal, sessionless: true)
    }

    static func handle(_ request: ControlRequest) async -> ControlResponse {
        if let served = await NativeOrigin.shared.request(request) { return served }
        var request = request
        // its ID is a window, which routes it to that window's shell as `--window` does
        if request.cmd == .windowRemoteReconnect, let window = request.target, window.lowercased() != "active", request.args?.window == nil {
            var args = request.args ?? ControlArgs()
            args.window = window
            request.args = args
        }
        if windowCommands.contains(request.cmd) {
            return await ControlDispatcher(actions: NativeStructure(store: libraryStore, windows: NativeWindowActions())).dispatch(request)
                ?? ControlResponse(ok: false, error: "\(request.cmd.rawValue) is not supported on Windows")
        }
        var routed = request
        let target: NativeShell
        switch route(request) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let shell?): target = shell
        case .success(nil):
            guard let shell = front else { return ControlResponse(ok: false, error: "no window is open") }
            target = shell
        }
        // the window a request runs in is named by its id, which is all a window's own resolution knows; a server
        // window's tree is its server's, so its requests name that window even when they name none
        let named = routed.args?.window.map { $0.lowercased() != "active" } ?? false
        // a panel opened in every window names none, which a stamped id would refuse
        let everyWindow = request.cmd == .sidebarPanelOpen && request.args?.allWindows == true
        if named || (target.serverName != nil && !appCommands.contains(request.cmd) && !everyWindow) {
            var args = routed.args ?? ControlArgs()
            args.window = target.windowID.uuidString
            routed.args = args
        }
        var response = await NativeControl.handle(routed, host: target, version: version)
        if request.cmd == .version, response.ok { response.result?.macCatalog = NativeOrigin.shared.versions }
        return response
    }

    struct Refusal: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// route is the window `request` names: nil for none, a refusal for a window that is not open.
    private static func route(_ request: ControlRequest) -> Result<NativeShell?, Refusal> {
        if let window = request.args?.window, window.lowercased() != "active" {
            switch resolveWindow(window) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let id):
                guard let shell = shells.first(where: { $0.windowID == id }) else { return .failure(Refusal("window is not open: \(window)")) }
                return .success(shell)
            }
        }
        guard let target = request.target, target.lowercased() != "active" else { return .success(nil) }
        let holders = shells.filter { $0.holds(target) }
        return .success(holders.count == 1 ? holders[0] : nil)
    }

    /// resolveWindow resolves `target` over the library's windows and the server windows, as `--window` takes them.
    static func resolveWindow(_ target: String?) -> Result<Foundation.UUID, Refusal> {
        guard let target, target.lowercased() != "active" else {
            return front.map { .success($0.windowID) } ?? .failure(Refusal("no window is open"))
        }
        let candidates = book.entries.map(\.id) + serverKeys.map(NativeControl.remoteWindowID)
        let byName = book.entries.filter { $0.name == target }.map(\.id) + remoteNames.filter { $0 == target }.map(NativeControl.remoteWindowID)
        if byName.count == 1 { return .success(byName[0]) }
        switch ControlResolve.resolve(target, candidates: candidates, active: front?.windowID) {
        case .resolved(let id): return .success(id)
        case let resolution: return .failure(Refusal(ControlResolve.errorMessage(noun: "window", target: target, resolution: resolution)))
        }
    }

    /// windowNodes are `window.list`'s rows: the library's windows in order, then every remote's server window.
    static var windowNodes: [ControlWindowNode] {
        let front = front
        let locals = book.entries.map { entry in
            let open = shells.first { $0.windowID == entry.id }
            var node = ControlWindowNode(id: entry.id.uuidString, name: entry.name, open: open != nil, active: open != nil && open === front,
                                         autoFollowMs: open?.settings.agentStatus.autoFollow.timeout.map { Int($0 * 1000) },
                                         geometry: open?.geometry, fullscreen: open?.fullscreen, zoomed: open?.windowMaximized,
                                         minimized: open?.windowMinimized)
            node.tint = entry.tint?.color.rawValue
            node.tintOn = entry.tint?.parts.map(\.rawValue)
            node.exposed = entry.exposed ?? true
            return node
        }
        let servers = serverKeys.map { name in
            let open = serverShell(name)
            let parts = NativeControl.serverParts(name)
            var node = ControlWindowNode(id: NativeControl.remoteWindowID(name).uuidString, name: serverLabel(name), open: open != nil,
                                         active: open != nil && open === front, geometry: open?.geometry, fullscreen: open?.fullscreen,
                                         zoomed: open?.windowMaximized, minimized: open?.windowMinimized)
            let store = open?.serverStore
            node.tint = book.serverTints[name]?.color.rawValue
            node.tintOn = book.serverTints[name]?.parts.map(\.rawValue)
            node.exposed = book.exposedServers.contains(name)
            node.relay = open?.serverRemote?.mirror.catalog?.relay
            node.remote = ControlRemoteWindow(host: parts.name, catalogID: nil, state: open?.serverState,
                                              detachedSessions: store?.catalogDetachedSessions ?? [],
                                              detachedWorkspaces: store?.catalogDetachedWorkspaces ?? [],
                                              origin: parts.origin == nil ? nil : "mac", originWindow: parts.origin,
                                              forward: RemoteForwards.readback(parts.name), paused: open?.serverLoginsPaused == true)
            return node
        }
        return locals + servers
    }

    /// remoteWindowProjections is every open local window's tree, the windows `zmx tree` offers another machine.
    static var remoteWindowProjections: [RemoteWindowProjection] {
        book.entries.compactMap { entry in
            shells.first { $0.windowID == entry.id }.map { RemoteWindowProjection(id: entry.id.uuidString, name: entry.name, tree: NativeControl.tree($0)) }
        }
    }

    /// zmxClaims are every local window's pane claims, a closed window's read from its file, as `WindowLibrary.paneClaims`.
    static var zmxClaims: ZmxClaimWalk {
        var claims: [ZmxPaneClaim] = []
        var complete = true
        for entry in book.entries {
            let open = shells.first { $0.windowID == entry.id }
            let walk = NativeZmx.claims(open?.localStore ?? loadWindow(entry.id).store, window: entry.id, name: entry.name,
                                        state: open == nil ? .closed : .open)
            claims += walk.claims
            complete = complete && walk.complete
        }
        return ZmxClaimWalk(claims: claims, complete: complete)
    }
}

/// NativeWindowActions serves the window library's control commands through agtermCore's dispatcher, which owns their
/// argument checks, as macOS `ControlServer+Windows` does.
@MainActor
private struct NativeWindowActions: NativeWindowLibrary {
    func windowNew(name: String?, minimized: Bool) -> ControlResponse {
        let shell = NativeApp.newWindow(name: name, minimized: minimized)
        return ControlResponse(ok: true, result: ControlResult(id: shell.windowID.uuidString))
    }

    func windowList() -> ControlResponse { ControlResponse(ok: true, result: ControlResult(windows: NativeApp.windowNodes)) }

    func windowSelect(_ target: String?) -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            if let name = NativeApp.serverKeys.first(where: { NativeControl.remoteWindowID($0) == id }) {
                if let refusal = NativeApp.openServerWindow(name, asking: false) { return ControlResponse(ok: false, error: refusal) }
            } else {
                NativeApp.openWindow(id)
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func windowGo(direction: WorkspaceNavigation) -> ControlResponse {
        guard let target = NativeApp.stepWindow(direction) else { return ControlResponse(ok: false, error: "no other open window") }
        return ControlResponse(ok: true, result: ControlResult(id: target.windowID.uuidString))
    }

    func windowClose(_ target: String?) async -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard let shell = NativeApp.shells.first(where: { $0.windowID == id }) else { return ControlResponse(ok: false, error: "window is not open") }
            // an open review's last change is saved first, as on a Mac; a window that cannot save it stays open
            let reviews = ReviewClosing(windows: [id])
            if reviews.isNeeded, let problem = await reviews.save() {
                reviews.keepOpen()
                return ControlResponse(ok: false, error: "window.close: \(problem)")
            }
            shell.reviewsSaved = true
            NativeApp.closeWindow(shell, asking: false)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func windowRename(_ target: String?, name: String) -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard NativeApp.book.entry(id) != nil else { return ControlResponse(ok: false, error: "a server window is named after its server") }
            guard NativeApp.renameWindow(id, to: name) else { return ControlResponse(ok: false, error: "window.rename requires a name") }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func windowDelete(_ target: String?) -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard NativeApp.book.entry(id) != nil else { return ControlResponse(ok: false, error: "a server window cannot be deleted") }
            guard NativeApp.deleteWindow(id) else { return ControlResponse(ok: false, error: "cannot delete the last window") }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func windowResize(_ target: String?, width: Int, height: Int) -> ControlResponse {
        openShell(target) { shell in
            // a full-screen window's frame is its monitor's, where a Mac would answer ok and leave it there
            guard let size = shell.resizeWindow(width: width, height: height) else { return ControlResponse(ok: false, error: Self.fullScreenRefusal) }
            return ControlResponse(ok: true, result: ControlResult(id: shell.windowID.uuidString, width: size.width, height: size.height))
        }
    }

    func windowMove(_ target: String?, x: Int, y: Int, display: Int?) -> ControlResponse {
        let count = NativeShell.monitors.count
        if let display, display < 0 || display >= count { return ControlResponse(ok: false, error: "display \(display) out of range (have \(count))") }
        return openShell(target) { shell in
            guard shell.moveWindow(x: x, y: y, display: display) else { return ControlResponse(ok: false, error: Self.fullScreenRefusal) }
            return ControlResponse(ok: true, result: ControlResult(id: shell.windowID.uuidString))
        }
    }

    func windowZoom(_ target: String?) -> ControlResponse {
        openShell(target) { shell in
            // maximizing under full screen would leave the monitor-covering frame for a maximized one
            guard !shell.fullscreen else { return ControlResponse(ok: false, error: Self.fullScreenRefusal) }
            shell.toggleMaximized()
            return ControlResponse(ok: true, result: ControlResult(id: shell.windowID.uuidString))
        }
    }

    func windowMinimize(_ target: String?, mode: ControlToggleMode) -> ControlResponse {
        openShell(target) { shell in
            guard !shell.fullscreen else {
                return ControlResponse(ok: false, error: "cannot minimize a full-screen window — window.fullscreen it first")
            }
            shell.setMinimized(mode.desiredValue(current: shell.windowMinimized))
            return ControlResponse(ok: true, result: ControlResult(id: shell.windowID.uuidString))
        }
    }

    func windowExpose(_ target: String?, mode: ControlToggleMode) -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard NativeApp.setExposed(id, mode.desiredValue(current: NativeApp.isExposed(id))) else {
                return ControlResponse(ok: false, error: WindowInfo.relayedExposeRefusal)
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func zmxRelay(_ relay: ControlZmxRelay) -> ControlResponse { NativeOrigin.shared.relay(relay) }

    func setWindowTint(_ target: String?, update: ControlTintUpdate) async -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id): return await NativeApp.setWindowTint(id, update.resolved(over: NativeApp.tint(id), startingOn: SidebarTint.windowPlacement))
        }
    }

    func windowNew(name: String?, minimized: Bool, tint: SidebarTint) -> ControlResponse {
        let shell = NativeApp.newWindow(name: name, minimized: minimized, tint: tint)
        return ControlResponse(ok: true, result: ControlResult(id: shell.windowID.uuidString))
    }

    private static let fullScreenRefusal = "window is full screen — window.fullscreen it first"

    private func openShell(_ target: String?, _ body: (NativeShell) -> ControlResponse) -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard let shell = NativeApp.shells.first(where: { $0.windowID == id }) else {
                return ControlResponse(ok: false, error: "window not open — window.select it first")
            }
            return body(shell)
        }
    }
}

private let appWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        switch message {
        case UINT(WM_HOTKEY):
            if wParam == WPARAM(NativeShell.quickHotkey) { NativeApp.front?.toggleQuick() }
            return 0
        case UINT(WM_COPYDATA):
            // a Jump List task's process (#833): answered at once, run once the sender is free, as it may open a menu
            if let link = JumpListHandOff.receivedLink(lParam) {
                // an `ssh://` link Windows opened another agterm.exe with (#909)
                DispatchQueue.main.async { NativeApp.openSshLink(link) }
                return 1
            }
            guard let task = JumpListHandOff.received(lParam) else { return 0 }
            DispatchQueue.main.async { NativeApp.perform(task) }
            return 1
        case NativeApp.toastMessage:
            if let text = UnsafeMutablePointer<UInt16>(bitPattern: Int(lParam)) {
                let group = String(decodingCString: text, as: UTF16.self)
                nt_toast_free(text)
                if let id = Foundation.UUID(uuidString: group) { NativeApp.reveal(id) }
            }
            return 0
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}
