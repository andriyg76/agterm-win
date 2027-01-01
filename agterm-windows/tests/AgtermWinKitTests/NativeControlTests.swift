import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
private func scratchStore(recent: RecentClosedStore? = nil) -> AppStore {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("native-control-\(UUID().uuidString)")
    let store = AppStore(persistence: PersistenceStore(directory: directory, fileName: "window.json"), recentClosedStore: recent,
                         paneFinalizer: nil)
    store.ensureRoot()
    return store
}

/// PaneSurface is a started pane carrying the token its shell's `AGTERM_PANE_ID` names.
private final class PaneSurface: TerminalSurface {
    let paneToken: String
    let isRealized = true
    init(_ pane: UUID) { paneToken = pane.uuidString }
    func teardown() {}
    func promoteToPrimaryPane() {}
}

@MainActor
private final class FakeHost: NativeControlHost {
    let localStore: AppStore
    let events = NativeEvents()
    let configDirectory = scratchConfigDirectory()
    lazy var hooks = NativeHooks(launcher: RecordingLauncher(), configDirectory: { [configDirectory] in configDirectory })
    var localSessions: [NativeControl.Local] = []
    var selectedSession: UUID?
    var serverWorkspaces: [ControlWorkspaceNode] = []
    var typed: [(String, UUID)] = []
    var renamed: [(UUID, String)] = []
    var closed: [UUID] = []
    var closedUndoable: [Bool] = []
    let recentItems = RecentClosedStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("native-recent-\(UUID().uuidString)"))
    var localRecent: LocalRecent { LocalRecent(store: localStore, items: recentItems) }
    var notified: [UUID] = []
    var fontPoints: Float = 11
    var progressBarsOn = true
    var screens: [UUID: (lines: [String], rows: Int)] = [:]

    init() {
        localStore = scratchStore(recent: recentItems)
    }

    func add(_ name: String, command: String = "cmd.exe", in workspace: UUID? = nil, remoteHost: String? = nil) -> UUID {
        let session = localStore.addSession(toWorkspace: workspace ?? localStore.rootWorkspace!.id, cwd: "", command: command, select: false,
                                            remoteHost: remoteHost)!
        localSessions.append(NativeControl.Local(id: session.id, name: name, commandLine: command, exited: false, attention: false))
        return session.id
    }

    func isServerSession(_ id: UUID) -> Bool { serverWorkspaces.flatMap(\.sessions).contains { $0.id == id.uuidString } }

    var serverConnected = false
    private var serverOverlays: [UUID: NativeOverlay] = [:]
    private var serverOverlayExitCodes: [UUID: Int] = [:]

    func isConnectedServerSession(_ id: UUID) -> Bool { serverConnected && isServerSession(id) }

    func serverOverlayState(for id: UUID) -> (overlay: NativeOverlay?, exitCode: Int?)? {
        guard isServerSession(id) else { return nil }
        return (serverOverlays[id], serverOverlayExitCodes[id])
    }

    func serverPageOverlay(for id: UUID) -> (page: HtmlOverlay, hidden: Bool)? { nil }

    var defaultCommand: String? = "powershell.exe"
    var newSession: NativeStructure.NewSession? {
        let profiles = defaultCommand.map { [LaunchProfile(name: "Windows PowerShell", commandLine: $0),
                                             LaunchProfile(name: "Command Prompt", commandLine: "cmd.exe")] } ?? []
        return NativeStructure.NewSession(cwd: #"C:\home"#, profiles: profiles, defaultProfile: profiles.first) { _, _ in nil }
    }

    var restoreMode = RestoreMode.none
    var zmxClient: ZmxClient?
    /// foregrounds are what a capture reads from each session's left pane.
    var foregrounds: [UUID: [String]] = [:]
    var zmxContext: NativeZmx.Context {
        var context = NativeZmx.Context(store: localStore, client: zmxClient, decision: RestoreMode.live.launchDecision(liveUnavailableReason: nil),
                                        configured: restoreMode, setConfigured: { [unowned self] in restoreMode = $0; return true },
                                        capture: { [unowned self] in
                                            for (id, argv) in foregrounds { localStore.session(withID: id)?.foregroundCommand = argv }
                                            return foregrounds.count
                                        })
        context.windows = { [unowned self] in [RemoteWindowProjection(id: LocalWindow.id.uuidString, name: "window 1", tree: NativeControl.tree(self))] }
        return context
    }

    var remotes: [UUID: AppStore] = [:]
    func remoteStore(_ window: UUID) -> AppStore? { remotes[window] }
    var mirrors: [UUID: RemoteCatalogMirror] = [:]
    func remoteMirror(_ window: UUID) -> RemoteCatalogMirror? { mirrors[window] }
    var reconnectedWindows: [UUID] = []
    func reconnectRemoteWindow(_ window: UUID) -> String? {
        reconnectedWindows.append(window)
        return nil
    }
    var sessionReconnectRefusal: String?
    func reconnectSession(_ id: UUID) -> String? { sessionReconnectRefusal }
    var ranActions: [NativeMenu.Command] = []
    func runAction(_ command: NativeMenu.Command, named name: String) -> String? { ranActions.append(command); return nil }

    var structureChanges = 0
    func structureChanged(_ store: AppStore, selectionMoved: Bool) {
        structureChanges += 1
        guard store === localStore else { return }
        let sessions = store.workspaces.flatMap(\.sessions)
        localSessions.removeAll { local in !sessions.contains { $0.id == local.id } }
        for session in sessions where !localSessions.contains(where: { $0.id == session.id }) {
            localSessions.append(NativeControl.Local(id: session.id, name: session.customName ?? "Windows PowerShell",
                                                     commandLine: session.initialCommand ?? "", exited: false, attention: false))
        }
        if selectionMoved { selectedSession = store.selectedSessionID }
    }

    var performed: [(RemoteOperation, UUID)] = []
    func performRemote(_ operation: RemoteOperation, window: UUID, select: Bool) async -> ControlResponse {
        performed.append((operation, window))
        return ControlResponse(ok: true, result: ControlResult(id: "S1"))
    }

    var navigationOrder: [UUID] { localSessions.map(\.id) }
    var shownSessionIDs: Set<UUID> = []
    var navigationHistory = NavigationHistory()
    var statuses: [UUID: AgentStatus] = [:]
    func agentStatus(of id: UUID) -> AgentStatus? { statuses[id] }

    var reopenedAttached: [UUID] = []
    /// originKinds is each attached row's origin frame kinds; a row missing from it has no stream up.
    var originKinds: [UUID: Set<String>] = [:]
    func attachedOriginSupports(_ id: UUID, kind: String) -> Bool? { originKinds[id].map { $0.contains(kind) } }
    var ledRestarts: [(UUID, UUID)] = []
    func leadRestartedPane(_ identity: UUID, session id: UUID) { ledRestarts.append((identity, id)) }
    var followHolds: [String] = []
    func holdCompanionFollow(_ host: String) { followHolds.append("hold \(host)") }
    func releaseCompanionFollow(_ host: String) { followHolds.append("release \(host)") }
    func reopenAttached(_ id: UUID) async -> ControlResponse {
        reopenedAttached.append(id)
        recentItems.remove(id)
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
    }

    func closeSession(_ id: UUID, undoable: Bool) async -> ControlResponse {
        closed.append(id)
        closedUndoable.append(undoable)
        return ControlResponse(ok: true)
    }

    func closeSessions(_ ids: [UUID], undoable: Bool) async -> ControlResponse {
        closed += ids
        closedUndoable += ids.map { _ in undoable }
        return ControlResponse(ok: true, result: ControlResult(affected: ids.count, closed: ids.map(\.uuidString)))
    }

    func renameSession(_ id: UUID, to name: String) async -> ControlResponse {
        renamed.append((id, name))
        return ControlResponse(ok: true)
    }

    func restartSession(_ id: UUID, pane: ZmxPaneRole, command: String?) async -> ControlResponse { ControlResponse(ok: true) }
    var revealable: Set<UUID> = []
    var revealed: [UUID] = []
    func revealSession(_ id: UUID) -> Bool {
        guard revealable.contains(id) else { return false }
        revealed.append(id)
        return true
    }
    var unrevealedSelections: [UUID] = []
    func selectSession(_ id: UUID, reveals: Bool) {
        selectedSession = id
        if !reveals { unrevealedSelections.append(id) }
    }

    var typedPanes: [NativePane?] = []
    func type(_ text: String, into id: UUID, pane: NativePane?) -> Bool {
        typed.append((text, id))
        typedPanes.append(pane)
        return true
    }

    func screen(of id: UUID, pane: NativePane?) -> (lines: [String], rows: Int)? { screens[id] }
    var selections: [UUID: String] = [:]
    var selectedAll: [UUID] = []
    var pasted: [(id: UUID, pane: NativePane?, text: String?)] = []
    var searchState: NativeControl.SearchState? = NativeControl.SearchState(total: nil, selected: nil)
    var searches: [(text: String?, step: NativeControl.SearchStep?)] = []
    var searchClosed = 0
    var cursorColumns: [String: Int] = [:]
    var quickCursorColumn: Int?
    func selection(of id: UUID) -> String? { screens[id] == nil ? nil : selections[id] ?? "" }
    func selectAll(_ id: UUID) -> Bool {
        guard screens[id] != nil else { return false }
        selectedAll.append(id)
        return true
    }
    var pasteRefusal: String?
    func paste(into id: UUID, pane: NativePane?) async -> NativeControl.PasteOutcome {
        guard screens[id] != nil, pane == nil || pane == .primary else { return .noPane }
        if let pasteRefusal { return .refused(pasteRefusal) }
        pasted.append((id, pane, nil))
        return .pasted
    }
    func pasteText(_ text: String, into id: UUID, pane: NativePane?) -> Bool {
        guard screens[id] != nil, pane == nil || pane == .primary else { return false }
        pasted.append((id, pane, text))
        return true
    }
    func search(_ id: UUID, text: String?, step: NativeControl.SearchStep?) -> NativeControl.SearchState? {
        searches.append((text, step))
        return screens[id] == nil ? nil : searchState
    }
    func closeSearch() { searchClosed += 1 }
    func cursorColumn(_ target: TerminalZoomTarget) -> Int? { cursorColumns[target.controlID] }
    var bannersOff = false
    func notify(_ id: UUID, title: String, body: String) -> String? {
        notified.append(id)
        return bannersOff ? ControlNotify.bannersOffNote : nil
    }
    // as the app does: the store session keeps the state, and the local row reports it
    func setStatus(_ id: UUID, _ update: ControlSessionStatusUpdate) -> Bool {
        let indicator = AgentIndicator(status: update.status, blink: update.blink ?? false, autoReset: update.autoReset ?? false,
                                       color: update.color, shape: update.shape, statusPane: update.pane)
        guard localStore.applyControlStatus(indicator, forSession: id, ifIdle: update.ifIdle) != .skipped else { return false }
        syncLocal(id)
        return true
    }
    func setContext(_ id: UUID, _ context: String?) {
        localStore.setContext(context, forSession: id)
        syncLocal(id)
    }
    func setInfo(_ id: UUID, _ info: SessionInfo?) {
        localStore.setInfo(info, forSession: id)
        syncLocal(id)
    }
    var seen: [UUID] = []
    func markSeen(_ id: UUID) { seen.append(id) }
    func setFontPoints(_ points: Float) { fontPoints = points }
    var keymap = WindowsKeymap(text: "map ctrl+alt+t new_session").control
    var reloads = 0

    func reloadKeymap() -> Int {
        reloads += 1
        return 2
    }

    var customCommands: [CustomCommand] = []
    var started: [(name: String, session: UUID)] = []
    var startedPanes: [NativePane?] = []
    var commandRefusal: String?
    func customCommand(named name: String) -> CustomCommand? { customCommands.first { $0.name == name } }
    func startCustomCommand(_ command: CustomCommand, session id: UUID, pane: NativePane?) -> String? {
        if commandRefusal == nil { started.append((command.name, id)); startedPanes.append(pane) }
        return commandRefusal
    }

    var configReloads = 0
    var linkOpenMode = LinkOpenMode.browser
    var webPagesShared = false
    var leadRefusal: String?
    var leads: [(UUID, StatusPane)] = []
    var coveredPanes: Set<UUID> = []
    func takeLead(_ id: UUID, pane: StatusPane) -> String? {
        if leadRefusal == nil { leads.append((id, pane)) }
        return leadRefusal
    }
    func leadCovered(_ id: UUID, pane: StatusPane?) -> Bool { coveredPanes.contains(id) }
    var browserClearing = false
    var clearRefusal: String?
    var clears = 0
    func clearBrowser() async -> String? {
        clears += 1
        return clearRefusal
    }
    func setLinkOpenMode(_ mode: LinkOpenMode) { linkOpenMode = mode }
    func setWebPagesShared(_ shared: Bool) { webPagesShared = shared }
    var serverUpdates = ServerUpdatePolicy.ask
    func setServerUpdates(_ policy: ServerUpdatePolicy) { serverUpdates = policy }
    var sidebarDensity = SidebarDensity.standard
    func setSidebarDensity(_ density: SidebarDensity) { sidebarDensity = density }
    var dialogStyle = DialogStyle.classic
    func setDialogStyle(_ style: DialogStyle) { dialogStyle = style }
    var appIcon = AppIconColor.indigo
    func setAppIcon(_ color: AppIconColor) { appIcon = color }
    var language: String?
    func setLanguage(_ tag: String?) { language = tag }
    var localeManifest = LocaleManifest(locales: [
        .init(tag: "en", parent: nil, endonym: "English", tier: .base, file: "en.json"),
        .init(tag: "en-GB", parent: "en", endonym: "English (UK)", tier: .regional, file: "en-GB.json", overlay: true),
    ])
    var activeLocale = "en"
    var updateStatus: ControlUpdateStatus?
    var updateReply = ControlResponse(ok: false, error: UpdateCheck.noFeed)
    func checkForUpdates() async -> ControlResponse { updateReply }

    func reloadGhosttyConfig() -> Int {
        configReloads += 1
        return 3
    }

    var appearance = Appearance()
    var themeCatalog = ThemeCatalog(names: ["Dracula", "Nord"])
    var systemIsDark = false
    func setAppearance(_ appearance: Appearance) { self.appearance = appearance }

    var remoteServers = [NativeControl.RemoteServer(name: "Ubuntu", started: false, state: nil)]
    /// otherRemotes are remotes a server window's remoteServers leave out.
    var otherRemotes: [String] = []
    var remoteNames: [String] { remoteServers.map(\.name) + otherRemotes }
    var startRefusal: String?
    var startTimeouts: [Double?] = []
    func startRemoteServer(_ name: String, timeout: Double?) -> String? {
        startTimeouts.append(timeout)
        guard startRefusal == nil else { return startRefusal }
        remoteServers = remoteServers.map { $0.name == name ? NativeControl.RemoteServer(name: name, started: true, state: .connected) : $0 }
        return nil
    }
    func newOriginSession(_ name: String, _ create: RemoteSessionCreate, origin: ControlWindowNode) async -> ControlResponse {
        created.append((name, create))
        return ControlResponse(ok: true, result: ControlResult(id: origin.id))
    }
    var originAnswer: Result<ControlWindowNode?, NativeControl.Refusal> = .success(nil)
    func remoteOrigin(_ name: String, requested: String?, timeout: Double?) async -> Result<ControlWindowNode?, NativeControl.Refusal> { originAnswer }
    func startOriginWindow(_ key: String, originName: String) -> String? {
        remoteServers.append(NativeControl.RemoteServer(name: key, started: true, state: .connecting, label: originName))
        return nil
    }
    var created: [(name: String, create: RemoteSessionCreate)] = []
    func newRemoteSession(_ name: String, _ create: RemoteSessionCreate) async -> ControlResponse {
        created.append((name, create))
        return ControlResponse(ok: true, result: ControlResult(id: "S1"))
    }
    var treesRead: [String] = []
    func remoteTree(_ name: String) async -> ControlResponse {
        treesRead.append(name)
        return ControlResponse(ok: false, error: "no tree for \(name)")
    }
    var attaches: [(name: String, session: String, group: Bool, workspace: ControlAttachWorkspace?)] = []
    func attachRemote(_ name: String, session: String, group: Bool, workspace: ControlAttachWorkspace?) async -> ControlResponse {
        attaches.append((name, session, group, workspace))
        return ControlResponse(ok: true, result: ControlResult(id: "A1"))
    }
    var forwarded: [[String]] = []
    var forwardedAttaching: [Bool] = []
    var attachedReply = ControlResponse(ok: true)
    func runAttached(_ action: AttachedForward, origin: AttachedOrigin, attaching: Bool) async -> AttachedOutcome {
        forwarded.append(action.words)
        forwardedAttaching.append(attaching)
        followHolds.append("run")
        return .done(attachedReply)
    }

    var opened: [NativeOverlay.Open] = []
    var overlayScreens: [UUID: (lines: [String], rows: Int)] = [:]
    var overlaySelections: [UUID: String] = [:]
    var pageNavigations: [(UUID, HtmlNavigation)] = []
    var pageNavigationRefusal: String?
    var pageReloads: [(UUID, Bool)] = []

    private func syncLocal(_ id: UUID) {
        guard let index = localSessions.firstIndex(where: { $0.id == id }), let session = localStore.session(withID: id) else { return }
        localSessions[index].indicator = session.agentIndicator
        localSessions[index].statusChangedAt = session.statusChangedAt
        localSessions[index].activePanes = StatusPane.allCases.filter { session.paneActivity[$0] != nil }.map(\.rawValue)
        localSessions[index].context = session.context
        localSessions[index].info = session.info
    }

    var openedPages: [(UUID, HtmlOverlay)] = []

    func openPageOverlay(_ id: UUID, _ overlay: HtmlOverlay, sizePercent: Int?) {
        openedPages.append((id, overlay))
        _ = localStore.openHtmlOverlay(id, pane: nil, overlay: overlay, sizePercent: sizePercent)
    }

    /// handedOverlay is what `openRemoteOverlay` answers, as a Mac leading the session's pane would take it.
    var handedOverlay: ControlResponse?
    var handed: [NativeOverlay.Open] = []

    var handedPages: [HtmlOverlay] = []

    func openRemotePage(_ id: UUID, _ overlay: HtmlOverlay, sizePercent: Int?, color: String?, follow: Bool) -> ControlResponse? {
        guard let handedOverlay else { return nil }
        handedPages.append(overlay)
        return handedOverlay
    }

    func openRemoteOverlay(_ id: UUID, _ open: NativeOverlay.Open) -> ControlResponse? {
        guard let handedOverlay else { return nil }
        handed.append(open)
        return handedOverlay
    }

    func openOverlay(_ id: UUID, _ open: NativeOverlay.Open) {
        opened.append(open)
        if isServerSession(id) {
            serverOverlays[id] = NativeOverlay(sizePercent: open.sizePercent, wait: open.wait)
            serverOverlayExitCodes.removeValue(forKey: id)
            return
        }
        localStore.openOverlay(id, command: open.command, cwd: open.cwd, wait: open.wait, sizePercent: open.sizePercent)
    }

    var textSteps: [TextPageStep] = []
    var textChanges: [UUID] = []

    func textPageStore(_ id: UUID) -> AppStore? { localStore.session(withID: id) == nil ? nil : localStore }
    func textPageStep(_ id: UUID, forward: Bool, changes: Bool) async -> TextPageStep? { textSteps.isEmpty ? nil : textSteps.removeFirst() }
    func textPageGo(_ id: UUID, file: String) async -> TextPageStep? { textSteps.isEmpty ? nil : textSteps.removeFirst() }
    func textPageHideSearch(_ id: UUID) {}
    var pageZoom: Double { 1 }
    func textPageChanged(_ id: UUID) { textChanges.append(id) }

    func closeOverlay(_ id: UUID) {
        if isServerSession(id) {
            serverOverlays.removeValue(forKey: id)
            serverOverlayExitCodes.removeValue(forKey: id)
        } else { localStore.closeOverlay(id) }
    }

    func resizeOverlay(_ id: UUID, sizePercent: Int?) {
        if var overlay = serverOverlays[id] { overlay.sizePercent = sizePercent; serverOverlays[id] = overlay }
        else { localStore.resizeOverlay(id, sizePercent: sizePercent) }
    }

    func setOverlayHidden(_ id: UUID, _ hidden: Bool) {
        if var overlay = serverOverlays[id] { overlay.hidden = hidden; serverOverlays[id] = overlay }
        else { localStore.setOverlaysHidden(id, pane: nil, hidden: hidden) }
    }
    func navigatePage(_ id: UUID, _ navigation: HtmlNavigation) -> String? {
        pageNavigations.append((id, navigation))
        return pageNavigationRefusal
    }
    func reloadPage(_ id: UUID, current: Bool) -> String? {
        pageReloads.append((id, current))
        return nil
    }
    var pageReads: [(UUID, Bool)] = []
    var pageReadOutcome: OverlayPageRead.Outcome? = .failed
    func insertText(_: InsertTarget, text _: String) async -> ControlResponse { ControlResponse(ok: false, error: InsertRefusal.notKey) }

    func readPage(_ id: UUID, visibleText: Bool) async -> OverlayPageRead.Outcome? {
        pageReads.append((id, visibleText))
        return pageReadOutcome
    }
    func overlayScreen(of id: UUID) -> (lines: [String], rows: Int)? { overlayScreens[id] }
    func overlaySelection(of id: UUID) -> String? { overlaySelections[id] }

    /// exitOverlay is the overlay's program ending without `--wait`, which closes it.
    func panesChanged(_ id: UUID) {}
    func closeSplit(_ id: UUID) { localStore.closeSplit(id) }
    func closePrimaryPane(_ id: UUID) { primaryCloses.append(id) }
    func inputRefusal(of id: UUID, pane: NativePane?) -> String? { nil }
    var hostlessSessionIDs: [UUID] = []
    var swaps = 0
    var primaryCloses: [UUID] = []
    func swapPanes(_ id: UUID) { swaps += 1 }
    var scratchCommands: [String?] = []
    func setScratch(_ id: UUID, shown: Bool, command: String?) {
        scratchCommands.append(command)
        if shown != localStore.session(withID: id)?.scratchActive { localStore.toggleScratch(id) }
    }
    var quickShown = false
    var quickShows = 0
    func setQuick(shown: Bool) {
        if shown { quickShows += 1 }
        quickShown = shown
    }
    var quickTyped: [String] = []
    func typeQuick(_ text: String) -> Bool {
        guard quickShown else { return false }
        quickTyped.append(text)
        return true
    }
    var quickScreen: (lines: [String], rows: Int)?
    var dashboard: NativeControl.Dashboard?
    var recentSessions: [UUID] = []
    func openDashboard(_ members: [DashboardMember], fontMode: DashboardFontMode) {
        dashboard = .init(members: members, highlighted: members.first, fontMode: fontMode,
                          fontSize: fontMode.appliedFontSize(memberCount: members.count, base: Double(fontPoints)))
    }
    func closeDashboard() { dashboard = nil }
    let zoom = TerminalZoomController()
    var zoomChanges = 0
    func zoomChanged() { zoomChanges += 1 }
    var activeZoomTarget: TerminalZoomTarget? {
        guard let id = selectedSession, let session = localStore.session(withID: id) else { return nil }
        return TerminalZoomSurface.allCases.first { $0.isActive(in: session) }.map { .session(id, $0) }
    }
    func zoomAvailable(_ target: TerminalZoomTarget) -> Bool { TerminalZoomController.isTargetValid(target, in: localStore) }

    var sidebarVisible = true
    func setSidebarVisible(_ visible: Bool) { sidebarVisible = visible }
    var fullscreen = false
    func setFullscreen(_ on: Bool) { fullscreen = on }
    var sidebarWidthPoints: Double = AppStore.sidebarWidthDefault
    func setSidebarWidth(points: Double) { sidebarWidthPoints = AppStore.clampSidebarWidth(points) }
    var flaggedLayout = FlaggedViewLayout.flat
    func setFlaggedLayout(_ layout: FlaggedViewLayout) { flaggedLayout = layout }

    func exitOverlay(_ id: UUID, code: Int) {
        localStore.recordOverlayExit(id, code: code)
        localStore.closeOverlay(id)
    }

    func exitServerOverlay(_ id: UUID, code: Int) {
        serverOverlays.removeValue(forKey: id)
        serverOverlayExitCodes[id] = code
    }

    let pickController = PickController()
    var interactionChanges: [Bool] = []
    func interactionSession(_ id: UUID) -> Session? { localStore.session(withID: id) }
    func guiTargetShown(_ id: UUID) -> Bool { selectedSession == id && dashboard == nil }
    func interactionsChanged(follow: Bool) {
        SessionPickBook.shared.drain(pickController)
        interactionChanges.append(follow)
    }

    var hudChanges: [(id: UUID, rearm: Bool)] = []
    func hudStore(_ id: UUID) -> AppStore? { localStore.session(withID: id) != nil ? localStore : nil }
    func hudChanged(_ id: UUID, rearm: Bool) { hudChanges.append((id, rearm)) }
    var scratches: Set<UUID> = []
    var backgroundChanges: [UUID] = []
    func hasScratch(_ id: UUID) -> Bool { scratches.contains(id) }
    func backgroundChanged(_ id: UUID) { backgroundChanges.append(id) }
    lazy var reviews = HostReviews(registry: ReviewRegistry()) { [:] }
    func reviewChanged(_ id: UUID?, opened: Bool) {}
    var remoteReviews: Set<UUID> { [] }
    var reviewStore: AppStore { localStore }
    func runRemoteReview(_ request: ControlRequest, id: UUID) async -> ControlResponse { ControlResponse(ok: false) }
}

