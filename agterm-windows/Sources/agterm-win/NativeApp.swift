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
    /// creating is the shell whose window CreateWindowExW is making; its first messages arrive before it has the handle.
    static var creating: NativeShell?
    /// active is the window last activated, which a request naming no window and the quick terminal act on.
    static var active: NativeShell?
    static var book = WindowBook(entries: [])
    static private(set) var settingsURL = URL(fileURLWithPath: "native.json")
    static var settings = NativeSettings()
    /// installedIcon is the app icon the installer chose, the icon file beside agterm-win.exe; nil for a portable copy.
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
    // set while File ▸ Quit closes every window, which then all stay open in the library for the next launch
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

    /// serverShell is `name`'s agterm-server window; a Live sessions host's windows are `liveShells`.
    static func serverShell(_ name: String) -> NativeShell? { shells.first { $0.serverName == name && $0.serverOrigin == nil } }
    /// liveShells are the open windows mirroring a window of a Live sessions host (#352).
    static var liveShells: [NativeShell] { shells.filter { $0.serverOrigin != nil } }

    static var localShells: [NativeShell] { shells.filter { $0.serverName == nil } }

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
        settings = NativeSettings.load(from: url)
        let directory = stateDirectory
        zmx = ZmxLaunch(executablePath: localZmx(), stateDirectory: directory.path, requested: settings.general.restoreMode)
        let client = ZmxClient(executablePath: zmx.executablePath, socketDirectory: zmx.socketDirectory, runner: NativeShell.runZmx,
                               log: { log($0) })
        zmxClient = client
        log("native shell: restore mode \(zmx.decision.requested.rawValue), active \(zmx.decision.active.rawValue)"
            + (zmx.decision.liveUnavailableReason.map { ", live unavailable: \($0)" } ?? "") + ", zmx \(zmx.executablePath) in \(zmx.socketDirectory)")
        Startup.phase("Reading windows")
        book = WindowBook.load(stateDirectory: directory, legacySessions: !settings.localSessions.isEmpty)
        let starting = serversAtLaunch(requested: requestedServer)
        // remote.properties defines the names a server window starts, so without it (a first launch) they wait for
        // discovery to write it and a local window holds the launch meanwhile, as it does for requested profiles
        let serversNow = requested.isEmpty && remoteCommandsExist ? starting.all : []
        // a remote dropped from remote.properties leaves the library; the rest stay until their windows open, so a launch
        // that ends before discovery keeps them for the next one
        if remoteCommandsExist {
            let defined = RemoteCommands.current.names
            for window in book.servers + book.closedServers where !defined.contains(window.host) { book.forgetServer(window) }
        }
        let opening = book.launchIDs(serversOpening: !serversNow.isEmpty || (remoteCommandsExist && book.servers.contains { $0.origin != nil }))
        // every window's panes are known daemons, a closed window's included, so a Live launch reaps only orphans
        var known: Set<Foundation.UUID>? = []
        var stores: [Foundation.UUID: AppStore] = [:]
        for entry in book.entries {
            let loaded = loadWindow(entry.id)
            if let identities = loaded.paneIdentities { known?.formUnion(identities) } else { known = nil }
            if opening.contains(entry.id) { stores[entry.id] = loaded.store }
        }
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
        Startup.phase("Preparing hooks and notifications")
        makeMessageWindow()
        try? FileManager.default.createDirectory(atPath: ControlResolve.windowsSocketRoot, withIntermediateDirectories: true)
        hooks.scheduler.onFailure = { entry, detail in
            log("hooks: on \(entry.kind.rawValue) \(entry.command) failed: \(detail)")
            front?.reportHookFailure(entry, detail: detail)
        }
        events.onEvent = { hooks.scheduler.dispatch($0) }
        log("hooks: \(hooks.path.path), \(hooks.reload()) diagnostic(s), \(hooks.list().hooks.count) hook(s)")
        startToasts()
        WinKeyHook.owns = { window in shells.contains { $0.window == window } }
        Keys.onReload = {
            applyProfileFile()
            WinKeyHook.update()
            registerGlobalHotkey()
            shells.forEach { $0.updateTips() }
        }
        WinKeyHook.update()
        registerGlobalHotkey()
        // the windows paint before their sessions start: the reap below must finish first, and runs zmx.exe off the main thread
        Startup.phase("Opening windows")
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
        Startup.phase("Checking live sessions")
        let launchKnown = known
        // posted, so the windows' first paint is handled before anything else runs
        DispatchQueue.main.async {
            Startup.blocking {
                consumeLiveReset()
                client.endLegacyDaemons(in: ZmxSupport.legacyWindowsSocketDirectory(forStateDirectory: legacyStateDirectory.path))
            }
            reapInBackground(client, known: launchKnown) {
                guard !quitting else { return }
                Startup.phase("Starting sessions")
                Startup.background = false
                Startup.blocking {
                    for shell in pending where shells.contains(where: { $0 === shell }) { shell.started() }
                }
                finishLaunch(version: version, requested: requested, requestedServer: requestedServer, installServer: installServer,
                             starting: starting, serversNow: serversNow)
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
            log("zmx: skipping the live reap because the saved pane inventory is incomplete")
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
        let liveNow = remoteCommandsExist
        if liveNow { openSavedLiveWindows() }
        DispatchQueue.main.async { Keys.report(front?.window) }
        discoverProfiles { [front] in
            if serversNow.isEmpty {
                for name in starting.all { openStartingServer(name, saved: starting.saved, installing: installServer && name == requestedServer) }
            }
            if !liveNow { openSavedLiveWindows() }
            for name in requested {
                if let profile = LaunchProfiles.named(name, in: profiles) {
                    front?.newSession(profile)
                } else {
                    log("native shell: no launch profile named \(name)")
                }
            }
        }
        if starting.all.isEmpty { log("native shell: no agterm-server starts at launch") }
        NativeUpdates.shared.launched()
        Startup.finished()
    }

    /// serversAtLaunch are the server windows a launch opens: `--wsl`'s, those chosen to start at launch, then those open
    /// at the last quit that `remote.properties` still defines. `saved` are the last, which reopen without asking.
    private static func serversAtLaunch(requested: String?) -> (all: [String], saved: Set<String>) {
        var all = (requested.map { [$0] } ?? []) + ServerLaunch.atLaunch(settings.serverLaunch).filter { $0 != requested }
        let defined = RemoteCommands.current.names
        let saved = book.servers.filter { $0.origin == nil }.map(\.host).filter { !all.contains($0) && defined.contains($0) }
        all += saved
        return (all, Set(saved))
    }

    private static var remoteCommandsExist: Bool {
        FileManager.default.fileExists(atPath: RemoteCommands.path(configDirectory: Keys.configDirectory).path)
    }

    private static func openStartingServer(_ name: String, saved: Set<String>, installing: Bool) {
        _ = openServerWindow(name, installing: installing, asking: !saved.contains(name))
    }

    /// openSavedLiveWindows reopens the Live sessions host windows open at the last quit whose remote is still defined.
    private static func openSavedLiveWindows() {
        let defined = RemoteCommands.current.names
        for window in book.servers where window.origin != nil && defined.contains(window.host) { openLiveWindow(window) }
    }

    /// loadWindow reads local window `id`'s tree; the first window imports the sessions a build before workspaces kept.
    private static func loadWindow(_ id: Foundation.UUID) -> (store: AppStore, paneIdentities: Set<Foundation.UUID>?) {
        let client = zmxClient!
        return LocalWindow.load(stateDirectory: stateDirectory, window: id, legacy: settings.localSessions, legacySelected: settings.selectedLocal,
                                controlEventSink: events.sink(window: id),
                                paneFinalizer: { identities in MainActor.assumeIsolated { _ = client.kill(paneIdentities: identities) } })
    }

    @discardableResult
    private static func openLocal(_ id: Foundation.UUID, store: AppStore? = nil, starting: Bool = true) -> NativeShell {
        let shell = NativeShell(windowID: id, server: nil, store: store ?? loadWindow(id).store)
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
        if starting { shell.started() }
    }

    static func saveSettings() {
        do {
            try settings.save(to: settingsURL)
        } catch {
            log("native shell: saving \(settingsURL.path) failed: \(error)")
        }
    }

    static func saveBook() {
        do {
            try book.save(stateDirectory: stateDirectory)
        } catch {
            log("native shell: saving the window library failed: \(error)")
        }
    }

    // MARK: windows

    /// activated records `shell` as the front window and the library's frontmost local one.
    static func activated(_ shell: NativeShell) {
        active = shell
        guard shell.serverName == nil, book.frontmost != shell.windowID else { return }
        book.frontmost = shell.windowID
        saveBook()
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

    /// tint is a local window's tint from the library, or an open server window's from its server's catalog.
    static func tint(_ id: Foundation.UUID) -> SidebarTint? {
        book.entry(id)?.tint ?? shells.first { $0.windowID == id && $0.serverName != nil }?.serverStore?.windowTint
    }

    /// setWindowTint tints a local window, open or closed, or asks an open server window's server, which every viewer
    /// shares; the title bar repaints when the tint arrives.
    static func setWindowTint(_ id: Foundation.UUID, _ tint: SidebarTint?) async -> ControlResponse {
        if book.entry(id) != nil {
            book.setTint(id, tint)
            saveBook()
            shells.first { $0.windowID == id }?.windowMarkChanged()
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
        guard let shell = shells.first(where: { $0.windowID == id && $0.serverName != nil }), shell.serverStore != nil else {
            return ControlResponse(ok: false, error: "a server window's tint is its server's: open the window first")
        }
        if shell.serverOriginIsMac { return ControlResponse(ok: false, error: "a Mac's window keeps no tint") }
        return await shell.performRemote(.setWindowTint(ControlTintUpdate(tint)), window: id, select: false)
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
        if shell.serverName == nil { NativeOrigin.shared.windowClosed(shell.windowID) }
        if active === shell { active = shells.last }
        // the last window stays open in the library, as every window does on File ▸ Quit, so the next launch has it back
        if !quitting, !shells.isEmpty {
            if let window = shell.serverWindow { book.setServerOpen(window, false) } else { book.setOpen(shell.windowID, false) }
            saveBook()
        }
        guard shells.isEmpty else { return }
        WinKeyHook.remove()
        UnregisterHotKey(messageWindow, NativeShell.quickHotkey)
        saveBook()
        finishLiveReset()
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
        for shell in shells { DestroyWindow(shell.window) }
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
        let claims = NativeZmx.claims(loadWindow(id).store, window: id).claims.map(\.paneIdentity)
        if !claims.isEmpty { _ = zmxClient.kill(paneIdentities: claims) }
        try? FileManager.default.removeItem(at: LocalWindow.file(stateDirectory: stateDirectory, window: id))
        _ = book.remove(id)
        events.localWindows.remove(id)
        saveBook()
        if shells.isEmpty, let next = book.launchIDs.first { openWindow(next) }
        log("native shell: deleted window \(id)")
        return true
    }

    // MARK: server windows

    /// openServerWindow opens `name`'s server window and connects it, installing the server first when `installing`, or
    /// raises an open one and probes it again while it is not connected; nil once open, else why not. While nothing is
    /// chosen for the name, a first start that is `asking` first asks whether the server starts at launch.
    @discardableResult
    static func openServerWindow(_ name: String, installing: Bool = false, asking ask: Bool = true, raising: Bool = true) -> String? {
        if let open = serverShell(name) {
            if asking.contains(name) { return "agterm-server on \(name) is asking whether it starts at launch" }
            open.reconnect()
            if raising { raise(open) }
            return nil
        }
        let window = ServerWindow(host: name)
        let shell = NativeShell(windowID: window.id, server: window, store: serverWindowStore(window.id))
        open(shell)
        book.setServerOpen(window, true)
        saveBook()
        shell.connect(installing: installing, asking: ask)
        return nil
    }

    /// LiveHostAnswer is what a remote said it serves windows from: agterm-server, or a Live sessions host's windows.
    enum LiveHostAnswer {
        case server
        case windows([ControlWindowNode])
        case refused(String)
    }

    /// liveHostWindows asks `name` what it is, as a Mac's `remoteOrigin` does: a Live sessions host answers its windows.
    /// An open agterm-server window answers for its remote without asking it again.
    static func liveHostWindows(_ name: String, requested: String?) async -> LiveHostAnswer {
        if requested == nil, serverShell(name) != nil { return .server }
        let knownLive = book.liveWindows.contains { $0.host == name }
        let host = RemoteHost(name: name)
        switch LiveHostOrigin.step(await remoteControl(host, ["version"]), host: name, requested: requested, knownLive: knownLive) {
        case .server: return .server
        case .refused(let message): return .refused(message)
        case .listWindows:
            guard let windows = await remoteControl(host, ["window", "list"])?.result?.windows else {
                return .refused("\(name) did not list its windows")
            }
            return .windows(windows)
        }
    }

    /// remoteControl runs `agtermctl` with `arguments` on `host`, nil when it does not answer with a reply.
    private static func remoteControl(_ host: RemoteHost, _ arguments: [String]) async -> ControlResponse? {
        let reply = await Task.detached { () -> ControlResponse? in
            guard let command = try? RemoteSession.controlCommand(host: host.name, arguments: arguments),
                  let ran = try? host.run(command) else { return nil }
            return try? JSONDecoder().decode(ControlResponse.self, from: Data(ran.stdout.utf8))
        }.value
        log("remote \(host.name): agtermctl \(arguments.joined(separator: " ")): \(reply.map { $0.ok ? "ok" : $0.error ?? "refused" } ?? "no answer")")
        return reply
    }

    /// openLiveWindow opens the window mirroring `window` of Live sessions host `name`, as `openServerWindow` opens a server's.
    static func openLiveWindow(_ name: String, window: ControlWindowNode) -> Result<Foundation.UUID, LiveHostOrigin.Refusal> {
        guard let origin = Foundation.UUID(uuidString: window.id) else { return .failure(LiveHostOrigin.Refusal("\(name) listed window \(window.id)")) }
        return .success(openLiveWindow(ServerWindow(host: name, origin: origin, originName: window.name)))
    }

    @discardableResult
    static func openLiveWindow(_ window: ServerWindow) -> Foundation.UUID {
        if let open = shells.first(where: { $0.windowID == window.id }) {
            raise(open)
            return window.id
        }
        let shell = NativeShell(windowID: window.id, server: window, store: serverWindowStore(window.id))
        open(shell)
        book.setServerOpen(window, true)
        saveBook()
        shell.connect(installing: false, asking: false)
        return window.id
    }

    // a server window lists its server's sessions only; this tree stays empty and is never saved where a window's is
    private static func serverWindowStore(_ id: Foundation.UUID) -> AppStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-win-server-windows")
        let store = AppStore(persistence: PersistenceStore(directory: directory, fileName: "\(id.uuidString).json"),
                             controlEventSink: nil, paneFinalizer: nil)
        store.ensureRoot()
        return store
    }

    /// remoteServers are the `remote.properties` remotes, then any started that it no longer defines.
    static var remoteNames: [String] {
        let defined = RemoteCommands.current.names
        return defined + shells.compactMap(\.serverName).filter { !defined.contains($0) }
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
        for diagnostic in diagnostics { log("profiles: line \(diagnostic.line): \(diagnostic.message)") }
        profiles = LaunchProfiles.applying(overrides, to: detectedProfiles)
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
            if let wsl = try? HiddenProcess(commandLine: "wsl.exe --list --quiet", captureErrors: false) {
                wsl.closeInput()
                let output = wsl.readToEnd()
                wsl.waitUntilExit()
                if wsl.terminationStatus == 0 { listing = output }
            }
            let distributions = LaunchProfiles.distributions(fromWSLList: listing)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    detectedProfiles = LaunchProfiles.available(wslDistributions: distributions, powerShell7: powerShell7, gitBash: gitBash)
                    applyProfileFile()
                    seedRemoteCommands(LaunchProfiles.serverDistributions(distributions))
                    done()
                }
            }
        }
    }

    /// seedRemoteCommands writes `remote.properties` with a line per WSL distribution when the file does not exist; an
    /// existing file is the user's and is never rewritten.
    static func seedRemoteCommands(_ distributions: [String]) {
        let configDirectory = Keys.configDirectory
        let url = RemoteCommands.path(configDirectory: configDirectory)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let text = RemoteCommands.template(distributions.map { (name: $0, command: "wsl.exe -d \($0) -e") })
        do {
            try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .withoutOverwriting)
            log("native shell: wrote \(url.path) with \(distributions.count) WSL distribution(s)")
        } catch {
            log("native shell: could not write \(url.path): \(error)")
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
        messageWindow = CreateWindowExW(0, className, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, instance, nil)
        if messageWindow == nil { log("native shell: the app message window failed: \(GetLastError())") }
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
            log("native shell: global-hotkey is taken by another application (\(GetLastError()))")
        }
    }

    /// reveal answers a clicked banner: the window holding the session comes to the front with it selected.
    fileprivate static func reveal(_ id: Foundation.UUID) {
        _ = shells.first { $0.reveal(id) }
    }

    // MARK: control

    // the window commands act on no tree; the dispatcher's actions need one
    private static let libraryStore = serverWindowStore(NativeControl.remoteWindowID(""))

    private static let windowCommands: Set<agtermCore.Command> = [.windowNew, .windowList, .windowSelect, .windowGo, .windowClose,
                                                                  .windowRename, .windowDelete, .windowResize, .windowMove,
                                                                  .windowZoom, .windowMinimize, .windowTint]
    /// appCommands take no window, so a server window in front must not name itself on them
    private static let appCommands: Set<agtermCore.Command> = [.updateCheck, .browserClear, .browserLinks, .serverUpdates,
                                                               .hooksReload, .hooksList]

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
        if named || (target.serverName != nil && !appCommands.contains(request.cmd)) {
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
        let live = book.liveWindows
        let candidates = book.entries.map(\.id) + remoteNames.map { NativeControl.remoteWindowID($0) } + live.map(\.id)
        let byName = book.entries.filter { $0.name == target }.map(\.id) + remoteNames.filter { $0 == target }.map { NativeControl.remoteWindowID($0) }
            + live.filter { $0.title == target }.map(\.id)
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
                                         geometry: open?.geometry, fullscreen: open?.fullscreen, zoomed: open?.windowMaximized,
                                         minimized: open?.windowMinimized)
            node.tint = entry.tint?.color.rawValue
            node.tintOn = entry.tint?.parts.map(\.rawValue)
            return node
        }
        let node = { (window: ServerWindow, open: NativeShell?) in
            var node = ControlWindowNode(id: window.id.uuidString, name: window.title, open: open != nil,
                                         active: open != nil && open === front, geometry: open?.geometry, fullscreen: open?.fullscreen,
                                         zoomed: open?.windowMaximized, minimized: open?.windowMinimized)
            let store = open?.serverStore
            node.tint = store?.windowTint?.color.rawValue
            node.tintOn = store?.windowTint?.parts.map(\.rawValue)
            node.remote = ControlRemoteWindow(host: window.host, catalogID: nil, state: open?.serverState,
                                              detachedSessions: store?.catalogDetachedSessions ?? [],
                                              detachedWorkspaces: store?.catalogDetachedWorkspaces ?? [])
            return node
        }
        // a Live sessions host lists its own windows only, as a Mac's library does, never an agterm-server window it has none of
        let liveHosts = Set(book.liveWindows.map(\.host))
        return locals + remoteNames.filter { !liveHosts.contains($0) || serverShell($0) != nil }.map { node(ServerWindow(host: $0), serverShell($0)) }
            + book.liveWindows.map { window in node(window, shells.first { $0.windowID == window.id }) }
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
            if let name = NativeApp.remoteNames.first(where: { NativeControl.remoteWindowID($0) == id }) {
                if let refusal = NativeApp.openServerWindow(name, asking: false) { return ControlResponse(ok: false, error: refusal) }
            } else if let live = NativeApp.book.liveWindows.first(where: { $0.id == id }) {
                NativeApp.openLiveWindow(live)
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

    func windowClose(_ target: String?) -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard let shell = NativeApp.shells.first(where: { $0.windowID == id }) else { return ControlResponse(ok: false, error: "window is not open") }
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

    func setWindowTint(_ target: String?, update: ControlTintUpdate) async -> ControlResponse {
        switch NativeApp.resolveWindow(target) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let id): return await NativeApp.setWindowTint(id, update.resolved(over: NativeApp.tint(id)))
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