@MainActor
struct NativeControlTests {
    private func handle(_ request: ControlRequest, _ host: FakeHost) async -> ControlResponse {
        await NativeControl.handle(request, host: host, version: "1.2.3")
    }

    @Test func actionRunReachesOnlyTheActionsOwnCommand() async {
        let host = FakeHost()
        #expect(await handle(ControlRequest(cmd: .actionRun, args: ControlArgs(name: "focus_right_pane")), host).ok)
        #expect(await handle(ControlRequest(cmd: .actionRun, args: ControlArgs(name: "select_theme")), host).error
            == "agterm for Windows has no select_theme")
        #expect(await handle(ControlRequest(cmd: .actionRun, target: "active", args: ControlArgs(name: "focus_left_pane")), host).ok == false)
        #expect(host.ranActions == [.focusRightPane])
    }

    @Test func eventsReadIsServedFromTheHostsRing() async {
        let host = FakeHost()
        host.events.launched()
        let anchor = try! #require(await handle(ControlRequest(cmd: .eventsRead), host).result?.events)
        #expect(anchor.next == 1 && anchor.items.isEmpty)
        let page = await handle(ControlRequest(cmd: .eventsRead, args: ControlArgs(after: "0", run: anchor.run.uuidString)), host)
        #expect(page.result?.events?.items.map(\.kind) == [.appLaunched])
        #expect(await handle(ControlRequest(cmd: .eventsRead, args: ControlArgs(after: "0")), host).error
            == "events.read requires --run and --after together")
    }

    @Test func hooksReloadAndListAnswerFromTheAppsFileAndRefuseATarget() async throws {
        let host = FakeHost()
        try FileManager.default.createDirectory(at: host.configDirectory, withIntermediateDirectories: true)
        try Data("on status echo a\nnonsense\n".utf8).write(to: ConfigPaths.hooksPath(configDirectory: host.configDirectory))
        #expect(await handle(ControlRequest(cmd: .hooksReload), host).result?.count == 1)
        let list = try #require(await handle(ControlRequest(cmd: .hooksList), host).result?.hooks)
        #expect(list.hooks.map(\.command) == ["echo a"] && list.diagnostics.map(\.line) == [2])
        #expect(await handle(ControlRequest(cmd: .hooksList, target: "x"), host).error == "hooks.list takes no target or --window")
    }

    @Test func windowListReportsEveryRemoteAsARemoteWindow() async {
        let host = FakeHost()
        let before = await handle(ControlRequest(cmd: .windowList), host).result?.windows?.first { $0.remote != nil }
        #expect(before?.id == NativeControl.remoteWindowID("Ubuntu").uuidString && before?.open == false)
        #expect(before?.remote?.host == "Ubuntu" && before?.remote?.state == nil)
        let opened = await handle(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: "Ubuntu")), host)
        #expect(opened.result?.id == before?.id)
        let after = await handle(ControlRequest(cmd: .windowList), host).result?.windows?.first { $0.remote != nil }
        #expect(after?.open == true && after?.remote?.state == "connected")
    }

    @Test func windowRemoteOpenPassesItsTimeoutAndRefusesOneOutOfRange() async {
        let host = FakeHost()
        var args = ControlArgs(host: "Ubuntu")
        args.timeout = 20
        #expect(await handle(ControlRequest(cmd: .windowRemoteOpen, args: args), host).ok)
        args.timeout = 0
        let refused = await handle(ControlRequest(cmd: .windowRemoteOpen, args: args), host)
        #expect(!refused.ok && refused.error?.contains("timeout") == true)
        #expect(await handle(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: "Ubuntu")), host).ok)
        #expect(host.startTimeouts == [20, nil])
    }

    @Test func windowListReportsARemotesTunnel() async {
        let host = FakeHost()
        let stopped = ControlRemoteForward(pairs: ["8080:3000"], running: false, reason: "bind: Address already in use")
        host.remoteServers = [NativeControl.RemoteServer(name: "work", started: true, state: .connected, forward: stopped)]
        let remote = await handle(ControlRequest(cmd: .windowList), host).result?.windows?.first { $0.remote != nil }?.remote
        #expect(remote?.forward == stopped && remote?.forward?.state == "stopped")
    }

    @Test func aRemoteWindowTakesAnSshDestinationRefusesAnOptionAndPassesAStartRefusalOn() async {
        let host = FakeHost()
        let open = { (destination: String) in await self.handle(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: destination)), host) }
        #expect(await open("agterm@buildbox").ok)
        #expect(await open("-oProxyCommand=calc").error
                == "window.remote.open: -oProxyCommand=calc is neither defined in remotes.conf nor an ssh destination")
        host.startRefusal = "asking"
        #expect(await open("Ubuntu").error == "asking")
    }

    @Test func zmxAttachReachesTheHostWithTheCoreValidation() async {
        let host = FakeHost()
        let group = await handle(ControlRequest(cmd: .zmxAttachGroup, target: " R1 ", args: ControlArgs(host: "box")), host)
        #expect(group.result?.id == "A1")
        #expect(host.attaches.count == 1 && host.attaches[0].name == "box" && host.attaches[0].session == "R1" && host.attaches[0].group)
        let missing = await handle(ControlRequest(cmd: .zmxAttach, args: ControlArgs(host: "box")), host)
        #expect(missing.error == "zmx.attach requires a remote session" && host.attaches.count == 1)
        var named = ControlArgs(host: "box")
        named.workspaceName = "ops"
        named.createWorkspace = true
        _ = await handle(ControlRequest(cmd: .zmxAttach, target: "R2", args: named), host)
        #expect(host.attaches.last?.workspace == .name("ops", create: true) && host.attaches.last?.group == false)
    }

    @Test func anAttachedRowReportsItsHostInTheTree() async throws {
        let host = FakeHost()
        let id = host.add("attached", remoteHost: "box")
        host.localStore.bindRemote(RemoteBinding(remoteSessionID: "R1", daemonsByLocalPane: [:], presentationVersion: nil), forSession: id)
        host.localStore.setRemoteConnection(.connected, forSession: id)
        let tree = try #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        let node = tree.workspaces.flatMap(\.sessions).first { $0.id == id.uuidString }
        #expect(node?.remoteHost == "box" && node?.presentation?.state == "connected")
    }

    @Test func theTreeKeepsTheSidebarsMarkedSessions() async throws {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        _ = host.localStore.selectSession(a)
        host.localStore.setSidebarSelection([a, b])
        let tree = try #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        #expect(tree.sidebarSelection == [a.uuidString, b.uuidString])
    }

    @Test func inputToARowWhoseHostDoesNotAnswerIsRefusedAsNotConnected() async {
        let host = FakeHost()
        let row = UUID()
        host.hostlessSessionIDs = [row]
        for request in [ControlRequest(cmd: .sessionType, target: row.uuidString, args: ControlArgs(text: "x")),
                        ControlRequest(cmd: .sessionPasteText, target: String(row.uuidString.prefix(8)), args: ControlArgs(text: "x"))] {
            #expect(await handle(request, host).error == "pane is not connected; it is waiting for its host to answer")
        }
        #expect(await handle(ControlRequest(cmd: .sessionType, target: UUID().uuidString, args: ControlArgs(text: "x")), host)
            .error?.hasPrefix("no such session") == true)
    }

    @Test func anAttachedRowsSplitRunsOnItsOriginAndALocalRowsStaysHere() async {
        let host = FakeHost()
        let attached = host.add("attached", remoteHost: "box")
        let origin = RemoteBinding.Origin(host: "box", endpoint: ControlZmxEndpoint(executable: "zmx", socketDirectory: "/run/zmx"), sessionName: "attached")
        host.localStore.bindRemote(RemoteBinding(remoteSessionID: "R1", daemonsByLocalPane: [:], presentationVersion: nil, origin: origin),
                                   forSession: attached)
        let local = host.add("local")
        let split = await handle(ControlRequest(cmd: .sessionSplit, target: attached.uuidString, args: ControlArgs(mode: "on")), host)
        #expect(split.ok && split.result?.id == attached.uuidString)
        #expect(host.forwarded == [["session", "split", "visibility", "on", "--target", "R1"]])
        #expect(host.localStore.session(withID: attached)?.hasSplit == false)
        // the origin's companions do not follow in while the forwarded action runs
        #expect(host.followHolds == ["hold box", "run", "release box"])
        // a bare toggle on a row showing no split asks for one: the origin may have opened its own meanwhile
        _ = await handle(ControlRequest(cmd: .sessionSplit, target: attached.uuidString), host)
        #expect(host.forwarded.last == ["session", "split", "visibility", "on", "--target", "R1"])
        _ = await handle(ControlRequest(cmd: .sessionSplit, target: local.uuidString, args: ControlArgs(mode: "on")), host)
        #expect(host.forwarded.count == 2)
    }

    @Test func anAttachedRowsRestartRunsOnItsOriginForTheNamedPane() async throws {
        let host = FakeHost()
        let attached = host.add("attached", remoteHost: "box")
        let origin = RemoteBinding.Origin(host: "box", endpoint: ControlZmxEndpoint(executable: "zmx", socketDirectory: "/run/zmx"), sessionName: "attached")
        let local = try #require(host.localStore.session(withID: attached)?.paneIdentity)
        let left = UUID()
        host.localStore.bindRemote(RemoteBinding(remoteSessionID: "R1", daemonsByLocalPane: [local: ZmxSupport.daemonName(for: left)],
                                                 presentationVersion: nil, origin: origin), forSession: attached)
        let request = ControlRequest(cmd: .sessionRestart, target: attached.uuidString, args: ControlArgs(pane: "left"))
        #expect(await handle(request, host).error == "the session on box is not connected; nothing was restarted")
        host.originKinds[attached] = ["layout"]
        #expect(await handle(request, host).error == "the agterm on box is too old to restart a pane from here")
        #expect(host.forwarded.isEmpty)
        host.originKinds[attached] = ["layout", PresentationHub.restartRespawnKind]
        var replay = ControlArgs(pane: "left")
        replay.command = "htop"
        let restarted = await handle(ControlRequest(cmd: .sessionRestart, target: attached.uuidString, args: replay), host)
        #expect(restarted.ok)
        #expect(host.forwarded == [["session", "restart", "--target", "R1", "--pane-id", left.uuidString, "--command=htop"]])
        #expect(host.forwardedAttaching == [true])
        #expect(host.ledRestarts.isEmpty)
        var receipt = ControlResult()
        receipt.restart = ControlRestartReceipt(paneID: left.uuidString, oldPid: 10, newPid: 11, replayedArgv: nil)
        host.attachedReply = ControlResponse(ok: true, result: receipt)
        let confirmed = await handle(request, host)
        #expect(confirmed.result?.restart?.paneID == local.uuidString)
        #expect(host.ledRestarts.map(\.0) == [local] && host.ledRestarts.map(\.1) == [attached])
        let tree = try #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        let node = tree.workspaces.flatMap(\.sessions).first { $0.id == attached.uuidString }
        #expect(node?.surfaces?.first { $0.kind == "left" }?.originPaneID == left.uuidString)
        var stale = ControlArgs(pane: "left")
        stale.paneID = UUID().uuidString
        let refused = await handle(ControlRequest(cmd: .sessionRestart, target: attached.uuidString, args: stale), host)
        #expect(refused.ok == false && host.forwarded.count == 2)
    }

    @Test func zmxAttachRefusesARemoteWindow() async {
        let host = FakeHost()
        var args = ControlArgs(host: "box")
        args.window = NativeControl.remoteWindowID("Ubuntu").uuidString
        let refused = await handle(ControlRequest(cmd: .zmxAttach, target: "R1", args: args), host)
        #expect(refused.error?.contains("attaches into a local window") == true && host.attaches.isEmpty)
    }

    @Test func zmxTreeWithAHostReadsThatRemote() async {
        let host = FakeHost()
        let tree = await handle(ControlRequest(cmd: .zmxTree, args: ControlArgs(host: "box")), host)
        #expect(tree.error == "no tree for box" && host.treesRead == ["box"])
    }

    @Test func aServerWindowOpensAnotherRemote() async {
        let host = FakeHost()
        host.otherRemotes = ["box"]
        let opened = await handle(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: "box")), host)
        #expect(opened.result?.id == NativeControl.remoteWindowID("box").uuidString)
    }

    @Test func aLiveSessionsHostOpensAWindowPerOriginWindow() async {
        let host = FakeHost()
        host.otherRemotes = ["mac"]
        let origin = UUID()
        host.originAnswer = .success(ControlWindowNode(id: origin.uuidString, name: "work", open: true, active: true))
        var args = ControlArgs(host: "mac")
        args.originWindow = String(origin.uuidString.prefix(8))
        let opened = await handle(ControlRequest(cmd: .windowRemoteOpen, args: args), host)
        let key = NativeControl.serverKey("mac", origin: origin)
        #expect(opened.result?.id == NativeControl.remoteWindowID(key).uuidString)
        #expect(NativeControl.serverParts(key) == ("mac", origin) && NativeControl.serverParts("mac#x") == ("mac#x", nil))
        let listed = await handle(ControlRequest(cmd: .windowList), host).result?.windows?.first { $0.id == opened.result?.id }
        #expect(listed?.name == "work" && listed?.remote?.host == "mac" && listed?.remote?.originWindow == origin.uuidString)
        host.originAnswer = .failure(NativeControl.Refusal(message: "mac has 2 open windows; name one with --origin-window"))
        let refused = await handle(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: "mac")), host)
        #expect(refused.error?.contains("--origin-window") == true)
    }

    @Test func aRemoteSessionNeedsAConnectedRemote() async {
        let host = FakeHost()
        let request = ControlRequest(cmd: .sessionRemoteNew, args: ControlArgs(cwd: "/tmp", host: "Ubuntu"))
        #expect(await handle(request, host).error == "no connection to Ubuntu")
        _ = host.startRemoteServer("Ubuntu", timeout: nil)
        #expect(await handle(request, host).result?.id == "S1")
        #expect(host.created.first?.name == "Ubuntu" && host.created.first?.create.cwd == "/tmp")
    }

    @Test func bareTreeIsTheLocalWindowAndAWindowTreeIsTheServers() async {
        let host = FakeHost()
        let dev = host.localStore.addWorkspace(name: "dev")
        let shell = host.add("Windows PowerShell", in: dev.id)
        _ = host.localStore.selectSession(shell)
        let tree = try! #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        let named = try! #require(tree.workspaces.first { $0.name == "dev" })
        #expect(named.sessions.map(\.name) == ["Windows PowerShell"] && named.sessions[0].active && named.active)
        #expect(named.sessions[0].restoreCommand == nil)
        let served = scratchStore()
        served.ensureRoot()
        _ = served.addWorkspace(name: "srv")
        let remote = NativeControl.remoteWindowID("Ubuntu")
        #expect(await handle(ControlRequest(cmd: .tree, args: ControlArgs(window: remote.uuidString)), host).error == "remote window is not connected")
        host.remotes[remote] = served
        let server = try! #require(await handle(ControlRequest(cmd: .tree, args: ControlArgs(window: remote.uuidString)), host).result?.tree)
        #expect(server.workspaces.contains { $0.name == "srv" } && !tree.workspaces.contains { $0.name == "srv" })
    }

    @Test func sidebarExpandOpensEveryWorkspaceAndCollapseKeepsTheCurrentOneOpen() async {
        let host = FakeHost()
        let dev = host.localStore.addWorkspace(name: "dev", collapsed: true)
        let ops = host.localStore.addWorkspace(name: "ops", collapsed: true)
        _ = host.localStore.selectSession(host.add("shell", in: dev.id))
        let folds = { [dev.id, ops.id].map { id in host.localStore.workspaces.first { $0.id == id }?.isExpanded } }
        #expect(await handle(ControlRequest(cmd: .sidebarExpand), host).ok)
        let opened = folds()
        #expect(opened == [true, true])
        #expect(await handle(ControlRequest(cmd: .sidebarCollapse), host).ok)
        let collapsed = folds()
        #expect(collapsed == [true, false])
        host.localStore.setSidebarMode(.flagged)
        #expect(await handle(ControlRequest(cmd: .sidebarExpand), host).ok)
        let flagged = folds()
        #expect(flagged == [true, false])
    }

    @Test func windowFullscreenTogglesTheOneWindowAndWindowListReadsItBack() async {
        let host = FakeHost()
        let entered = await handle(ControlRequest(cmd: .windowFullscreen), host)
        #expect(entered.ok && entered.result?.id == LocalWindow.id.uuidString && host.fullscreen)
        let windows = await handle(ControlRequest(cmd: .windowList), host).result?.windows ?? []
        #expect(windows.first?.fullscreen == true)
        #expect(await handle(ControlRequest(cmd: .windowFullscreen, target: LocalWindow.id.uuidString), host).ok && !host.fullscreen)
        #expect(await handle(ControlRequest(cmd: .windowFullscreen, target: "ffffffff"), host).ok == false && !host.fullscreen)
    }

    @Test func windowListPutsTheLocalWindowFirst() async {
        let windows = await handle(ControlRequest(cmd: .windowList), FakeHost()).result?.windows ?? []
        #expect(windows.first?.id == LocalWindow.id.uuidString && windows.first?.active == true)
    }

    @Test func workspaceCommandsShapeTheLocalTree() async {
        let host = FakeHost()
        let created = await handle(ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "api")), host)
        let id = try! #require(created.result?.id)
        #expect(await handle(ControlRequest(cmd: .workspaceRename, target: id, args: ControlArgs(name: "backend")), host).ok)
        let session = host.add("a")
        var move = ControlArgs()
        move.workspace = id
        #expect(await handle(ControlRequest(cmd: .sessionMove, target: session.uuidString, args: move), host).ok)
        var flag = ControlArgs()
        flag.mode = "on"
        #expect(await handle(ControlRequest(cmd: .sessionFlag, target: session.uuidString, args: flag), host).ok)
        let tree = try! #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        let backend = try! #require(tree.workspaces.first { $0.name == "backend" })
        #expect(backend.sessions.map(\.id) == [session.uuidString] && backend.sessions[0].flagged == true)
        #expect(await handle(ControlRequest(cmd: .workspaceDelete, target: id), host).ok)
        #expect(host.localSessions.isEmpty && host.localStore.workspace(named: "backend") == nil)
    }

    @Test func tintCommandsTintTheLocalRowsAndTreeReadsThemBack() async {
        let host = FakeHost()
        let workspace = try! #require(await handle(ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "api")), host).result?.id)
        let session = host.add("a")
        var set = ControlArgs()
        set.mode = "set"
        set.tint = "teal"
        set.tintOn = ["name"]
        #expect(await handle(ControlRequest(cmd: .sessionTint, target: session.uuidString, args: set), host).ok)
        set.tint = "#AB12CD"
        set.tintOn = nil
        #expect(await handle(ControlRequest(cmd: .workspaceTint, target: workspace, args: set), host).ok)
        let tree = try! #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        let node = try! #require(tree.workspaces.flatMap(\.sessions).first { $0.id == session.uuidString })
        #expect(node.tint == "teal" && node.tintOn == ["name"])
        let api = try! #require(tree.workspaces.first { $0.id == workspace })
        #expect(api.tint == "#ab12cd" && api.tintOn == ["icon"])
        var clear = ControlArgs()
        clear.mode = "clear"
        #expect(await handle(ControlRequest(cmd: .sessionTint, target: session.uuidString, args: clear), host).ok)
        #expect(host.localStore.session(withID: session)?.tint == nil)
    }

    @Test func snoozeIsReadBackAndUnsnoozeAndSelectWakeTheSession() async throws {
        let host = FakeHost()
        let held = host.add("a"), other = host.add("b")
        let until = Date().addingTimeInterval(3600).timeIntervalSince1970.rounded()
        var snooze = ControlArgs()
        snooze.until = until
        snooze.wake = "while-blocked"
        #expect(await handle(ControlRequest(cmd: .sessionSnooze, target: held.uuidString, args: snooze), host).ok)
        func node(_ id: UUID) async throws -> ControlSessionNode {
            let tree = try #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
            return try #require(tree.workspaces.flatMap(\.sessions).first { $0.id == id.uuidString })
        }
        let snoozed = try await node(held)
        #expect(snoozed.snoozedUntil == until && snoozed.snoozeWake == "while-blocked")
        var wakeOnly = ControlArgs()
        wakeOnly.wake = "on-blocked"
        let refused = await handle(ControlRequest(cmd: .sessionSnooze, target: other.uuidString, args: wakeOnly), host)
        #expect(!refused.ok && refused.error?.contains("has no snooze of its own") == true)
        #expect(await handle(ControlRequest(cmd: .sessionUnsnooze, target: held.uuidString), host).ok)
        #expect(try await node(held).snoozedUntil == nil)
        #expect(await handle(ControlRequest(cmd: .sessionSnooze, target: other.uuidString, args: snooze), host).ok)
        #expect(await handle(ControlRequest(cmd: .sessionSelect, target: other.uuidString), host).ok)
        #expect(try await node(other).snoozedUntil == nil && host.selectedSession == other)
    }

    @Test func defaultDirRefusesARelativeOrMissingFolderAndChangesNothing() async {
        let host = FakeHost()
        let workspace = try! #require(await handle(ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "api")), host).result?.id)
        let relative = ControlRequest(cmd: .workspaceDefaultDir, target: workspace, args: ControlArgs(cwd: "src", mode: "set"))
        #expect(await handle(relative, host).error == WorkspaceDefaultDirectory.notAbsolute)
        let missing = ControlRequest(cmd: .workspaceDefaultDir, target: workspace, args: ControlArgs(cwd: #"C:\no\such\agterm-folder"#, mode: "set"))
        #expect(await handle(missing, host).error == WorkspaceDefaultDirectory.notFolder)
        #expect(host.localStore.workspaces.allSatisfy { $0.defaultDirectory == nil })
    }

    #if os(Windows)
    @Test func defaultDirStartsNewSessionsInTheWorkspaceAndTheWindow() async {
        let host = FakeHost()
        let folder = String(NSTemporaryDirectory().dropLast())
        let workspace = try! #require(await handle(ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "api")), host).result?.id)
        #expect(await handle(ControlRequest(cmd: .workspaceDefaultDir, target: workspace, args: ControlArgs(cwd: folder, mode: "set")), host).ok)
        #expect(await handle(ControlRequest(cmd: .workspaceDefaultDir, target: "root", args: ControlArgs(cwd: folder, mode: "set")), host).ok)
        let created = try! #require(await handle(ControlRequest(cmd: .sessionNew, args: ControlArgs(workspace: workspace)), host).result?.id)
        let tree = try! #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        #expect(tree.workspaces.first { $0.id == workspace }?.defaultDir == WirePath.toWire(folder))
        #expect(tree.workspaces.first { $0.root == true }?.defaultDir == WirePath.toWire(folder))
        #expect(host.localStore.session(withID: UUID(uuidString: created)!)?.initialCwd == folder)
        let explicit = try! #require(await handle(ControlRequest(cmd: .sessionNew, args: ControlArgs(cwd: #"C:\"#, workspace: workspace)), host).result?.id)
        #expect(host.localStore.session(withID: UUID(uuidString: explicit)!)?.initialCwd == #"C:\"#)
        #expect(await handle(ControlRequest(cmd: .workspaceDefaultDir, target: workspace, args: ControlArgs(mode: "clear")), host).ok)
        #expect(host.localStore.workspaces.first { $0.id.uuidString == workspace }?.defaultDirectory == nil)
    }
    #endif

    @Test func flaggedLayoutIsSetToggledAndReadBack() async {
        let host = FakeHost()
        var args = ControlArgs()
        args.mode = "plain"
        #expect(await handle(ControlRequest(cmd: .sidebarFlaggedLayout, args: args), host).result?.text == "plain")
        #expect(host.flaggedLayout == .plain)
        #expect(await handle(ControlRequest(cmd: .sidebarFlaggedLayout), host).result?.text == "tree")
        #expect(await handle(ControlRequest(cmd: .tree), host).result?.tree?.sidebarFlaggedLayout == "tree")
        args.mode = "nested"
        #expect(await handle(ControlRequest(cmd: .sidebarFlaggedLayout, args: args), host).error == "invalid flagged layout: nested")
    }

    @Test func flaggedViewListsByTheLayout() {
        let host = FakeHost()
        let store = host.localStore
        let dev = store.addWorkspace(name: "dev")
        let top = host.add("top")
        let api = host.add("api")
        store.renameSession(top, to: "top")
        store.renameSession(api, to: "api")
        _ = store.moveSession(api, toWorkspace: dev.id)
        store.setFlag(true, forSessions: store.workspaces.flatMap(\.sessions).map(\.id))
        store.setSidebarMode(.flagged)
        let titles = { SessionSidebar.items(store).map { $0.isWorkspace ? "[\($0.title)] \($0.children.map(\.title))" : $0.title } }
        store.useFlaggedLayout(.flat)
        #expect(titles().contains("api : dev"))
        store.useFlaggedLayout(.plain)
        #expect(titles().contains("api") && !titles().contains("api : dev"))
        store.useFlaggedLayout(.tree)
        #expect(titles() == ["top", "[dev] [\"api\"]"])
    }

    @Test func aCompanionNestsUnderItsSessionInTheTree() async {
        let host = FakeHost()
        let parent = host.add("a")
        let companion = await handle(ControlRequest(cmd: .sessionCompanionNew, target: parent.uuidString), host)
        let id = try! #require(companion.result?.id)
        let sessions = try! #require(await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces.flatMap(\.sessions))
        #expect(sessions.first { $0.id == id }?.parent == parent.uuidString)
        #expect(host.localSessions.count == 2)
    }

    @Test func aDuplicateFollowsItsSourceInItsFolderWithItsLaunchProgram() async {
        let host = FakeHost()
        let source = host.add("a", command: "pwsh.exe")
        _ = host.add("b")
        host.localStore.session(withID: source)?.currentCwd = "C:\\src"
        let response = await handle(ControlRequest(cmd: .sessionDuplicate, target: source.uuidString), host)
        let id = try! #require(response.result?.id.flatMap(UUID.init(uuidString:)))
        let copy = try! #require(host.localStore.session(withID: id))
        #expect(host.localStore.sessionLocation(ofSession: id)?.index == 1 && copy.parentID == nil)
        #expect(copy.initialCommand == "pwsh.exe" && copy.initialCwd == "C:\\src")
        #expect(host.localStore.selectedSessionID == id && host.localStore.session(withID: source) != nil)
    }

    @Test func aDuplicateCompanionCopiesTheSplitAndNestsUnderTheTopLevelSession() async {
        let host = FakeHost()
        let source = host.add("a", command: "pwsh.exe")
        let stored = try! #require(host.localStore.session(withID: source))
        stored.currentCwd = "C:\\src"
        host.localStore.setSplitVisibility(source, shown: true, axis: .topBottom)
        stored.splitCwd = "D:\\logs"
        let response = await handle(ControlRequest(cmd: .sessionCompanionDuplicate, target: source.uuidString), host)
        #expect(response.result?.parent == source.uuidString)
        let copy = try! #require(response.result?.id.flatMap(UUID.init(uuidString:)).flatMap(host.localStore.session(withID:)))
        #expect(copy.initialCommand == "pwsh.exe" && copy.initialCwd == "C:\\src" && copy.initialSplitCwd == "D:\\logs")
        #expect(copy.hasSplit && copy.splitAxis == .topBottom && host.localStore.selectedSessionID == copy.id)
        let again = await handle(ControlRequest(cmd: .sessionCompanionDuplicate, target: copy.id.uuidString), host)
        #expect(again.result?.parent == source.uuidString)
    }

    @Test func aServerSessionsDuplicateGoesToItsServer() async {
        let host = FakeHost()
        let served = scratchStore()
        served.ensureRoot()
        let session = try! #require(served.addSession(toWorkspace: served.rootWorkspace!.id, cwd: "/home/u", select: false))
        let remote = NativeControl.remoteWindowID("Ubuntu")
        host.remotes[remote] = served
        host.serverWorkspaces = served.controlTree(paneForeground: { _ in nil }).workspaces
        #expect(await handle(ControlRequest(cmd: .sessionDuplicate, target: session.id.uuidString), host).ok)
        #expect(await handle(ControlRequest(cmd: .sessionCompanionDuplicate, target: session.id.uuidString), host).ok)
        #expect(host.performed.map(\.1) == [remote, remote] && host.localSessions.isEmpty)
    }

    @Test func aServerWorkspacesStructureGoesToItsServer() async {
        let host = FakeHost()
        let served = scratchStore()
        served.ensureRoot()
        let srv = served.addWorkspace(name: "srv")
        let remote = NativeControl.remoteWindowID("Ubuntu")
        host.remotes[remote] = served
        #expect(await handle(ControlRequest(cmd: .workspaceRename, target: srv.id.uuidString, args: ControlArgs(name: "x")), host).ok)
        #expect(host.performed.map(\.1) == [remote] && served.workspace(named: "srv") != nil)
        #expect(await handle(ControlRequest(cmd: .sessionNew, args: ControlArgs(workspace: srv.id.uuidString)), host).ok)
        #expect(host.performed.count == 2 && host.localSessions.isEmpty)
    }
    @Test func sidebarVisibilityUsesTheSameStateAsTreeWithoutChangingItsWidth() async {
        let host = FakeHost()
        let width = host.sidebarWidthPoints
        #expect(await handle(ControlRequest(cmd: .sidebar, args: ControlArgs(mode: "hide")), host).ok)
        let hidden = await handle(ControlRequest(cmd: .tree), host)
        #expect(hidden.result?.tree?.sidebarVisible == false)
        #expect(hidden.result?.tree?.sidebarWidth == width)
        #expect(await handle(ControlRequest(cmd: .sidebar), host).ok)
        let visible = await handle(ControlRequest(cmd: .tree), host)
        #expect(visible.result?.tree?.sidebarVisible == true)
        #expect(!(await handle(ControlRequest(cmd: .sidebar, args: ControlArgs(mode: "invalid")), host)).ok)
        #expect(host.sidebarVisible)
    }

    @Test func sidebarWidthSetsAndEchoesOnTree() async {
        let host = FakeHost()
        let set = await handle(ControlRequest(cmd: .sidebarWidth, args: ControlArgs(sidebarWidth: 271.3)), host)
        #expect(set.ok == true)
        #expect(set.result?.sidebarWidth == 271.3)
        let tree = await handle(ControlRequest(cmd: .tree), host)
        #expect(tree.result?.tree?.sidebarWidth == 271.3)
    }

    @Test func typeGoesToTheSelectedSessionWithoutATarget() async {
        let host = FakeHost()
        _ = host.add("a")
        let b = host.add("b")
        host.selectedSession = b
        let response = await handle(ControlRequest(cmd: .sessionType, args: ControlArgs(text: "dir\n")), host)
        #expect(response.ok && host.typed.map(\.1) == [b] && host.typed.map(\.0) == ["dir\n"])
    }

    @Test func selectWithNoRevealSelectsWithoutScrollingTheSidebar() async {
        let host = FakeHost()
        let a = host.add("a")
        let b = host.add("b")
        #expect(await handle(ControlRequest(cmd: .sessionSelect, target: a.uuidString), host).ok)
        #expect(host.selectedSession == a && host.unrevealedSelections.isEmpty)
        let quiet = await handle(ControlRequest(cmd: .sessionSelect, target: b.uuidString, args: ControlArgs(noReveal: true)), host)
        #expect(quiet.ok && quiet.result?.id == b.uuidString)
        #expect(host.selectedSession == b && host.unrevealedSelections == [b])
    }

    @Test func revealShowsAnExistingFolderAndRefusesOneThatIsNotHere() async {
        let host = FakeHost()
        let here = host.add("here")
        let gone = host.add("gone")
        host.revealable = [here]
        #expect(await handle(ControlRequest(cmd: .sessionReveal, target: here.uuidString), host).ok)
        let refused = await handle(ControlRequest(cmd: .sessionReveal, target: gone.uuidString), host)
        #expect(!refused.ok && refused.error == "session cwd is not an existing directory" && host.revealed == [here])
    }

    @Test func targetsResolveByUniquePrefixAndRefuseAnUnknownOne() async {
        let host = FakeHost()
        let a = host.add("a")
        let prefix = String(a.uuidString.prefix(8))
        #expect(await handle(ControlRequest(cmd: .sessionRename, target: prefix, args: ControlArgs(name: "build")), host).ok)
        #expect(host.renamed.map(\.1) == ["build"])
        let missing = await handle(ControlRequest(cmd: .sessionClose, target: "ffffffff"), host)
        #expect(!missing.ok && missing.error == "no such session: ffffffff" && host.closed.isEmpty)
    }

    // umputun/agterm#1119 (#627): the close checks the exact companion set first and closes the group in one step
    @Test func checkedCloseRefusesChangedCompanionsAndClosesTheGroup() async throws {
        let host = FakeHost()
        let parent = host.add("agent")
        let root = try #require(host.localStore.rootWorkspace?.id)
        let companion = try #require(host.localStore.addSession(toWorkspace: root, cwd: "", select: false, parentID: parent))
        let window = host.windowID.uuidString
        let checked: ([String], String) -> ControlRequest = { ids, window in
            ControlRequest(cmd: .sessionCloseChecked, target: parent.uuidString, args: ControlArgs(window: window, expectCompanions: ids))
        }
        let changed = await handle(checked([], window), host)
        #expect(!changed.ok && changed.error == "session companions changed; read tree before retrying")
        #expect(host.localStore.session(withID: parent) != nil && host.structureChanges == 0)
        let elsewhere = await handle(checked([companion.id.uuidString], UUID().uuidString), host)
        #expect(!elsewhere.ok && elsewhere.error?.hasPrefix("no such window") == true)
        let remote = await handle(checked([companion.id.uuidString], NativeControl.remoteWindowID("Ubuntu").uuidString), host)
        #expect(!remote.ok && remote.error == "session.close.checked requires a local session and local companions")
        let closed = await handle(checked([companion.id.uuidString], window), host)
        #expect(closed.ok && Set(closed.result?.closed ?? []) == [parent.uuidString, companion.id.uuidString])
        #expect(host.localStore.session(withID: parent) == nil && host.localStore.session(withID: companion.id) == nil)
        #expect(host.structureChanges == 1)
    }

    @Test func sessionCloseCarriesUndoableToTheHost() async {
        let host = FakeHost()
        let a = host.add("a")
        _ = await handle(ControlRequest(cmd: .sessionClose, target: a.uuidString), host)
        var undoable = ControlArgs()
        undoable.undoable = true
        _ = await handle(ControlRequest(cmd: .sessionClose, target: a.uuidString, args: undoable), host)
        #expect(host.closedUndoable == [false, true])
    }

    @Test func sessionCloseClosesEveryTargetOrNoneWhenOneIsUnknown() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        let refused = await handle(ControlRequest(cmd: .sessionClose, target: a.uuidString,
                                                  args: ControlArgs(targets: [a.uuidString, "ffffffff"])), host)
        #expect(!refused.ok && host.closed.isEmpty)
        let reply = await handle(ControlRequest(cmd: .sessionClose, target: a.uuidString,
                                                args: ControlArgs(targets: [a.uuidString, b.uuidString, a.uuidString])), host)
        #expect(reply.ok && host.closed == [a, b])
    }

    @Test func aClosedSessionIsListedReopenedAndCleared() async throws {
        let host = FakeHost()
        let build = host.add("build"), docs = host.add("docs")
        host.localStore.renameSession(build, to: "build")
        host.localStore.closeSession(build)
        host.localStore.closeSession(docs)
        let listed = try #require(await handle(ControlRequest(cmd: .recentList), host).result?.recent)
        #expect(listed.map(\.sessionIDs) == [[docs.uuidString], [build.uuidString]])
        let open = try #require(await handle(ControlRequest(cmd: .recentOpen, target: listed[1].id), host).result?.recentOpen)
        #expect(open.window == LocalWindow.id.uuidString && open.complete && open.item.id == listed[1].id)
        #expect(host.localStore.session(withID: build)?.customName == "build" && host.localSessions.contains { $0.id == build })
        #expect(await handle(ControlRequest(cmd: .recentList), host).result?.recent?.map(\.id) == [listed[0].id])
        #expect(await handle(ControlRequest(cmd: .recentClear), host).ok)
        #expect(await handle(ControlRequest(cmd: .recentList), host).result?.recent == [])
        #expect(await handle(ControlRequest(cmd: .recentOpen), host).error == RecentClosedTarget.emptyError)
    }

    @Test func anAttachedRowsEntryIsListedWithTheLocalOnesAndReopensThroughItsOrigin() async throws {
        let host = FakeHost()
        let docs = host.add("docs")
        host.localStore.closeSession(docs)
        let placement = RemoteRecentClosedItem.Placement(workspaceID: UUID(), workspaceName: "", workspaceIndex: 0, sessionIndex: 0, parentID: nil)
        let attached = RemoteRecentClosedItem(closedAt: Date().addingTimeInterval(60), host: "box", originSessionID: "s1", name: "build",
                                              placement: placement)
        host.recentItems.recordRemote(attached)
        let listed = try #require(await handle(ControlRequest(cmd: .recentList), host).result?.recent)
        #expect(listed.map(\.id) == [attached.id.uuidString, listed[1].id] && listed[0].host == "box" && listed[1].sessionIDs == [docs.uuidString])
        #expect(host.localRecent.newestRemote == attached)
        // the newest entry is the attached row's, so a bare reopen asks its origin
        #expect(await handle(ControlRequest(cmd: .recentOpen), host).ok)
        #expect(host.reopenedAttached == [attached.id])
        #expect(await handle(ControlRequest(cmd: .recentOpen), host).result?.recentOpen?.item.sessionIDs == [docs.uuidString])
        #expect(host.reopenedAttached == [attached.id])
    }

    @Test func recentCommandsRefuseATargetOrAServerWindow() async {
        let host = FakeHost()
        #expect(await handle(ControlRequest(cmd: .recentList, target: "x"), host).error == "recent.list takes no target")
        let server = NativeControl.remoteWindowID("Ubuntu").uuidString
        #expect(await handle(ControlRequest(cmd: .recentList, args: ControlArgs(window: server)), host).error
            == "recent.list for a server window is not supported on Windows yet")
        #expect(await handle(ControlRequest(cmd: .recentList, args: ControlArgs(window: LocalWindow.id.uuidString)), host).ok)
    }

    @Test func sessionUndoBringsBackASoftClosedSessionUntilItsGraceEnds() async throws {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        #expect(host.localStore.softCloseSession(a, grace: 60))
        let undo = try #require(host.localStore.pendingCloseID(ofSession: a))
        #expect(host.localStore.session(withID: a) == nil)
        let undone = await handle(ControlRequest(cmd: .sessionUndo, target: undo.uuidString), host)
        #expect(undone.ok && host.localStore.session(withID: a) != nil && host.localSessions.contains { $0.id == a })
        #expect(await handle(ControlRequest(cmd: .sessionUndo, target: undo.uuidString), host).error == AppStore.closeNoLongerUndoable)
        #expect(await handle(ControlRequest(cmd: .sessionUndo, target: "later"), host).error == "invalid undo id: later")
        host.localStore.closeSession(b)
    }

    @Test func themeSetAlwaysDarkKeepsTheThemesAndReadsBack() async {
        let host = FakeHost()
        host.appearance = Appearance(theme: "Nord", darkTheme: "Dracula")
        let on = await handle(ControlRequest(cmd: .themeSet, args: ControlArgs(alwaysDark: true)), host)
        #expect(on.ok && on.result?.alwaysDark == true && host.appearance == Appearance(theme: "Nord", darkTheme: "Dracula", alwaysDark: true))
        #expect(await handle(ControlRequest(cmd: .themeList), host).result?.alwaysDark == true)
        let renamed = await handle(ControlRequest(cmd: .themeSet, args: ControlArgs(name: "Dracula", alwaysDark: false)), host)
        #expect(renamed.result?.alwaysDark == false && host.appearance.theme == "Dracula" && !host.appearance.alwaysDark)
    }

    @Test func themeSetChangesTheAppearanceAndReadsItBack() async {
        let host = FakeHost()
        let set = await handle(ControlRequest(cmd: .themeSet, args: ControlArgs(name: "Nord")), host)
        #expect(set.ok && set.result?.theme == "Nord" && host.appearance.theme == "Nord")
        let list = await handle(ControlRequest(cmd: .themeList), host)
        #expect(list.result?.themes == ["Dracula", "Nord"] && list.result?.sync == false)
        #expect(await handle(ControlRequest(cmd: .themeSet, args: ControlArgs(name: "Missing")), host).error == "unknown theme: Missing")
    }

    @Test func aDarkThemeFollowsTheSystem() async {
        let host = FakeHost()
        host.systemIsDark = true
        let set = await handle(ControlRequest(cmd: .themeSet, args: ControlArgs(light: "Nord", dark: "Dracula")), host)
        #expect(set.result?.theme == "Dracula" && set.result?.light == "Nord" && set.result?.sync == true)
        _ = await handle(ControlRequest(cmd: .themeSet, args: ControlArgs(dark: "none")), host)
        #expect(!host.appearance.followsSystem && host.appearance.activeTheme(dark: true) == "Nord")
    }

    @Test func browserLinksSetsAndReadsTheLinkOpenMode() async {
        let host = FakeHost()
        #expect(await handle(ControlRequest(cmd: .browserLinks), host).result?.text == "browser")
        let set = await handle(ControlRequest(cmd: .browserLinks, args: ControlArgs(mode: "overlay75")), host)
        #expect(set.result?.text == "overlay75" && host.linkOpenMode == .overlay75)
        #expect(NativeControl.tree(host).linkOpenMode == "overlay75")
        #expect(await handle(ControlRequest(cmd: .browserLinks, args: ControlArgs(mode: "tab")), host).error == "invalid link mode: tab")
        #expect(host.linkOpenMode == .overlay75)
    }

    @Test func browserClearEmptiesTheSavedStoreAndAnswersItsRefusal() async {
        let host = FakeHost()
        #expect(await handle(ControlRequest(cmd: .browserClear), host).ok && host.clears == 1)
        #expect(await handle(ControlRequest(cmd: .browserClear, target: "active"), host).error == "browser.clear takes no target or --window")
        host.clearRefusal = BrowserClearError.pagesOpen(2)
        #expect(await handle(ControlRequest(cmd: .browserClear), host).error == "browser.clear: 2 persistent pages still open")
        #expect(host.clears == 2)
    }

    @Test func aPersistentURLPageWaitsForTheClear() async {
        let host = FakeHost()
        let id = host.add("a")
        host.browserClearing = true
        let open = { (args: ControlArgs) in await self.handle(ControlRequest(cmd: .sessionOverlayOpen, target: id.uuidString, args: args), host) }
        #expect(await open(ControlArgs(url: "https://example.com", persistent: true)).error == BrowserClearError.clearing)
        #expect(await open(ControlArgs(url: "https://example.com")).ok)
    }

    @Test func serverUpdatesSetsAndReadsThePolicy() async {
        let host = FakeHost()
        #expect(await handle(ControlRequest(cmd: .serverUpdates), host).result?.text == "ask")
        #expect(NativeControl.tree(host).serverUpdates == "ask")
        let set = await handle(ControlRequest(cmd: .serverUpdates, args: ControlArgs(mode: "older")), host)
        #expect(set.result?.text == "older" && host.serverUpdates == .older)
        #expect(NativeControl.tree(host).serverUpdates == "older")
        #expect(await handle(ControlRequest(cmd: .serverUpdates, args: ControlArgs(mode: "always")), host).error
            == "invalid server update mode: always (ask, replace or older)")
        #expect(await handle(ControlRequest(cmd: .serverUpdates, target: "active"), host).error == "server.updates takes no target or --window")
    }

    @Test func keymapListAndReloadReachTheHost() async {
        let host = FakeHost()
        let list = await handle(ControlRequest(cmd: .keymapList), host)
        #expect(list.result?.keymap?.actions.first { $0.action == "new_session" }?.chord == "ctrl+opt+t")
        let reload = await handle(ControlRequest(cmd: .keymapReload), host)
        #expect(reload.result?.count == 2 && host.reloads == 1)
        let config = await handle(ControlRequest(cmd: .configReload), host)
        #expect(config.result?.count == 3 && host.configReloads == 1)
    }

    @Test func aBlankRenameReachesTheHostToRestoreTheAutomaticName() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        #expect(await handle(ControlRequest(cmd: .sessionRename, args: ControlArgs(name: "")), host).ok)
        #expect(host.renamed.map(\.1) == [""])
        #expect(await handle(ControlRequest(cmd: .sessionRename), host).error == "session.rename requires a name")
    }

    @Test func treeReportsALocalSessionsDirectoryAndTitle() async {
        let host = FakeHost()
        let id = host.add("agterm", command: "pwsh.exe")
        host.localSessions = [NativeControl.Local(id: id, name: "agterm", commandLine: "pwsh.exe", exited: false, attention: false,
                                                  cwd: #"C:\dev\agterm"#, title: "vim")]
        let sessions = try! #require(await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces.flatMap(\.sessions))
        let session = try! #require(sessions.first { $0.id == id.uuidString })
        #expect(session.cwd == "/C:/dev/agterm" && session.title == "vim")
    }

    @Test func newSessionStartsInTheLocalTreeWithItsNameFolderAndCommand() async {
        let host = FakeHost()
        let local = await handle(ControlRequest(cmd: .sessionNew, args: ControlArgs(name: "logs", cwd: #"C:\dev"#, command: "cmd.exe /k")), host)
        let id = try! #require(local.result?.id.flatMap(UUID.init(uuidString:)))
        let stored = try! #require(host.localStore.session(withID: id))
        #expect(stored.initialCwd == #"C:\dev"# && stored.initialCommand == "cmd.exe /k" && stored.customName == "logs")
        #expect(host.localSessions.map(\.name) == ["logs"] && host.selectedSession == id)
        #expect(await handle(ControlRequest(cmd: .sessionNew, args: ControlArgs(workspace: "dev-no")), host).error == "no such workspace: dev-no")
        let plain = await handle(ControlRequest(cmd: .sessionNew), host)
        let profile = try! #require(plain.result?.id.flatMap(UUID.init(uuidString:)).flatMap(host.localStore.session(withID:)))
        #expect(profile.initialCommand == "powershell.exe" && profile.initialCwd == #"C:\home"#)
    }

    private func profileArgs(_ name: String) -> ControlArgs {
        var args = ControlArgs()
        args.profile = name
        return args
    }

    @Test func newSessionStartsANamedProfileAndVersionListsThem() async {
        let host = FakeHost()
        let profiles = await handle(ControlRequest(cmd: .version), host).result?.profiles
        #expect(profiles == [ControlLaunchProfile(name: "Windows PowerShell", default: true), ControlLaunchProfile(name: "Command Prompt")])
        let created = await handle(ControlRequest(cmd: .sessionNew, args: profileArgs("command prompt")), host)
        let id = try! #require(created.result?.id)
        let stored = try! #require(UUID(uuidString: id).flatMap(host.localStore.session(withID:)))
        #expect(stored.initialCommand == "cmd.exe" && stored.launchProfile == "Command Prompt")
        let node = await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces.flatMap(\.sessions).first { $0.id == id }
        #expect(node?.profile == "Command Prompt")
        let unknown = await handle(ControlRequest(cmd: .sessionNew, args: profileArgs("fish")), host)
        #expect(unknown.error == "unknown profile: fish (available: Windows PowerShell, Command Prompt)")
    }

    @Test func newSessionWithNoSelectKeepsTheSelection() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        _ = await handle(ControlRequest(cmd: .sessionNew, args: ControlArgs(noSelect: true)), host)
        #expect(host.selectedSession == a && host.localSessions.count == 2)
    }

    @Test func goWrapsThroughTheSidebarOrder() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        host.selectedSession = b
        #expect(await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "next")), host).result?.id == a.uuidString)
        #expect(await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "2")), host).result?.id == b.uuidString)
        #expect(!(await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "sideways")), host).ok))
    }

    @Test func visibleGoStepsOnlyThroughTheRowsTheSidebarShows() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b"), c = host.add("c")
        host.shownSessionIDs = [a, c]
        host.selectedSession = a
        #expect(await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "next-visible")), host).result?.id == c.uuidString)
        host.selectedSession = b
        #expect(await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "prev-visible")), host).result?.id == a.uuidString)
    }

    @Test func backAndForwardStepTheWindowsHistoryAndTheTreeReportsThem() async throws {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b"), c = host.add("c")
        host.navigationHistory.record(to: b, from: a)
        host.navigationHistory.record(to: c, from: b)
        host.selectedSession = c
        let go = { (to: String) in await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: to)), host) }
        #expect(await go("back").result?.id == b.uuidString)
        #expect(await go("back").result?.id == a.uuidString && host.selectedSession == a)
        #expect(await go("back").error == "no session to go back to")
        let tree = try #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        #expect(tree.canGoBack == false && tree.canGoForward == true)
        #expect(await go("forward").result?.id == b.uuidString)
        // a control selection records no visit, so Forward still leads to c
        host.selectedSession = a
        #expect(await go("forward").result?.id == c.uuidString)
        #expect(await go("forward").error == "no session to go forward to")
    }

    @Test func attentionNavigationStopsOnlyOnBlockedAndCompletedSessions() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b"), c = host.add("c"), d = host.add("d")
        host.statuses = [a: .idle, b: .active, c: .blocked, d: .completed]
        host.selectedSession = a
        let go = { (to: String) in await handle(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: to)), host).result?.id }
        #expect(await go("next-attention") == c.uuidString)
        #expect(await go("next-attention") == d.uuidString)
        #expect(await go("next-attention") == c.uuidString)
        #expect(await go("prev-attention") == d.uuidString)
        host.statuses[c] = .idle
        #expect(await go("next-attention") == d.uuidString && host.selectedSession == d)
    }

    @Test func textReadsTheScreenByDefaultAndTheLastLinesOnRequest() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        host.screens[a] = (["old", "PS C:\\> dir  ", "out", "", ""], 4)
        #expect(await handle(ControlRequest(cmd: .sessionText), host).result?.text == "PS C:\\> dir\nout")
        #expect(await handle(ControlRequest(cmd: .sessionText, args: ControlArgs(all: true)), host).result?.text == "old\nPS C:\\> dir\nout")
        #expect(await handle(ControlRequest(cmd: .sessionText, args: ControlArgs(lines: 1)), host).result?.text == "out")
    }

    @Test func fontCommandsStepThePointSize() async {
        let host = FakeHost()
        _ = await handle(ControlRequest(cmd: .fontInc), host)
        #expect(host.fontPoints == 12)
        _ = await handle(ControlRequest(cmd: .fontReset), host)
        #expect(host.fontPoints == NativeMenu.defaultPoints)
    }

    @Test func notifyNeedsABody() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        #expect(await handle(ControlRequest(cmd: .notify, args: ControlArgs(title: "t")), host).error == "notify requires a body")
        #expect(await handle(ControlRequest(cmd: .notify, args: ControlArgs(title: "t", body: "done")), host).ok && host.notified.count == 1)
        host.bannersOff = true
        #expect(await handle(ControlRequest(cmd: .notify, args: ControlArgs(body: "done")), host).result?.text == ControlNotify.bannersOffNote)
    }

    @Test func versionAndUnsupportedCommands() async {
        let host = FakeHost()
        let version = await handle(ControlRequest(cmd: .version), host).result
        #expect(version?.app?.version == "1.2.3")
        #expect(version?.kind == "windows")
        #expect(await handle(ControlRequest(cmd: .debugAppearance), host).error == "debug.appearance is not supported on Windows")
    }

    private func hudNode(_ host: FakeHost) async -> ControlHudNode? {
        await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces[0].sessions[0].hud
    }

    @Test func aHudOpensUpdatesAndClosesOverALocalSession() async {
        let host = FakeHost()
        let a = host.add("a")
        let open = await overlay(.sessionHudOpen, host, target: a.uuidString,
                                 ControlArgs(message: "building", detail: "step 1", hideAfter: 5, position: "top"))
        #expect(open.ok && open.result?.id == a.uuidString)
        let opened = await hudNode(host)
        #expect(opened?.message == "building" && opened?.detail == "step 1" && opened?.position == "top-center" && opened?.hideAfter == 5)
        #expect(await overlay(.sessionHudUpdate, host, target: a.uuidString, ControlArgs(message: "done")).ok)
        #expect(await hudNode(host)?.message == "done")
        #expect(await overlay(.sessionHudClose, host, target: a.uuidString).ok)
        #expect(await hudNode(host) == nil)
        #expect(host.hudChanges.map(\.rearm) == [true, true, false] && host.hudChanges.allSatisfy { $0.id == a })
        #expect(await overlay(.sessionHudClose, host, target: a.uuidString).error == OverlayHudError.noHud)
        #expect(await overlay(.sessionHudUpdate, host, target: a.uuidString, ControlArgs(message: "late")).error == OverlayHudError.noHud)
    }

    // regression (upstream 82f4ca2b6): a paste's panel closed after Attach Remote's 30 s while its copy went on
    @Test func aPastePanelOutlastsAnAttachPanel() async {
        let host = FakeHost()
        let a = host.add("a")
        NativeRemoteAttachHud.paste(host: host, session: a) { _ in }.progress("copying to box")
        #expect(await hudNode(host)?.hideAfter == NativeRemoteAttach.pasteSeconds)
        #expect(NativeRemoteAttach.pasteSeconds > NativeRemoteAttach.progressSeconds)
    }

    @Test func aHudReplacesAHudAndAnOverlayReplacesAHud() async {
        let host = FakeHost()
        let a = host.add("a")
        #expect(await overlay(.sessionHudOpen, host, target: a.uuidString, ControlArgs(message: "one")).ok)
        #expect(await overlay(.sessionHudOpen, host, target: a.uuidString, ControlArgs(message: "two")).ok)
        #expect(await hudNode(host)?.message == "two")
        #expect(await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(command: "top")).ok)
        #expect(await hudNode(host) == nil)
        #expect(await overlay(.sessionHudOpen, host, target: a.uuidString, ControlArgs(message: "three")).error == "overlay already open")
    }

    @Test func hudRefusalsAreTheMacs() async {
        let host = FakeHost()
        let a = host.add("a").uuidString
        #expect(await overlay(.sessionHudOpen, host, target: a, ControlArgs(message: " ")).error == "session.hud.open requires a message")
        #expect(await overlay(.sessionHudOpen, host, target: a, ControlArgs(message: "m", pane: "middle")).error == "--pane must be left or right")
        #expect(await overlay(.sessionHudOpen, host, target: a, ControlArgs(message: "m", pane: "right")).error == PaneOverlayError.paneNotVisible)
        #expect(await overlay(.sessionHudOpen, host, target: a, ControlArgs(message: "m", paneID: "bogus")).error == "unknown pane id: bogus")
        #expect(await overlay(.sessionHudOpen, host, target: a, ControlArgs(message: "m", fontSize: 14)).ok)
        #expect(await overlay(.sessionHudUpdate, host, target: a, ControlArgs(message: "m", fontSize: 14)).error
            == "session.hud.update: --font-size is fixed at open; reopen the hud to change it")
        #expect(await overlay(.sessionHudOpen, host, target: "nope", ControlArgs(message: "m")).ok == false)
        #expect(host.hudChanges.count == 1)
    }

    @Test func aPaneHudFollowsItsPaneThroughASwap() async throws {
        let host = FakeHost()
        let a = host.add("a")
        host.localStore.toggleSplit(a)
        let session = try #require(host.localStore.session(withID: a))
        if session.splitPaneIdentity == nil { session.splitPaneIdentity = UUID() }
        #expect(await overlay(.sessionHudOpen, host, target: a.uuidString, ControlArgs(message: "tests", pane: "right")).ok)
        #expect(await hudNode(host)?.pane == "right")
        #expect(host.localStore.swapPanes(a, allowingUnrealized: true) == nil)
        #expect(await hudNode(host)?.pane == "left")
    }

    @Test func aHudOnADisconnectedServerSessionIsRefused() async {
        let host = FakeHost()
        let id = UUID()
        host.serverWorkspaces = [ControlWorkspaceNode(id: UUID().uuidString, name: "srv", active: false,
                                                      sessions: [ControlSessionNode(id: id.uuidString, name: "remote", cwd: "~", active: false, split: false)])]
        #expect(await overlay(.sessionHudOpen, host, target: id.uuidString, ControlArgs(message: "m")).error == NativeOverlay.serverDisconnectedRefusal)
    }

    private func overlay(_ cmd: agtermCore.Command, _ host: FakeHost, target: String? = nil, _ args: ControlArgs? = nil) async -> ControlResponse {
        await handle(ControlRequest(cmd: cmd, target: target, args: args), host)
    }

    @Test func anOverlayOpensOverTheSessionAndReadsBackInTheTree() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = host.add("b")
        let open = await overlay(.sessionOverlayOpen, host, target: a.uuidString,
                                 ControlArgs(cwd: "C:\\src", command: "git log", wait: true, sizePercent: 60, color: "#102030"))
        #expect(open.ok && open.result?.id == a.uuidString)
        #expect(host.opened == [NativeOverlay.Open(command: "git log", cwd: "C:\\src", wait: true, sizePercent: 60, background: 0x102030,
                                                           color: "#102030")])
        #expect(host.selectedSession != a)
        let node = await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces[0].sessions[0]
        #expect(node?.overlay == true && node?.overlaySizePercent == 60 && node?.hiddenOverlays == nil)
        #expect(await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(command: "dir")).error == "overlay already open")
    }

    @Test func followSelectsTheSessionAnOverlayOpensOver() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = host.add("b")
        _ = await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(command: "top", follow: true))
        #expect(host.selectedSession == a)
    }

    @Test func openRefusesWhatWindowsCannotShowBeforeTouchingASession() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        #expect(await overlay(.sessionOverlayOpen, host, ControlArgs(command: "")).error == "session.overlay.open requires a command")
        let html = await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(html: "C:\\page.html"))
        #expect(html.ok)
        #expect(host.openedPages.count == 1)
        #expect(await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(html: "C:\\page2.html")).error == "overlay already open")
        #expect(await overlay(.sessionOverlayOpen, host, ControlArgs(command: "x", pane: "right")).error == NativeOverlay.paneRefusal)
        #expect(await overlay(.sessionOverlayOpen, host, ControlArgs(command: "x", sizePercent: 50, width: 400)).error == NativeOverlay.pointsRefusal)
        #expect(await overlay(.sessionOverlayOpen, host, ControlArgs(command: "x", sizePercent: 0)).error
            == "session.overlay.open: --size-percent must be 1...100")
        #expect(await overlay(.sessionOverlayOpen, host, ControlArgs(command: "x", color: "red")).error == "invalid color: red (#rrggbb)")
        #expect(host.opened.isEmpty)
    }

    @Test func markdownAndTextPagesOpenWithTheirLogRequest() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        #expect(await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(markdownFile: "C:\\notes.md")).ok)
        #expect(await overlay(.sessionOverlayOpen, host, target: b.uuidString,
                              ControlArgs(textFile: "C:\\app.log", tail: 50, followFile: true)).ok)
        #expect(host.openedPages.map(\.1.source.kind) == [.markdown, .text])
        #expect(host.openedPages[0].1.textLog == nil && host.openedPages[1].1.textLog == TextLog(tail: 50, follow: true))
    }

    @Test func textActionsAnswerInTheMacsWording() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        #expect(await overlay(.sessionOverlaySearch, host, ControlArgs(text: "x")).error == "no overlay")
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(textFile: "C:\\diff.patch"))
        #expect(await overlay(.sessionOverlaySearch, host, ControlArgs()).error == OverlayHtmlError.searchRequest)
        #expect(await overlay(.sessionOverlaySearch, host, ControlArgs(to: "next")).error == TextSearchFailure.noQuery.message)
        #expect(await overlay(.sessionOverlaySearch, host, ControlArgs(text: "fix")).ok)
        #expect(host.localStore.session(withID: a)?.htmlOverlay?.textSearch?.query == "fix")
        #expect(await overlay(.sessionOverlaySearch, host, ControlArgs(to: "next")).error == TextSearchFailure.notLoaded.message)
        host.textSteps = [TextPageStep(count: 3, current: 2)]
        #expect(await overlay(.sessionOverlaySearch, host, ControlArgs(to: "next")).result?.text == "2 of 3")
        #expect(await overlay(.sessionOverlayWrap, host, ControlArgs(mode: "on")).result?.text == "wrapped")
        #expect(await overlay(.sessionOverlayFollow, host, ControlArgs(mode: "on")).error == TextLogFollowFailure.notLog.message)
        #expect(await overlay(.sessionOverlayExpand, host, ControlArgs(mode: "on")).error == TextExpandFailure.notJSONLines.message)
        host.textSteps = [TextPageStep(count: 0, current: 0)]
        #expect(await overlay(.sessionOverlayChanges, host, ControlArgs(to: "next")).error == TextChangesFailure.noChanges.message)
        #expect(await overlay(.sessionOverlayChanges, host, ControlArgs(to: "up")).error == "invalid overlay changes direction: up")
        host.textSteps = [TextPageStep(count: 2, current: 2, path: "b.swift")]
        #expect(await overlay(.sessionOverlayFiles, host, ControlArgs(to: "2")).result?.text == "2 of 2: b.swift")
        #expect(await overlay(.sessionOverlayFiles, host, ControlArgs(to: "9")).error == TextChangesFailure.noFile("9").message)
        #expect(await overlay(.sessionOverlayWrap, host, ControlArgs(mode: "on", pane: "right")).error == NativeOverlay.paneRefusal)
        #expect(!host.textChanges.isEmpty && host.textChanges.allSatisfy { $0 == a })
    }

    @Test func aServerSessionsOverlayNeedsAConnectedServer() async {
        let host = FakeHost()
        let server = ControlSessionNode(id: UUID().uuidString, name: "zsh", cwd: "~", active: false, split: false, backedByZmx: true)
        host.serverWorkspaces = [ControlWorkspaceNode(id: UUID().uuidString, name: "dev", active: false, sessions: [server])]
        #expect(await overlay(.sessionOverlayOpen, host, target: server.id, ControlArgs(command: "top")).error
            == NativeOverlay.serverDisconnectedRefusal)
    }

    @Test func aProgramOverlayGoesToTheMacLeadingTheSessionInsteadOfOpeningHere() async {
        let host = FakeHost()
        let a = host.add("a")
        host.handedOverlay = ControlResponse(ok: true, result: ControlResult(id: a.uuidString))
        let open = await overlay(.sessionOverlayOpen, host, target: a.uuidString,
                                 ControlArgs(command: "top", sizePercent: 40, follow: true, color: "#112233"))
        #expect(open.ok && open.result?.id == a.uuidString)
        #expect(host.handed == [NativeOverlay.Open(command: "top", cwd: nil, wait: false, sizePercent: 40, background: 0x112233,
                                                   color: "#112233", follow: true)])
        #expect(host.opened.isEmpty)
        #expect(host.selectedSession != a)
    }

    @Test func aPageGoesToTheMacLeadingTheSessionInsteadOfOpeningHere() async {
        let host = FakeHost()
        let a = host.add("a")
        host.handedOverlay = ControlResponse(ok: true, result: ControlResult(id: a.uuidString))
        let open = await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(url: "https://example.com/"))
        #expect(open.ok)
        #expect(host.handedPages.map(\.source) == [.url(URL(string: "https://example.com/")!)])
        #expect(host.openedPages.isEmpty)
    }

    @Test func aRefusedHandOffIsTheReply() async {
        let host = FakeHost()
        let a = host.add("a")
        host.handedOverlay = ControlResponse(ok: false, error: OverlayResultError.tooLarge)
        let open = await overlay(.sessionOverlayOpen, host, target: a.uuidString, ControlArgs(command: "top"))
        #expect(open.error == OverlayResultError.tooLarge)
        #expect(host.opened.isEmpty)
    }

    @Test func aConnectedServerSessionAcceptsAProgramOverlay() async {
        let host = FakeHost()
        host.serverConnected = true
        let server = ControlSessionNode(id: UUID().uuidString, name: "zsh", cwd: "~", active: false, split: false, backedByZmx: true)
        host.serverWorkspaces = [ControlWorkspaceNode(id: UUID().uuidString, name: "dev", active: false, sessions: [server])]
        let open = await overlay(.sessionOverlayOpen, host, target: server.id, ControlArgs(command: "top", sizePercent: 50))
        #expect(open.ok && open.result?.id == server.id)
        #expect(host.opened == [NativeOverlay.Open(command: "top", cwd: nil, wait: false, sizePercent: 50, background: nil)])
    }

    @Test func aConnectedServerSessionShowsAPageFromThisMachine() async {
        let host = FakeHost()
        let server = ControlSessionNode(id: UUID().uuidString, name: "zsh", cwd: "~", active: false, split: false, backedByZmx: true)
        host.serverWorkspaces = [ControlWorkspaceNode(id: UUID().uuidString, name: "dev", active: false, sessions: [server])]
        #expect(await overlay(.sessionOverlayOpen, host, target: server.id, ControlArgs(html: "C:\\page.html")).error
            == NativeOverlay.serverDisconnectedRefusal)
        host.serverConnected = true
        let open = await overlay(.sessionOverlayOpen, host, target: server.id, ControlArgs(html: "C:\\page.html"))
        #expect(open.ok && open.result?.id == server.id)
        #expect(host.openedPages.map { $0.0.uuidString } == [server.id])
        #expect(host.openedPages.first?.1.source.kind == .file)
    }

    @Test func resultIsRunningWhileOpenThenTheExitCode() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        #expect(await overlay(.sessionOverlayResult, host).error == OverlayResultError.noResult)
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "exit 3"))
        #expect(await overlay(.sessionOverlayResult, host).error == OverlayResultError.stillRunning)
        host.exitOverlay(a, code: 3)
        let result = await overlay(.sessionOverlayResult, host)
        #expect(result.ok && result.result?.exitCode == 3)
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "exit 0"))
        _ = await overlay(.sessionOverlayClose, host)
        #expect(await overlay(.sessionOverlayResult, host).error == OverlayResultError.noResult)
    }

    @Test func closeResizeAndReadsNeedAnOpenOverlay() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        for cmd: agtermCore.Command in [.sessionOverlayClose, .sessionOverlayText, .sessionOverlayCopy, .sessionOverlayHide] {
            #expect(await overlay(cmd, host).error == "no overlay")
        }
        #expect(await overlay(.sessionOverlayResize, host, ControlArgs(full: true)).error == "no overlay")
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "less x", sizePercent: 50))
        #expect(await overlay(.sessionOverlayResize, host, ControlArgs(full: true)).ok)
        #expect(host.localStore.session(withID: a)?.overlaySizePercent == nil)
        #expect(await overlay(.sessionOverlayResize, host, ControlArgs(sizePercent: 70, full: true)).error
            == "session.overlay.resize: --full is mutually exclusive with --size-percent")
        #expect(await overlay(.sessionOverlayText, host).error == "overlay not realized")
        host.overlayScreens[a] = (["one", "two  ", ""], 2)
        #expect(await overlay(.sessionOverlayText, host).result?.text == "two")
        #expect(await overlay(.sessionOverlayText, host, ControlArgs(all: true)).result?.text == "one\ntwo")
        #expect(await overlay(.sessionOverlayCopy, host).error == "no selection")
        host.overlaySelections[a] = "picked"
        #expect(await overlay(.sessionOverlayCopy, host).result?.text == "picked")
        #expect(await overlay(.sessionOverlayClose, host).ok && host.localStore.session(withID: a)?.overlayActive == false)
    }

    @Test func navigateAndReloadDriveTheSessionsPage() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(html: "C:\\page.html"))
        var args = ControlArgs(html: nil)
        args.to = "back"
        #expect(await overlay(.sessionOverlayNavigate, host, args).ok)
        #expect(host.pageNavigations.map(\.1) == [.back])
        host.pageNavigationRefusal = OverlayHtmlError.noHistory(.forward)
        args.to = "forward"
        #expect(await overlay(.sessionOverlayNavigate, host, args).error == OverlayHtmlError.noHistory(.forward))
        args.to = "sideways"
        #expect(await overlay(.sessionOverlayNavigate, host, args).error == OverlayHtmlError.navigation)
        #expect(host.pageNavigations.count == 2)
        var reload = ControlArgs(html: nil)
        reload.current = true
        #expect(await overlay(.sessionOverlayReload, host).ok)
        #expect(await overlay(.sessionOverlayReload, host, reload).ok)
        #expect(host.pageReloads.map(\.1) == [false, true])
    }

    @Test func pageReadsOnlyALoadedFileOrWebPage() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.noOverlay)
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "top"))
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.notHtml)
        _ = await overlay(.sessionOverlayClose, host)
        let open = await overlay(.sessionOverlayOpen, host, ControlArgs(html: "C:\\page.html"))
        let page = try! #require(open.result?.pageID.flatMap(UUID.init(uuidString:)))
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.pageNotLoaded)
        host.localStore.setHtmlLoadState(page, state: .failed, error: "gone")
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.pageFailed("gone"))
        host.localStore.setHtmlLoadState(page, state: .loaded, error: nil)
        #expect(host.pageReads.isEmpty)
        host.pageReadOutcome = nil
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.notRealized)
        host.pageReadOutcome = .read(ControlPageDocument(page: "C:\\page.html", title: "Page", html: nil, text: "hello"))
        var text = ControlArgs(html: nil)
        text.visibleText = true
        let read = await overlay(.sessionOverlayPage, host, text)
        #expect(read.ok && read.result?.document?.text == "hello" && read.result?.id == a.uuidString)
        #expect(host.pageReads.map(\.1) == [false, true])
        host.pageReadOutcome = .tooLarge(5_000_000)
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.pageTooLarge(5_000_000, text: false))
        host.pageReadOutcome = .noAnswer
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.pageNoAnswer)
        var pane = ControlArgs(html: nil)
        pane.pane = "left"
        #expect(await overlay(.sessionOverlayPage, host, pane).error == NativeOverlay.paneRefusal)
    }

    @Test func pageRefusesAnImagePage() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        let open = await overlay(.sessionOverlayOpen, host, ControlArgs(image: "C:\\shot.png"))
        let page = try! #require(open.result?.pageID.flatMap(UUID.init(uuidString:)))
        host.localStore.setHtmlLoadState(page, state: .loaded, error: nil)
        #expect(await overlay(.sessionOverlayPage, host).error == OverlayHtmlError.pageKind)
        #expect(host.pageReads.isEmpty)
    }

    @Test func navigateAndReloadRefuseAProgramOverlay() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "top"))
        var args = ControlArgs(html: nil)
        args.to = "back"
        #expect(await overlay(.sessionOverlayNavigate, host, args).error == OverlayHtmlError.notHtml)
        #expect(await overlay(.sessionOverlayReload, host).error == OverlayHtmlError.notHtml)
        #expect(host.pageNavigations.isEmpty && host.pageReloads.isEmpty)
    }

    @Test func hideShowAndToggleReportTheStateTheyLeft() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "top"))
        #expect(await overlay(.sessionOverlayToggle, host).result?.text == "hidden")
        #expect(await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces[0].sessions[0].hiddenOverlays == ["session"])
        #expect(await overlay(.sessionOverlayOpen, host, ControlArgs(command: "dir")).error == OverlayVisibilityError.hidden)
        #expect(await overlay(.sessionOverlayToggle, host).result?.text == "shown")
        #expect(await overlay(.sessionOverlayHide, host).result?.text == "hidden")
        #expect(await overlay(.sessionOverlayShow, host).result?.text == "shown")
    }

    @Test func resizeTextAndResultRefuseBadArgumentsBeforeTheSession() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "top"))
        #expect(await overlay(.sessionOverlayResize, host).error == "session.overlay.resize requires --size-percent, --width/--height or --full")
        #expect(await overlay(.sessionOverlayResize, host, ControlArgs(sizePercent: 101)).error
            == "session.overlay.resize: --size-percent must be 1...100")
        #expect(await overlay(.sessionOverlayResize, host, ControlArgs(sizePercent: 50, pane: "left")).error == PaneOverlayError.resizeUnsupported)
        #expect(await overlay(.sessionOverlayText, host, ControlArgs(all: true, lines: 3)).error == "--all and --lines are exclusive")
        #expect(await overlay(.sessionOverlayText, host, ControlArgs(lines: 0)).error == "--lines must be positive")
        #expect(await overlay(.sessionOverlayResult, host, ControlArgs(page: UUID().uuidString)).error == OverlayHtmlError.unknownPage)
        #expect(await overlay(.sessionOverlayClose, host, ControlArgs(pane: "right")).error == NativeOverlay.paneRefusal)
        #expect(await overlay(.sessionOverlayResize, host, ControlArgs(sizePercent: 40)).ok && host.localStore.session(withID: host.localSessions[0].id)?.overlaySizePercent == 40)
    }

    @Test func aPageAnswersItsOutcomeAfterASubmitOrAClose() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        #expect(await overlay(.sessionOverlaySubmit, host, ControlArgs(value: "x")).error == OverlayHtmlError.noOverlay)
        let first = await overlay(.sessionOverlayOpen, host, ControlArgs(html: "C:\\page.html")).result?.pageID
        let result = { (page: String?) in await self.overlay(.sessionOverlayResult, host, ControlArgs(page: page)) }
        #expect(await result(first).result?.pageOutcome?.outcome == .pending)
        #expect(await overlay(.sessionOverlaySubmit, host).error == OverlayHtmlError.submitValue)
        #expect(await overlay(.sessionOverlaySubmit, host, ControlArgs(value: "blue")).ok)
        #expect(await result(first).result?.pageOutcome == ControlHtmlPageOutcome(pageID: first ?? "", outcome: .submitted, value: "blue"))
        #expect(host.localStore.session(withID: host.localSessions[0].id)?.htmlOverlayActive == false)
        let second = await overlay(.sessionOverlayOpen, host, ControlArgs(html: "C:\\page.html")).result?.pageID
        _ = await overlay(.sessionOverlayClose, host)
        #expect(await result(second).result?.pageOutcome?.outcome == .dismissed && second != first)
        #expect(await result("nope").error == OverlayHtmlError.invalidPageID)
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "top"))
        #expect(await overlay(.sessionOverlaySubmit, host, ControlArgs(value: "x")).error == OverlayHtmlError.notHtml)
    }

    @Test func overlayCommandsOnAServerSessionNeedAConnection() async {
        let host = FakeHost()
        let server = ControlSessionNode(id: UUID().uuidString, name: "zsh", cwd: "~", active: false, split: false, backedByZmx: true)
        host.serverWorkspaces = [ControlWorkspaceNode(id: UUID().uuidString, name: "dev", active: false, sessions: [server])]
        for cmd: agtermCore.Command in [.sessionOverlayClose, .sessionOverlayResult, .sessionOverlayText, .sessionOverlayToggle] {
            #expect(await overlay(cmd, host, target: server.id).error == NativeOverlay.serverDisconnectedRefusal)
        }
    }

    @Test func overlayCommandsOnAConnectedServerSessionMatchLocalOnes() async {
        let host = FakeHost()
        host.serverConnected = true
        let server = ControlSessionNode(id: UUID().uuidString, name: "zsh", cwd: "~", active: false, split: false, backedByZmx: true)
        host.serverWorkspaces = [ControlWorkspaceNode(id: UUID().uuidString, name: "dev", active: false, sessions: [server])]
        let id = UUID(uuidString: server.id)!
        #expect(await overlay(.sessionOverlayResult, host, target: server.id).error == OverlayResultError.noResult)
        _ = await overlay(.sessionOverlayOpen, host, target: server.id, ControlArgs(command: "exit 2", wait: true))
        #expect(await overlay(.sessionOverlayResult, host, target: server.id).error == OverlayResultError.stillRunning)
        host.exitServerOverlay(id, code: 2)
        let result = await overlay(.sessionOverlayResult, host, target: server.id)
        #expect(result.ok && result.result?.exitCode == 2)
        _ = await overlay(.sessionOverlayOpen, host, target: server.id, ControlArgs(command: "top"))
        #expect(await overlay(.sessionOverlayClose, host, target: server.id).ok)
    }

    @Test func anUnknownTargetIsRefusedAsForEveryCommand() async {
        let host = FakeHost()
        _ = host.add("a")
        #expect(await overlay(.sessionOverlayOpen, host, target: "ffffffff", ControlArgs(command: "top")).error == "no such session: ffffffff")
        #expect(host.opened.isEmpty)
    }

    @Test func closingTheSessionsOverlayKeepsTheSession() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        _ = await overlay(.sessionOverlayOpen, host, ControlArgs(command: "top"))
        _ = await overlay(.sessionOverlayClose, host)
        #expect(host.closed.isEmpty && host.localSessions.map(\.id) == [a])
        #expect(await handle(ControlRequest(cmd: .tree), host).result?.tree?.workspaces[0].sessions[0].overlay == false)
    }

    @Test func splitTogglesAndReadsBackInTheTree() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        #expect(await handle(ControlRequest(cmd: .sessionSplit, args: ControlArgs(axis: "horizontal")), host).ok)
        var node = NativeControl.tree(host).workspaces[0].sessions[0]
        #expect(node.split && node.hasSplit == true && node.splitAxis == "horizontal" && node.splitFocused == true && node.splitRatio == nil)
        #expect(await handle(ControlRequest(cmd: .sessionSplit, args: ControlArgs(mode: "off")), host).ok)
        node = NativeControl.tree(host).workspaces[0].sessions[0]
        #expect(!node.split && node.hasSplit == true)
        #expect(await handle(ControlRequest(cmd: .sessionSplit, args: ControlArgs(axis: "diagonal")), host).error == "invalid split axis: diagonal (vertical|horizontal)")
        #expect(await handle(ControlRequest(cmd: .sessionSplitClose), host).ok)
        #expect(NativeControl.tree(host).workspaces[0].sessions[0].hasSplit == nil)
        #expect(await handle(ControlRequest(cmd: .sessionSplitClose), host).ok)
    }

    @Test func aPaneCloseByIdEndsOnlyThePaneItNames() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        let stranger = UUID().uuidString
        #expect(await handle(ControlRequest(cmd: .sessionSplitClosePane, args: ControlArgs(paneID: stranger)), host).error == AppStore.closePaneRefusal(stranger))
        #expect(await handle(ControlRequest(cmd: .sessionSplit), host).ok)
        let session = host.localStore.session(withID: a)!
        #expect(await handle(ControlRequest(cmd: .sessionSplitClosePane, args: ControlArgs(paneID: stranger)), host).error == AppStore.closePaneRefusal(stranger))
        #expect(await handle(ControlRequest(cmd: .sessionSplitClosePane, args: ControlArgs(paneID: session.paneIdentity.uuidString)), host).ok)
        #expect(host.primaryCloses == [a] && session.hasSplit)
        #expect(await handle(ControlRequest(cmd: .sessionSplitClosePane, args: ControlArgs(paneID: session.splitPaneIdentity!.uuidString)), host).ok)
        #expect(!session.hasSplit && host.primaryCloses == [a])
    }

    @Test func focusResizeAndSwapNeedASplit() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        #expect(await handle(ControlRequest(cmd: .sessionFocus), host).error == "session has no split")
        #expect(await handle(ControlRequest(cmd: .sessionSwap), host).error == "session has no split")
        _ = await handle(ControlRequest(cmd: .sessionSplit), host)
        #expect(await handle(ControlRequest(cmd: .sessionFocus, args: ControlArgs(pane: "left")), host).ok)
        #expect(host.localStore.session(withID: host.localSessions[0].id)?.splitFocused == false)
        #expect(await handle(ControlRequest(cmd: .sessionFocus), host).ok)
        #expect(host.localStore.session(withID: host.localSessions[0].id)?.splitFocused == true)
        #expect(await handle(ControlRequest(cmd: .sessionResize, args: ControlArgs(ratio: 0.99)), host).result?.ratio == 0.95)
        let grown = await handle(ControlRequest(cmd: .sessionResize, args: ControlArgs(ratioDelta: -0.2)), host).result?.ratio ?? 0
        #expect(abs(grown - 0.75) < 1e-9)
        #expect(await handle(ControlRequest(cmd: .sessionResize), host).error == "session.resize requires --split-ratio, --grow-left, or --grow-right")
        #expect(await handle(ControlRequest(cmd: .sessionSwap), host).ok && host.swaps == 1)
    }

    @Test func scratchShowsHidesAndACommandReplacesIt() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        host.selectedSession = a
        #expect(await handle(ControlRequest(cmd: .sessionScratch, target: b.uuidString, args: ControlArgs(mode: "on")), host).ok)
        #expect(host.selectedSession == a && NativeControl.tree(host).workspaces[0].sessions[1].scratch)
        #expect(await handle(ControlRequest(cmd: .sessionScratch, target: b.uuidString, args: ControlArgs(mode: "on")), host).ok)
        #expect(host.scratchCommands.count == 1)
        _ = await handle(ControlRequest(cmd: .sessionScratch, target: b.uuidString, args: ControlArgs(mode: "on", command: "dir", follow: true)), host)
        #expect(host.scratchCommands.last == "dir" && host.selectedSession == b)
        #expect(await handle(ControlRequest(cmd: .sessionScratch, target: b.uuidString), host).ok)
        #expect(!NativeControl.tree(host).workspaces[0].sessions[1].scratch)
        #expect(await handle(ControlRequest(cmd: .sessionScratch, args: ControlArgs(mode: "up")), host).error == "invalid scratch mode: up")
    }

    @Test func typeAndTextTakeAPaneAndRefuseAnUnknownOne() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        _ = await handle(ControlRequest(cmd: .sessionType, args: ControlArgs(text: "x", pane: "scratch")), host)
        _ = await handle(ControlRequest(cmd: .sessionType, args: ControlArgs(text: "x")), host)
        #expect(host.typedPanes == [.scratch, nil])
        #expect(await handle(ControlRequest(cmd: .sessionText, args: ControlArgs(pane: "middle")), host).error == "invalid pane: middle (left|right|scratch)")
    }

    @Test func aServerSessionsSplitAndScratchGoToItsServerWhileFocusAndRatioStayHere() async {
        let host = FakeHost()
        let served = scratchStore()
        served.ensureRoot()
        let row = try! #require(served.addSession(toWorkspace: served.rootWorkspace!.id, cwd: "", select: false))
        row.hasSplit = true
        row.isSplit = true
        let remote = NativeControl.remoteWindowID("Ubuntu")
        host.remotes[remote] = served
        host.serverWorkspaces = served.controlTree(paneForeground: { _ in nil }).workspaces
        let target = row.id.uuidString
        for cmd in [agtermCore.Command.sessionSplit, .sessionScratch, .sessionSwap, .sessionSplitClose] {
            #expect(await handle(ControlRequest(cmd: cmd, target: target), host).ok)
        }
        #expect(host.performed.map(\.0) == [.setSplit(row.id, shown: false, axis: nil), .setScratch(row.id, shown: true), .swap(row.id),
                                             .closeSplit(row.id)])
        #expect(host.performed.allSatisfy { $0.1 == remote })
        #expect(await handle(ControlRequest(cmd: .sessionFocus, target: target, args: ControlArgs(pane: "right")), host).ok)
        #expect(row.splitFocused && host.performed.count == 4)
        let resized = await handle(ControlRequest(cmd: .sessionResize, target: target, args: ControlArgs(ratio: 0.3)), host)
        #expect(resized.result?.ratio == 0.3 && row.splitRatio == 0.3)
        _ = await handle(ControlRequest(cmd: .sessionType, target: target, args: ControlArgs(text: "x", pane: "right")), host)
        #expect(host.typedPanes == [.split])
    }

    @Test func messagesGoBetweenLocalPanesWhileAServerRowIsRefused() async throws {
        let host = FakeHost()
        let panes = [UUID(), UUID()]
        let ids = [host.add("a"), host.add("b")]
        for (id, pane) in zip(ids, panes) { try #require(host.localStore.session(withID: id)).surface = PaneSurface(pane) }
        let sender = MessageAddress.canonical(session: ids[0], pane: panes[0])
        let receiver = MessageAddress.canonical(session: ids[1], pane: panes[1])

        let sent = await handle(ControlRequest(cmd: .msgSend, args: ControlArgs(body: "hi", recipients: ["\(ids[1].uuidString):left"],
                                                                               identity: sender)), host)
        #expect(sent.result?.delivered == [receiver])
        let node = NativeControl.tree(host).workspaces.flatMap(\.sessions).first { $0.id == ids[1].uuidString }
        #expect(node?.surfaces?.first { $0.paneID == panes[1].uuidString }?.pendingMessages == 1)
        let read = await handle(ControlRequest(cmd: .msgRead, args: ControlArgs(identity: receiver, ack: true)), host)
        #expect(read.result?.messages?.map(\.body) == ["hi"] && read.result?.messages?.first?.from == sender)
        let all = await handle(ControlRequest(cmd: .msgSend, args: ControlArgs(body: "all", all: true, identity: sender)), host)
        #expect(all.result?.delivered == [receiver])
        _ = await handle(ControlRequest(cmd: .msgRead, args: ControlArgs(identity: receiver, ack: true)), host)

        let served = scratchStore()
        let row = Session(initialCwd: "", remoteHost: "Ubuntu")
        served.workspaces[served.workspaces.count - 1].sessions.append(row)
        host.remotes[NativeControl.remoteWindowID("Ubuntu")] = served
        host.serverWorkspaces = served.controlTree(paneForeground: { _ in nil }).workspaces
        let refused = await handle(ControlRequest(cmd: .msgSend, args: ControlArgs(body: "x", recipients: ["\(row.id.uuidString):left"],
                                                                                  identity: sender)), host)
        #expect(refused.result?.rejected?.first?.detail == "remote session")
    }

    @Test func quickShowsPinnedTypesAndReadsBack() async {
        let host = FakeHost()
        #expect(await handle(ControlRequest(cmd: .quickType, args: ControlArgs(text: "x")), host).error == "quick terminal not open")
        #expect(await handle(ControlRequest(cmd: .quick, args: ControlArgs(mode: "show")), host).ok)
        #expect(await handle(ControlRequest(cmd: .quick, args: ControlArgs(mode: "show")), host).ok && host.quickShows == 2)
        #expect(NativeControl.tree(host).quickVisible == true)
        #expect(await handle(ControlRequest(cmd: .quickType, args: ControlArgs(text: "dir")), host).ok && host.quickTyped == ["dir"])
        host.quickScreen = (["a", "b", ""], 3)
        #expect(await handle(ControlRequest(cmd: .quickText), host).result?.text == "a\nb")
        #expect(await handle(ControlRequest(cmd: .quick), host).ok && !host.quickShown)
        #expect(await handle(ControlRequest(cmd: .quick, args: ControlArgs(mode: "open")), host).error == "invalid quick mode: open")
    }

    @Test func dashboardOpensOnSessionsAndPanesAndReadsBack() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        host.selectedSession = a
        _ = await handle(ControlRequest(cmd: .sessionSplit), host)
        let reply = await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(targets: [a.uuidString, "\(b.uuidString):right", "nope"], fontSize: 9)), host)
        #expect(reply.ok && reply.result?.text == "unresolved: \(b.uuidString):right, nope")
        let tree = NativeControl.tree(host)
        #expect(tree.dashboardMembers == ["\(a.uuidString):left", "\(a.uuidString):right"])
        #expect(tree.dashboardHighlighted == "\(a.uuidString):left" && tree.dashboardFontSize == 9 && tree.dashboardFontMode == "fixed")
        #expect(await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(close: true)), host).ok && NativeControl.tree(host).dashboardMembers == nil)
        #expect(await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(mru: true)), host).error == "no recent sessions")
        host.recentSessions = [b, a]
        _ = await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(mru: true)), host)
        #expect(host.dashboard?.members.first?.session == b && host.dashboard?.members.count == 3)
        #expect(await handle(ControlRequest(cmd: .dashboard), host).error == "dashboard requires at least one session id")
        #expect(await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["x:up"])), host).error
            == "dashboard: invalid session id 'x:up' — use <id>, <id>:left, or <id>:right")
    }

    @Test func dashboardMRULeavesPageSessionsOutBeforeTheGridLimit() async throws {
        let host = FakeHost()
        let terminals = (0..<DashboardLayout.maxCells).map { host.add("t\($0)") }
        let overlay = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil))
        let page = try host.localStore.addPageSession(after: terminals[0], overlay: overlay, select: false).get()
        host.localSessions.append(NativeControl.Local(id: page.id, name: "page", commandLine: "", exited: false, attention: false))
        host.recentSessions = [page.id] + terminals
        _ = await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(mru: true)), host)
        #expect(host.dashboard?.members.map(\.session) == terminals)
        host.recentSessions = [page.id]
        #expect(await handle(ControlRequest(cmd: .dashboard, args: ControlArgs(mru: true)), host).error == "no recent sessions")
    }

    @Test func surfaceZoomTogglesTheActivePaneAndReadsBack() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        let left = "surface:\(a.uuidString):left"
        let idle = await handle(ControlRequest(cmd: .surfaceZoom, args: ControlArgs(mode: "hide")), host)
        #expect(idle.ok && idle.result?.id == nil)
        #expect(await handle(ControlRequest(cmd: .surfaceZoom), host).result?.id == left)
        #expect(NativeControl.tree(host).zoomedSurface == left && host.zoomChanges == 1)
        #expect(await handle(ControlRequest(cmd: .surfaceZoom), host).result?.id == left)
        #expect(NativeControl.tree(host).zoomedSurface == nil)
    }

    @Test func surfaceZoomNamesASurfaceInTheMacsWording() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        let right = "surface:\(a.uuidString):right"
        let show = ControlArgs(mode: "show")
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, target: right, args: show), host).error == "surface not available: \(right)")
        _ = await handle(ControlRequest(cmd: .sessionSplit), host)
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, target: right, args: show), host).result?.id == right)
        #expect(NativeControl.tree(host).zoomedSurface == right)
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, target: right, args: ControlArgs(mode: "hide")), host).ok)
        #expect(NativeControl.tree(host).zoomedSurface == nil)
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, target: "quick"), host).error == "surface not available: quick")
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, target: "surface:x"), host).error == "invalid surface: surface:x")
        let stranger = "surface:\(UUID().uuidString):left"
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, target: stranger), host).error == "no such surface: \(stranger)")
        #expect(await handle(ControlRequest(cmd: .surfaceZoom, args: ControlArgs(mode: "up")), host).error == "invalid surface zoom mode: up")
    }

    @Test func statusReadsBackWhileShownAndOmitsIdle() async {
        let host = FakeHost()
        let id = host.add("a")
        let set = ControlArgs(pane: "split", status: "blocked", blink: true, color: "#112233", shape: "star")
        #expect(await handle(ControlRequest(cmd: .sessionStatus, target: id.uuidString, args: set), host).ok)
        var node = NativeControl.tree(host).workspaces[0].sessions[0]
        #expect(node.status == "blocked" && node.statusBlink == true && node.statusColor == "#112233" && node.statusShape == "star")
        #expect(node.statusPane == "left" && node.statusChangedAt != nil && node.statusSince != nil)
        #expect(await handle(ControlRequest(cmd: .sessionStatus, target: id.uuidString, args: ControlArgs(status: "idle")), host).ok)
        node = NativeControl.tree(host).workspaces[0].sessions[0]
        #expect(node.status == nil && node.statusBlink == nil && node.statusColor == nil && node.statusPane == nil)
        #expect(node.statusChangedAt != nil && node.activePanes == [])
    }

    @Test func statusRefusesWhatAMacRefuses() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        #expect(await handle(ControlRequest(cmd: .sessionStatus, args: ControlArgs(status: "busy")), host).error == "invalid status")
        #expect(await handle(ControlRequest(cmd: .sessionStatus, args: ControlArgs(status: "active", color: "red")), host).error
            == "invalid color (expected #rrggbb)")
        #expect(await handle(ControlRequest(cmd: .sessionStatus, args: ControlArgs(pane: "middle", status: "active")), host).error
            == "--pane must be left, right, or scratch")
        #expect(await handle(ControlRequest(cmd: .sessionStatus, args: ControlArgs(status: "active", sound: "Gong")), host).error?
            .hasPrefix("unknown sound: Gong (use 'default', 'beep', or one of: Asterisk,") == true)
        #expect(NativeControl.tree(host).workspaces[0].sessions[0].statusChangedAt == nil)
        #expect(await handle(ControlRequest(cmd: .sessionStatus, args: ControlArgs(status: "active", sound: "Glass")), host).ok)
        #expect(await handle(ControlRequest(cmd: .sessionStatus, args: ControlArgs(status: "active", sound: "Reminder")), host).ok)
    }

    @Test func contextAndInfoSetAndClear() async {
        let host = FakeHost()
        let id = host.add("a")
        let target = id.uuidString
        #expect(await handle(ControlRequest(cmd: .sessionContext, target: target, args: ControlArgs(text: " PR 12 ", mode: "set")), host).ok)
        let infoReply = await handle(ControlRequest(cmd: .sessionInfo, target: target, args: ControlArgs(text: "**3** tests", mode: "set",
                                                                                                        markdown: true)), host)
        #expect(infoReply.error == nil)
        var node = NativeControl.tree(host).workspaces[0].sessions[0]
        #expect(node.context == "PR 12" && node.info == "**3** tests" && node.infoMarkdown == true && node.infoHideAfter == 0)
        #expect(host.localSessions[0].info?.spans.map(\.text).joined() == "3 tests")
        #expect(await handle(ControlRequest(cmd: .sessionContext, target: target, args: ControlArgs(mode: "set")), host).error
            == "session.context set requires text")
        #expect(await handle(ControlRequest(cmd: .sessionContext, target: target, args: ControlArgs(mode: "clear")), host).ok)
        #expect(await handle(ControlRequest(cmd: .sessionInfo, target: target, args: ControlArgs(mode: "clear")), host).ok)
        node = NativeControl.tree(host).workspaces[0].sessions[0]
        #expect(node.context == nil && node.info == nil && node.infoMarkdown == nil)
    }

    // #402: the dispatcher's refusals, a terminal-less session, and progress-style = false
    @Test func sessionProgressRefusesAsTheDispatcherDoes() async {
        let host = FakeHost()
        let target = host.add("a").uuidString
        #expect(await handle(ControlRequest(cmd: .sessionProgress, target: target, args: ControlArgs(mode: "set")), host).error
            == "session.progress: set requires a percent")
        var args = ControlArgs(mode: "set", pane: "scratch")
        args.percent = 40
        #expect(await handle(ControlRequest(cmd: .sessionProgress, target: target, args: args), host).error == "no running terminal in scratch")
        host.progressBarsOn = false
        #expect(await handle(ControlRequest(cmd: .sessionProgress, target: target, args: args), host).error
            == "progress bars are off (progress-style = false)")
    }

    @Test func seenReachesTheHost() async {
        let host = FakeHost()
        let id = host.add("a")
        #expect(await handle(ControlRequest(cmd: .sessionSeen, target: id.uuidString), host).ok && host.seen == [id])
    }

    @Test func restoreModeSavesEachMode() async {
        let host = FakeHost()
        let live = await handle(ControlRequest(cmd: .restoreMode, args: ControlArgs(mode: "live")), host)
        #expect(live.ok && host.restoreMode == .live)
        let rerun = await handle(ControlRequest(cmd: .restoreMode, args: ControlArgs(mode: "rerun")), host)
        #expect(rerun.ok && host.restoreMode == .rerun && rerun.result?.restore?.configured == "rerun")
        #expect(await handle(ControlRequest(cmd: .restoreMode), host).result?.restore?.configured == "rerun")
    }

    @Test func restoreCaptureFillsTheSlotsOnlyInRerunMode() async throws {
        let host = FakeHost()
        let id = host.add("a")
        host.foregrounds = [id: ["git.exe", "log"]]
        #expect(await handle(ControlRequest(cmd: .restoreCapture), host).error
            == "restore.capture requires rerun mode; configured restore mode is none")
        host.restoreMode = .rerun
        let captured = await handle(ControlRequest(cmd: .restoreCapture), host)
        #expect(captured.ok && captured.result?.count == 1 && captured.result?.text == "captured 1 pane")
        let session = try #require(host.localStore.session(withID: id))
        #expect(session.foregroundCommand == ["git.exe", "log"])
        session.pendingForegroundCommand = ["vim.exe"]
        #expect(await handle(ControlRequest(cmd: .restoreClear), host).ok)
        #expect(session.foregroundCommand == nil && session.pendingForegroundCommand == nil)
    }

    @Test func zmxKillEndsOnlyTheDaemonItsPaneClaims() async throws {
        let host = FakeHost()
        let id = host.add("a")
        let daemon = ZmxSupport.localDaemonName(for: try #require(host.localStore.session(withID: id)).paneIdentity)
        let stranger = ZmxSupport.localDaemonName(for: UUID())
        var calls: [[String]] = []
        host.zmxClient = ZmxClient(executablePath: #"C:\zmx.exe"#, socketDirectory: #"C:\zmx"#) { _, invocation in
            calls.append(invocation.arguments)
            if invocation.arguments == ["list"] { return (0, "name=\(daemon)\tclients=1\nname=\(stranger)\tclients=0\n") }
            return (0, "killed session \(invocation.arguments[1])\n")
        }
        let kill = { (pane: String) in
            await self.handle(ControlRequest(cmd: .zmxKill, target: id.uuidString, args: ControlArgs(force: true, pane: pane)), host)
        }
        #expect(await kill("left").ok)
        #expect(calls.last == ["kill", daemon, "--force"])
        #expect(await !kill("right").ok)
        #expect(!calls.contains { $0.contains(stranger) })
    }

    @Test func zmxTreeOffersRunningSessionsByTheirPortableDaemonName() async throws {
        let host = FakeHost()
        let live = host.add("live")
        let gone = host.add("gone")
        for index in host.localSessions.indices { host.localSessions[index].backedByZmx = true }
        let pane = try #require(host.localStore.session(withID: live)).paneIdentity
        host.zmxClient = ZmxClient(executablePath: #"C:\zmx.exe"#, socketDirectory: #"C:\zmx"#) { _, invocation in
            invocation.arguments == ["list"] ? (0, "name=\(ZmxSupport.localDaemonName(for: pane))\tclients=1\n") : (1, "")
        }
        let tree = try #require(await handle(ControlRequest(cmd: .zmxTree), host).result?.remote)
        #expect(tree.endpoint == ControlZmxEndpoint(executable: #"C:\zmx.exe"#, socketDirectory: #"C:\zmx"#))
        #expect(tree.sessions.map(\.id) == [live.uuidString])
        #expect(tree.sessions.first?.panes.map(\.daemon) == [ZmxSupport.daemonName(for: pane)])
        #expect(!tree.sessions.contains { $0.id == gone.uuidString })
        let withHost = await handle(ControlRequest(cmd: .zmxTree, args: ControlArgs(host: "mac")), host)
        // with a host the remote's tree is read instead (#380)
        #expect(withHost.error == "no tree for mac" && host.treesRead == ["mac"])
    }

    @Test func zmxCommandsWithoutZmxSayItIsUnavailable() async {
        let response = await handle(ControlRequest(cmd: .zmxList), FakeHost())
        #expect(!response.ok && response.error == "zmx is unavailable in this instance")
    }
}

/// pick.* and ask.* share the process-wide PickRegistry, SessionPickBook and AskRegistry, so they run one at a time.
@MainActor
@Suite(.serialized)
struct NativeInteractionTests {
    private func handle(_ request: ControlRequest, _ host: FakeHost) async -> ControlResponse {
        PickRegistry.shared.register(LocalWindow.id, controller: host.pickController)
        NativeStructure.wireOwners(host)
        return await NativeControl.handle(request, host: host, version: "1.2.3")
    }

    private func pickArgs(_ ids: [String]) -> ControlArgs {
        var args = ControlArgs()
        args.items = ids.map { ControlPickItem(id: $0, label: $0.uppercased()) }
        return args
    }

    private func askArgs(style: String? = nil) -> ControlArgs {
        var args = ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No")], title: "Go?")
        args.style = style
        return args
    }

    @Test func aPickFillsTheWindowSlotUntilItIsAnswered() async throws {
        let host = FakeHost()
        let opened = await handle(ControlRequest(cmd: .pickOpen, args: pickArgs(["a", "b"])), host)
        let id = try #require(opened.result?.id)
        #expect(host.pickController.pending?.id == id)
        #expect(host.interactionChanges == [false])
        #expect(await handle(ControlRequest(cmd: .pickOpen, args: pickArgs(["c"])), host).error == "pick already pending")
        #expect(await handle(ControlRequest(cmd: .pickResult, target: id), host).result?.pick?.result == .pending)

        host.pickController.resolve(ControlPickResult(result: .picked, id: "b", label: "B", index: 1))
        let result = try #require(await handle(ControlRequest(cmd: .pickResult, target: id), host).result?.pick)
        #expect(result.result == .picked)
        #expect(result.id == "b")
        #expect(await handle(ControlRequest(cmd: .pickCancel, target: id), host).ok)
    }

    @Test func pickCancelEndsThePendingPick() async throws {
        let host = FakeHost()
        let id = try #require(await handle(ControlRequest(cmd: .pickOpen, args: pickArgs(["a"])), host).result?.id)
        #expect(await handle(ControlRequest(cmd: .pickCancel, target: id), host).ok)
        #expect(host.pickController.pending == nil)
        #expect(await handle(ControlRequest(cmd: .pickResult, target: id), host).result?.pick?.result == .cancelled)
        #expect(await handle(ControlRequest(cmd: .pickResult, target: "nope"), host).error == "unknown pick: nope")
    }

    @Test func aSessionPickTakesTheSlotAndEndsWithItsSession() async throws {
        let host = FakeHost()
        let session = host.add("api")
        let id = try #require(await handle(ControlRequest(cmd: .pickOpen, target: session.uuidString, args: pickArgs(["a"])), host).result?.id)
        #expect(host.pickController.pending?.id == id)
        #expect(await handle(ControlRequest(cmd: .pickOpen, target: UUID().uuidString, args: pickArgs(["a"])), host).ok == false)
        SessionPickBook.shared.sessionEnded(session)
        host.pickController.cancel()
        #expect(await handle(ControlRequest(cmd: .pickResult, target: id), host).result?.pick?.result == .cancelled)
    }

    @Test func aTerminalAskFillsItsSessionsSlotAndReportsTheAnswer() async throws {
        let host = FakeHost()
        let id = host.add("api")
        host.selectedSession = id
        let opened = await handle(ControlRequest(cmd: .askOpen, target: id.uuidString, args: askArgs()), host)
        let ask = try #require(opened.result?.id)
        let session = try #require(host.localStore.session(withID: id))
        #expect(session.askPending?.id == ask)
        #expect(host.pickController.pendingAsk == nil)
        #expect(await handle(ControlRequest(cmd: .askOpen, target: id.uuidString, args: askArgs()), host).error == "ask already pending")
        #expect(await handle(ControlRequest(cmd: .askResult, target: ask), host).result?.ask?.result == .pending)

        _ = session.answerAsk(id: ask, buttonAt: 1)
        let result = try #require(await handle(ControlRequest(cmd: .askResult, target: ask), host).result?.ask)
        #expect(result.result == .answered)
        #expect(result.id == "no")
    }

    @Test func aGuiAskNeedsItsSessionInViewAndGoesToTheWindowSlot() async throws {
        let host = FakeHost()
        let id = host.add("api")
        let hidden = await handle(ControlRequest(cmd: .askOpen, target: id.uuidString, args: askArgs(style: "gui")), host)
        #expect(hidden.error == "session not visible")

        host.selectedSession = id
        let ask = try #require(await handle(ControlRequest(cmd: .askOpen, target: id.uuidString, args: askArgs(style: "gui")), host).result?.id)
        #expect(host.pickController.pendingAsk?.id == ask)
        #expect(host.pickController.pendingAsk?.anchor?.sessionID == id)
        #expect(await handle(ControlRequest(cmd: .pickOpen, args: pickArgs(["a"])), host).error == "ask already pending")
        #expect(await handle(ControlRequest(cmd: .askCancel, target: ask), host).ok)
        #expect(host.pickController.pendingAsk == nil)
        #expect(await handle(ControlRequest(cmd: .askResult, target: ask), host).result?.ask?.result == .cancelled)
    }

    @Test func anUnanchoredGuiAskOpensWithNoSession() async throws {
        let host = FakeHost()
        let ask = try #require(await handle(ControlRequest(cmd: .askOpen, args: askArgs(style: "gui")), host).result?.id)
        #expect(host.pickController.pendingAsk?.id == ask)
        #expect(host.pickController.pendingAsk?.anchor == nil)
        host.pickController.cancelAsk()
    }

    @Test func aNamedWindowOtherThanThisOneIsRefused() async {
        let host = FakeHost()
        var args = pickArgs(["a"])
        args.window = "nowhere"
        #expect(await handle(ControlRequest(cmd: .pickOpen, args: args), host).ok == false)
        #expect(host.pickController.pending == nil)
    }

    @Test func theTreeReportsTheWindowSlotAndASessionsAsk() async throws {
        let host = FakeHost()
        let id = host.add("api")
        host.selectedSession = id
        let ask = try #require(await handle(ControlRequest(cmd: .askOpen, target: id.uuidString, args: askArgs()), host).result?.id)
        let pick = try #require(await handle(ControlRequest(cmd: .pickOpen, args: pickArgs(["a"])), host).result?.id)
        let tree = try #require(await handle(ControlRequest(cmd: .tree), host).result?.tree)
        #expect(tree.pickPending == pick)
        #expect(tree.workspaces.flatMap(\.sessions).first { $0.id == id.uuidString }?.ask?.id == ask)
        host.pickController.cancel()
        host.localStore.session(withID: id)?.cancelPendingAsk()
    }
}

@MainActor
struct NativeControlRestoreTests {
    private func restore(_ host: FakeHost, _ target: UUID?, mode: String, command: String? = nil, pane: String? = nil,
                         paneID: String? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: .sessionRestore, target: target?.uuidString,
                                                  args: ControlArgs(mode: mode, command: command, pane: pane, paneID: paneID)),
                                   host: host, version: "1")
    }

    private func node(_ host: FakeHost, _ id: UUID) async -> ControlSessionNode? {
        await NativeControl.handle(ControlRequest(cmd: .tree), host: host, version: "1").result?.tree?
            .workspaces.flatMap(\.sessions).first { $0.id == id.uuidString }
    }

    @Test func aPinIsSavedAndReadBackOnTheSessionNode() async {
        let host = FakeHost()
        let id = host.add("cmd")
        let set = await restore(host, id, mode: "set", command: "ping -t localhost")
        #expect(set.ok && set.result?.id == id.uuidString && set.result?.pane == "left")
        #expect(set.ok && set.result?.text == nil)  // Live runs a pin when its daemon must be made again (upstream 1786c51a)
        #expect(await node(host, id)?.restoreCommand == "ping -t localhost")
        #expect(await restore(host, id, mode: "none").ok)
        #expect(await node(host, id)?.restoreCommand == "")
        let clear = await restore(host, id, mode: "clear")
        #expect(clear.ok && clear.result?.text == nil)
        #expect(await node(host, id)?.restoreCommand == nil)
    }

    @Test func aPinRefusesPanesThatAreNeverRestored() async {
        let host = FakeHost()
        let id = host.add("cmd")
        #expect(await restore(host, id, mode: "set", command: "dir", pane: "scratch").error == "the scratch terminal is never restored")
        #expect(await restore(host, id, mode: "set", command: "dir", pane: "right").error == "session has no split")
        #expect(await restore(host, id, mode: "set", command: "dir", paneID: "nope").error == "unknown pane id: nope")
        #expect(await restore(host, id, mode: "bogus").ok == false)
    }

    @Test func aPinRefusesALineItsShellCannotRun() async {
        let host = FakeHost()
        let wsl = host.add("Ubuntu", command: "wsl.exe -d Ubuntu")
        #expect(await restore(host, wsl, mode: "set", command: "htop").error == NativeStructure.unrunnableRestore)
        #expect(await restore(host, wsl, mode: "none").ok)
    }

    @Test func aServerWindowsRowGoesToItsServer() async {
        let host = FakeHost()
        let served = scratchStore()
        served.ensureRoot()
        let row = served.addSession(toWorkspace: served.rootWorkspace!.id, cwd: "", command: "zsh", select: false)!
        _ = host.startRemoteServer("Ubuntu", timeout: nil)
        host.remotes[NativeControl.remoteWindowID("Ubuntu")] = served
        host.serverWorkspaces = served.controlTree(paneForeground: { _ in nil }, flaggedLayout: .tree).workspaces
        #expect(await restore(host, row.id, mode: "set", command: "htop").error == "remote window is not connected")
    }

    @Test func dismissActsOnlyOnARemoteWindow() async {
        let host = FakeHost()
        let dismiss = { (target: String?) in
            await NativeControl.handle(ControlRequest(cmd: .windowRemoteDismiss, target: target), host: host, version: "1")
        }
        #expect(await dismiss(nil).error == "window.remote.dismiss acts only on a remote window")
        let remote = NativeControl.remoteWindowID("Ubuntu")
        _ = host.startRemoteServer("Ubuntu", timeout: nil)
        #expect(await dismiss(remote.uuidString).error == "remote window is not connected")
    }

    @Test func reconnectReachesOnlyARemoteWindowAndReadsItsPauseBack() async {
        let host = FakeHost()
        let reconnect = { (target: String?, window: String?) in
            await NativeControl.handle(ControlRequest(cmd: .windowRemoteReconnect, target: target, args: ControlArgs(window: window)),
                                       host: host, version: "1")
        }
        #expect(await reconnect(nil, nil).error == "window.remote.reconnect acts only on a remote window")
        let remote = NativeControl.remoteWindowID("Ubuntu")
        host.remoteServers = [NativeControl.RemoteServer(name: "Ubuntu", started: true, state: .disconnected("refused"), paused: true)]
        #expect(await reconnect(remote.uuidString, nil).ok)
        // a server window in front answers with its own id in --window
        #expect(await reconnect("active", remote.uuidString).ok)
        #expect(host.reconnectedWindows == [remote, remote])
        let listed = await NativeControl.handle(ControlRequest(cmd: .windowList), host: host, version: "1").result?.windows
        #expect(listed?.first { $0.remote != nil }?.remote?.paused == true)
    }

    @Test func sessionReconnectPassesTheHostsRefusalOn() async {
        let host = FakeHost()
        let id = host.add("attached", remoteHost: "box")
        let reconnect = { await NativeControl.handle(ControlRequest(cmd: .sessionReconnect, target: id.uuidString), host: host, version: "1") }
        #expect(await reconnect().result?.id == id.uuidString)
        host.sessionReconnectRefusal = "session has no stream to its origin to reconnect"
        #expect(await reconnect().error == "session has no stream to its origin to reconnect")
    }
}

@MainActor
struct NativeControlWorkspaceWeightTests {
    private func weight(_ host: FakeHost, _ mode: String?) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: .sidebarWorkspaceWeight, args: ControlArgs(mode: mode)), host: host, version: "1")
    }

    @Test func aWeightIsSavedAndReadBackInTheTree() async {
        let host = FakeHost()
        #expect(await weight(host, "bold").result?.text == "bold")
        #expect(host.appearance.sidebarWorkspaceWeight == "bold")
        let tree = await NativeControl.handle(ControlRequest(cmd: .tree), host: host, version: "1").result?.tree
        #expect(tree?.sidebarWorkspaceWeight == "bold")
        // medium is the default, stored as nil as a Mac stores it
        #expect(await weight(host, "medium").result?.text == "medium")
        #expect(host.appearance.sidebarWorkspaceWeight == nil)
    }

    @Test func anUnknownWeightIsRefused() async {
        let host = FakeHost()
        #expect(await weight(host, "heavy").error == "invalid workspace weight: heavy, want light|regular|medium|semibold|bold")
        #expect(await weight(host, nil).error == "invalid workspace weight: none, want light|regular|medium|semibold|bold")
        #expect(host.appearance.sidebarWorkspaceWeight == nil)
    }
}

@MainActor
struct NativeControlSidebarDensityTests {
    private func density(_ host: FakeHost, _ mode: String?) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: .sidebarDensity, args: ControlArgs(mode: mode)), host: host, version: "1")
    }

    @Test func densityIsSetToggledAndReadBack() async {
        let host = FakeHost()
        #expect(await density(host, "compact").result?.text == "compact")
        #expect(host.sidebarDensity == .compact)
        let tree = await NativeControl.handle(ControlRequest(cmd: .tree), host: host, version: "1").result?.tree
        #expect(tree?.sidebarDensity == "compact")
        #expect(await density(host, nil).result?.text == "default")
        #expect(await density(host, "toggle").result?.text == "compact")
        #expect(await density(host, "default").result?.text == "default" && host.sidebarDensity == .standard)
    }

    @Test func anUnknownDensityIsRefused() async {
        let host = FakeHost()
        #expect(await density(host, "tight").error == "invalid sidebar density: tight")
        #expect(host.sidebarDensity == .standard)
    }

    @Test func aServerWindowsTreeReportsTheAppsDensityAndServerUpdates() async {
        let host = FakeHost()
        host.sidebarDensity = .compact
        host.serverUpdates = .older
        let served = scratchStore()
        served.ensureRoot()
        let remote = NativeControl.remoteWindowID("Ubuntu")
        host.remotes[remote] = served
        let tree = await NativeControl.handle(ControlRequest(cmd: .tree, args: ControlArgs(window: remote.uuidString)), host: host, version: "1")
        #expect(tree.result?.tree?.sidebarDensity == "compact")
        #expect(tree.result?.tree?.serverUpdates == "older")
    }
}

@MainActor
struct NativeControlDialogStyleTests {
    private func style(_ host: FakeHost, _ mode: String?) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: .dialogStyle, args: ControlArgs(mode: mode)), host: host, version: "1")
    }

    @Test func theStyleIsSetToggledAndReadBack() async {
        let host = FakeHost()
        #expect(await style(host, "terminal").result?.text == "terminal" && host.dialogStyle == .terminal)
        let tree = await NativeControl.handle(ControlRequest(cmd: .tree), host: host, version: "1").result?.tree
        #expect(tree?.dialogStyle == "terminal")
        #expect(await style(host, nil).result?.text == "classic")
        #expect(await style(host, "gui").error == "invalid dialog style: gui" && host.dialogStyle == .classic)
    }
}

@MainActor
struct NativeControlAppIconTests {
    @Test func theColorIsSetReadBackAndAnUnknownOneRefused() async {
        let host = FakeHost()
        let set = await NativeControl.handle(ControlRequest(cmd: .appIcon, args: ControlArgs(mode: "emerald")), host: host, version: "1")
        #expect(set.result?.text == "emerald" && host.appIcon == .emerald)
        #expect(await NativeControl.handle(ControlRequest(cmd: .tree), host: host, version: "1").result?.tree?.appIcon == "emerald")
        let refused = await NativeControl.handle(ControlRequest(cmd: .appIcon, args: ControlArgs(mode: "violet")), host: host, version: "1")
        #expect(refused.error == "invalid app icon: violet" && host.appIcon == .emerald)
    }
}

@MainActor
struct NativeControlLanguageTests {
    private func run(_ host: FakeHost, _ cmd: agtermCore.Command, _ mode: String? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: cmd, args: mode.map { ControlArgs(mode: $0) }), host: host, version: "1")
    }

    @Test func aTagIsStoredAsTheManifestSpellsItAndSystemClearsIt() async {
        let host = FakeHost()
        #expect(await run(host, .tree).result?.tree?.language == "system")
        #expect(await run(host, .appLanguage, "EN-gb").result?.text == "en-GB" && host.language == "en-GB")
        #expect(await run(host, .tree).result?.tree?.language == "en-GB")
        #expect(await run(host, .appLanguage, "uk").error?.hasPrefix("unknown language: uk") == true && host.language == "en-GB")
        #expect(await run(host, .appLanguage, "system").result?.text == "system" && host.language == nil)
    }

    @Test func theListMarksTheShownLanguageNotTheChosenOne() async {
        let host = FakeHost()
        host.language = "en-GB"
        let locales = await run(host, .localeList).result?.locales
        #expect(locales?.map(\.tag) == ["en", "en-GB"])
        #expect(locales?.map(\.active) == [true, false])
        #expect(locales?.last?.overlay == true && locales?.last?.parent == "en")
    }
}

@MainActor
struct NativeControlLeadTests {
    private func handle(_ host: FakeHost, _ cmd: agtermCore.Command, target: String? = nil, _ args: ControlArgs? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: cmd, target: target, args: args), host: host, version: "1.2.3")
    }

    @Test func sessionLeadTakesTheNamedPaneAndPassesItsRefusalOn() async {
        let host = FakeHost()
        let a = host.add("a")
        #expect(await handle(host, .sessionLead, target: a.uuidString).result?.id == a.uuidString)
        #expect(await handle(host, .sessionLead, target: a.uuidString, ControlArgs(pane: "right")).ok)
        #expect(host.leads.map(\.1) == [.left, .right])
        #expect(await handle(host, .sessionLead, target: a.uuidString, ControlArgs(pane: "middle")).error == "invalid pane: middle")
        host.leadRefusal = "pane has no lead to take"
        #expect(await handle(host, .sessionLead, target: a.uuidString).error == "pane has no lead to take")
    }

    @Test func aCoveredPaneRefusesWhatActsOnItsTerminal() async {
        let host = FakeHost()
        let a = host.add("a")
        host.coveredPanes = [a]
        #expect(await handle(host, .sessionType, target: a.uuidString, ControlArgs(text: "dir")).error == NativeControl.coveredRefusal)
        #expect(await handle(host, .sessionSelectAll, target: a.uuidString).error == NativeControl.coveredRefusal)
        host.coveredPanes = []
        #expect(await handle(host, .sessionType, target: a.uuidString, ControlArgs(text: "dir")).error != NativeControl.coveredRefusal)
    }
}

@MainActor
struct NativeControlPageSessionTests {
    private func handle(_ host: FakeHost, _ cmd: agtermCore.Command, target: String? = nil, _ args: ControlArgs? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: cmd, target: target, args: args), host: host, version: "1.2.3")
    }

    @Test func aPageSessionAndAPageCompanionAreRowsThatShowAPage() async throws {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        let row = await handle(host, .sessionPage, target: a.uuidString, ControlArgs(html: "C:\\page.html"))
        let rowID = try #require(row.result?.id)
        #expect(row.result?.pageID != nil)
        let companion = await handle(host, .sessionCompanionPage, target: b.uuidString, ControlArgs(html: "C:\\page.html"))
        #expect(companion.result?.parent == b.uuidString && companion.result?.pageID != nil)
        let sessions = NativeControl.tree(host).workspaces[0].sessions
        #expect(sessions.map(\.id) == [a.uuidString, rowID, b.uuidString, try #require(companion.result?.id)])
        #expect(sessions[1].content == "page" && sessions[1].parent == nil && sessions[3].content == "page")
        #expect(await handle(host, .sessionOverlayResult, ControlArgs(page: row.result?.pageID)).result?.pageOutcome?.outcome == .pending)
    }

    @Test func aPageSessionRefusesWhatActsOnATerminal() async throws {
        let host = FakeHost()
        let a = host.add("a")
        #expect(await handle(host, .sessionPage, target: a.uuidString, ControlArgs(command: "dir")).error == OverlayHtmlError.pageSessionNeedsPage)
        let row = try #require(await handle(host, .sessionPage, target: a.uuidString, ControlArgs(html: "C:\\page.html")).result?.id)
        #expect(await handle(host, .sessionType, target: row, ControlArgs(text: "dir")).error == "session.type: not available on a page session")
        #expect(await handle(host, .sessionSplit, target: row, ControlArgs(mode: "on")).error == "session.split: not available on a page session")
        #expect(await handle(host, .sessionType, target: a.uuidString, ControlArgs(text: "dir")).error != "session.type: not available on a page session")
    }
}

@MainActor
struct NativeControlBackgroundTests {
    private func background(_ host: FakeHost, _ args: ControlArgs) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: .sessionBackground, args: args), host: host, version: "1.2.3")
    }

    @Test func aBackgroundIsStoredDrawnAndReadBackPerPane() async throws {
        let host = FakeHost()
        let id = host.add("a")
        host.selectedSession = id
        #expect(await background(host, ControlArgs(text: "PROD", mode: "text", color: "#ff0000", opacity: 0.3, position: "bottom-right")).ok)
        let node = { NativeControl.tree(host).workspaces[0].sessions[0] }
        #expect(node().background == BackgroundWatermark(kind: .text, text: "PROD", colorHex: "#ff0000", opacity: 0.3, position: .bottomRight))
        #expect(host.backgroundChanges == [id])
        #expect(await background(host, ControlArgs(text: "PROD", mode: "text", color: "#ff0000", opacity: 0.3, position: "bottom-right")).ok)
        #expect(host.backgroundChanges == [id])
        #expect(await background(host, ControlArgs(mode: "color", pane: "left", color: "#102030")).ok)
        #expect(node().paneBackgrounds?[.left] == BackgroundWatermark(kind: .color, colorHex: "#102030"))
        #expect(await background(host, ControlArgs(mode: "clear")).ok && node().background == nil && node().paneBackgrounds != nil)
    }

    @Test func aBackgroundRefusesWhatTheMacRefuses() async throws {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        #expect(await background(host, ControlArgs(mode: "image", path: "C:\\wall.gif")).error == "unsupported image (PNG or JPEG only): C:\\wall.gif")
        #expect(await background(host, ControlArgs(mode: "image", path: "C:\\missing.png")).error == "no such image file: C:\\missing.png")
        #expect(await background(host, ControlArgs(mode: "color", pane: "right", color: "#fff")).error == "invalid color: #fff (#rrggbb)")
        #expect(await background(host, ControlArgs(mode: "color", pane: "right", color: "#ffffff")).error == "session has no split pane")
        #expect(await background(host, ControlArgs(mode: "color", pane: "scratch", color: "#ffffff")).error == "session has no scratch terminal")
        #expect(await background(host, ControlArgs(mode: "stripes")).error == "invalid background mode: stripes (image|text|color|clear)")
        #expect(host.backgroundChanges.isEmpty)
    }
}

@MainActor
struct NativeControlSurfaceIOTests {
    private func handle(_ request: ControlRequest, _ host: FakeHost) async -> ControlResponse {
        await NativeControl.handle(request, host: host, version: "1.2.3")
    }

    @Test func copyReadsTheMainSelectionAndNamesAnEmptyOrUnrealizedPane() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        let unrealized = await handle(ControlRequest(cmd: .sessionCopy), host)
        #expect(!unrealized.ok && unrealized.error == "session not realized")
        host.screens[a] = (["$"], 1)
        let empty = await handle(ControlRequest(cmd: .sessionCopy), host)
        #expect(!empty.ok && empty.error == "no selection")
        host.selections[a] = "hello"
        #expect(await handle(ControlRequest(cmd: .sessionCopy), host).result?.text == "hello")
    }

    @Test func selectAllAndPasteReachTheAddressedPane() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        #expect(await handle(ControlRequest(cmd: .sessionSelectAll), host).error == "session not realized")
        host.screens[a] = (["$"], 1)
        #expect(await handle(ControlRequest(cmd: .sessionSelectAll), host).ok && host.selectedAll == [a])
        #expect(await handle(ControlRequest(cmd: .sessionPaste), host).ok)
        let right = await handle(ControlRequest(cmd: .sessionPaste, args: ControlArgs(pane: "right")), host)
        #expect(!right.ok && right.error == "no right pane")
        let bad = await handle(ControlRequest(cmd: .sessionPaste, args: ControlArgs(pane: "middle")), host)
        #expect(!bad.ok && bad.error == "invalid pane: middle (left|right|scratch)")
        host.pasteRefusal = "a paste is still copying"
        #expect(await handle(ControlRequest(cmd: .sessionPaste), host).error == "a paste is still copying")
    }

    @Test func pasteTextRefusesEmptyNulAndAnUnknownPaneID() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        host.screens[a] = (["$"], 1)
        #expect(await handle(ControlRequest(cmd: .sessionPasteText, args: ControlArgs(text: "")), host).error == "session.paste.text requires text")
        #expect(await handle(ControlRequest(cmd: .sessionPasteText, args: ControlArgs(text: "a\0b")), host).error == "text must not contain a NUL byte")
        let unknown = await handle(ControlRequest(cmd: .sessionPasteText, args: ControlArgs(text: "x", paneID: "nope")), host)
        #expect(!unknown.ok && unknown.error == "unknown pane id: nope")
        #expect(await handle(ControlRequest(cmd: .sessionPasteText, args: ControlArgs(text: "ls\n")), host).ok)
        #expect(host.pasted.map(\.text) == ["ls\n"])
    }

    @Test func searchAnswersTheMacsCounterAndStepsOlderOnNext() async {
        let host = FakeHost()
        let a = host.add("a")
        host.screens[a] = (["$"], 1)
        let bad = await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString, args: ControlArgs(to: "up")), host)
        #expect(!bad.ok && bad.error == "session.search --to must be next|prev|close" && host.searches.isEmpty)
        host.searchState = NativeControl.SearchState(total: 3, selected: 1)
        let found = await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString, args: ControlArgs(text: "err")), host)
        #expect(found.result?.text == "1 of 3" && found.result?.count == 3 && host.selectedSession == a)
        host.searchState = NativeControl.SearchState(total: 0, selected: nil)
        #expect(await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString, args: ControlArgs(to: "next")), host).result?.text == "no matches")
        #expect(host.searches.last?.step == .older)
        #expect(await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString, args: ControlArgs(to: "close")), host).ok && host.searchClosed == 1)
        host.searchState = NativeControl.SearchState(total: nil, selected: nil)
        let open = await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString), host)
        #expect(open.ok && open.result?.text == nil && open.result?.count == nil)
    }

    @Test func searchRefusesAnUnrealizedSessionAndAZoom() async {
        let host = FakeHost()
        let a = host.add("a")
        let unrealized = await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString, args: ControlArgs(text: "x")), host)
        #expect(!unrealized.ok && unrealized.error == "session not realized")
        host.screens[a] = (["$"], 1)
        host.zoom.set(.on, target: .session(a, .primary))
        let zoomed = await handle(ControlRequest(cmd: .sessionSearch, target: a.uuidString, args: ControlArgs(text: "x")), host)
        #expect(!zoomed.ok && zoomed.error == "terminal zoom active")
    }

    @Test func cursorReadsTheActiveSurfaceAndRefusesWhatIsNotThere() async {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        host.cursorColumns["surface:\(a.uuidString):left"] = 7
        let active = await handle(ControlRequest(cmd: .surfaceCursor), host)
        #expect(active.result?.cursor?.column == 7 && active.result?.id == "surface:\(a.uuidString):left")
        let right = await handle(ControlRequest(cmd: .surfaceCursor, target: "surface:\(a.uuidString):right"), host)
        #expect(!right.ok && right.error == "surface not available: surface:\(a.uuidString):right")
        #expect(await handle(ControlRequest(cmd: .surfaceCursor, target: "quick"), host).error == "surface not available: quick")
        host.quickShown = true
        host.quickCursorColumn = 2
        #expect(await handle(ControlRequest(cmd: .surfaceCursor, target: "quick"), host).result?.cursor?.column == 2)
        let mixed = await handle(ControlRequest(cmd: .surfaceCursor, target: "quick", args: ControlArgs(paneID: "p")), host)
        #expect(mixed.error == "surface.cursor: --pane-id takes a session target")
        let unknown = await handle(ControlRequest(cmd: .surfaceCursor, args: ControlArgs(paneID: "p")), host)
        #expect(unknown.error == "unknown pane id: p")
    }
}

@MainActor
struct NativeControlCustomCommandTests {
    private func run(_ host: FakeHost, _ name: String?, target: String? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: .keymapRun, target: target, args: ControlArgs(name: name)), host: host, version: "1")
    }

    @Test func keymapRunStartsTheNamedCommandInTheAddressedSession() async {
        let host = FakeHost()
        let a = host.add("a"), b = host.add("b")
        host.selectedSession = a
        host.customCommands = [CustomCommand(name: "lint", command: "x", shortcut: "")]
        #expect(await run(host, "lint").result?.id == a.uuidString)
        #expect(await run(host, "lint", target: b.uuidString).ok)
        #expect(host.started.map(\.session) == [a, b])
    }

    @Test func keymapRunAnswersTheMacsRefusals() async {
        let host = FakeHost()
        host.selectedSession = host.add("a")
        host.customCommands = [CustomCommand(name: "lint", command: "x", shortcut: "")]
        #expect(await run(host, nil).error == "keymap.run requires a command name")
        #expect(await run(host, "lint ").error == "no custom command named lint ")
        host.commandRefusal = "cannot start"
        #expect(await run(host, "lint").error == "lint did not start: cannot start")
        #expect(host.started.isEmpty)
    }

    @Test func keymapRunPaneStartsTheCommandInThePaneItNames() async throws {
        let host = FakeHost()
        let a = host.add("a")
        host.selectedSession = a
        host.customCommands = [CustomCommand(name: "lint", command: "x", shortcut: "")]
        let session = try #require(host.localStore.session(withID: a))
        func runPane(_ paneID: String?) async -> ControlResponse {
            await NativeControl.handle(ControlRequest(cmd: .keymapRunPane, target: a.uuidString, args: ControlArgs(name: "lint", paneID: paneID)),
                                       host: host, version: "1")
        }
        #expect(await runPane(nil).error == "keymap.run.pane requires a pane id")
        #expect(await runPane("nope").error == "unknown pane id: nope")
        #expect(await runPane(session.paneIdentity.uuidString).result?.id == a.uuidString)
        #expect(host.startedPanes == [.primary])
        #expect(await run(host, "lint").ok && host.startedPanes == [.primary, nil])
    }
}

private final class DetachEffects: RemoteCatalogEffects {
    var saves = 0
    func attachCommand(host: String, pane: CatalogPane, claim _: Bool) -> String { "attach \(host) \(pane.daemon)" }
    func catalogRowAdded(_: Session) {}
    func catalogRowRemoved(_: UUID) {}
    func catalogRowEnded(_: UUID) {}
    func catalogPaneNeedsAttach(_: UUID, session _: UUID) {}
    func catalogBound(_: UUID) -> Bool { true }
    func catalogStateChanged(_: RemoteCatalogMirror.State) {}
    func catalogViewStateChanged() { saves += 1 }
}

@MainActor
struct NativeControlDetachTests {
    private let host = FakeHost()
    private let effects = DetachEffects()
    private let window = NativeControl.remoteWindowID("Ubuntu")
    private let mirror: RemoteCatalogMirror
    private let store: AppStore
    private let a = UUID(), b = UUID(), workspace = UUID()

    init() {
        store = scratchStore()
        mirror = RemoteCatalogMirror(host: "Ubuntu", store: store, effects: effects, viewState: RemoteWindowViewState())
        let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")
        let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)
        let sessions = [a, b].map { id in
            let pane = CatalogPane(identity: UUID(), daemon: "agterm-\(id.uuidString)", endpoint: endpoint)
            return CatalogSession(fields: CatalogSessionFields(id: id, name: "s", parent: nil, cwd: "/srv", primary: pane.identity, axis: nil,
                                                               shown: false, lifecycle: .live), panes: [pane])
        }
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: versions)))
        _ = mirror.receive(.snapshot(CatalogSnapshot(epoch: "e1", rev: 0, catalogID: UUID(), versions: versions,
                                                      workspaces: [CatalogWorkspace(id: workspace, name: "w", sessions: sessions),
                                                                   CatalogWorkspace(id: UUID(), name: "", root: true, sessions: [])])))
        host.remotes[window] = store
        host.mirrors[window] = mirror
        host.serverWorkspaces = store.controlTree(paneForeground: { _ in nil }).workspaces
    }

    private func handle(_ cmd: Command, target: String? = nil, _ args: ControlArgs? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: cmd, target: target, args: args), host: host, version: "1.2.3")
    }

    @Test func aServerSessionDetachesAndReattachesByItsId() async {
        let detached = await handle(.sessionDetach, target: a.uuidString)
        #expect(detached.ok && detached.result?.affected == 1)
        #expect(store.session(withID: a) == nil && store.session(withID: b) != nil && effects.saves > 0)
        #expect(mirror.detachedItems.map(\.id) == [a] && host.structureChanges > 0)
        let listed = await handle(.windowList).result?.windows?.first { $0.id == window.uuidString }
        #expect(listed?.remote?.detachedSessions == [a.uuidString])

        let reattached = await handle(.sessionReattach, target: String(a.uuidString.prefix(8)))
        #expect(reattached.ok && reattached.result?.id == a.uuidString && store.session(withID: a) != nil)
        #expect(await handle(.sessionReattach, target: a.uuidString).error == "no such detached session")
    }

    @Test func aServerWorkspaceDetachesAndReattaches() async {
        #expect(await handle(.workspaceDetach, target: workspace.uuidString).ok)
        #expect(store.workspaces.contains { $0.id == workspace } == false && mirror.detachedItems.map(\.kind) == [.workspace])
        #expect(await handle(.workspaceReattach, target: workspace.uuidString).ok)
        #expect(store.workspaces.contains { $0.id == workspace })
        #expect(await handle(.workspaceDetach, target: "root", ControlArgs(window: window.uuidString)).error
            == "top-level sessions are not a workspace")
    }

    @Test func aLocalSessionIsRefusedAsOnAMac() async {
        let local = host.add("local")
        #expect(await handle(.sessionDetach, target: local.uuidString).error == "session.detach acts only on a remote window")
        #expect(await handle(.sessionDetach, ControlArgs(targets: [a.uuidString, local.uuidString])).error
            == "session.detach acts only on a remote window")
        #expect(mirror.detachedItems.isEmpty)
    }
}

@MainActor
struct NativeControlSidebarPanelTests {
    private func panel(_ cmd: agtermCore.Command, _ host: FakeHost, _ args: ControlArgs? = nil) async -> ControlResponse {
        await NativeControl.handle(ControlRequest(cmd: cmd, args: args), host: host, version: "1")
    }

    private func node(_ host: FakeHost) async -> ControlSidebarPanelNode? {
        await NativeControl.handle(ControlRequest(cmd: .tree), host: host, version: "1").result?.tree?.sidebarPanel
    }

    @Test func aPanelOpensFoldsReloadsAndClosesInTheLocalTree() async {
        let host = FakeHost()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("panel.html").path
        var args = ControlArgs()
        args.html = file
        args.height = 120
        let opened = await panel(.sidebarPanelOpen, host, args)
        #expect(opened.ok && opened.result?.pageID == host.localStore.sidebarPanel?.overlay.id.uuidString)
        #expect(await node(host)?.file == WirePath.toWire(file))
        #expect(await node(host)?.height == 120)
        #expect(await panel(.sidebarPanelCollapse, host).ok)
        #expect(await node(host)?.collapsed == true)
        #expect(await panel(.sidebarPanelExpand, host).ok)
        #expect(await node(host)?.collapsed == nil)
        #expect(await panel(.sidebarPanelReload, host).ok)
        #expect(await panel(.sidebarPanelClose, host).ok)
        #expect(await node(host) == nil)
        #expect(await panel(.sidebarPanelClose, host).error == AppStore.noSidebarPanel)
    }

    @Test func heightKeepsThePageAndTheFoldAndRefusesNoPanelOrNoPoints() async {
        let host = FakeHost()
        var height = ControlArgs()
        height.height = 90
        #expect(await panel(.sidebarPanelHeight, host, height).error == AppStore.noSidebarPanel)
        var args = ControlArgs()
        args.html = FileManager.default.temporaryDirectory.appendingPathComponent("panel.html").path
        #expect(await panel(.sidebarPanelOpen, host, args).ok)
        let page = host.localStore.sidebarPanel?.overlay.id
        #expect(await panel(.sidebarPanelCollapse, host).ok)
        #expect(await panel(.sidebarPanelHeight, host, height).ok)
        #expect(await node(host)?.height == 90)
        #expect(await node(host)?.collapsed == true)
        #expect(host.localStore.sidebarPanel?.overlay.id == page)
        height.height = 0
        #expect(await panel(.sidebarPanelHeight, host, height).error == "height must be a positive number of points")
        #expect(await panel(.sidebarPanelHeight, host).error == "height must be a positive number of points")
        #expect(await node(host)?.height == 90)
    }

    @Test func aServerWindowThatIsNotOpenTakesNoPanel() async {
        let host = FakeHost()
        let remote = NativeControl.remoteWindowID("Ubuntu")
        host.remotes[remote] = scratchStore()
        var args = ControlArgs(window: remote.uuidString)
        args.html = FileManager.default.temporaryDirectory.appendingPathComponent("panel.html").path
        #expect(await panel(.sidebarPanelOpen, host, args).error == NativeControl.serverWindowPanelRefusal)
        #expect(host.localStore.sidebarPanel == nil)
    }
}
