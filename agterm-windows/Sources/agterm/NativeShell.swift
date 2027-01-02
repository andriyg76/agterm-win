import AgtermWinKit
import AgtermWinUI
import Foundation
import Observation
import NativeShim
import WinSDK
import agtermCore

/// NativeShell is one application window: a Win32 sidebar beside the selected native terminal. A local window holds
/// local sessions started from launch profiles, each with a terminal of its own; a server window holds the catalog of the
/// agterm-server on one `remotes.conf` remote, whose sessions each keep their own attached terminals (`serverDeck`).
/// What the windows share is NativeApp's.
@MainActor
final class NativeShell {
    /// LocalSession is what runs in a session of `localStore`: the store session owns its panes, overlay and their
    /// state, as on a Mac, and this adds the windows that draw them and what only agterm-win's runtime tracks.
    @MainActor struct LocalSession {
        let stored: Session
        var id: Foundation.UUID { stored.id }
        /// fallback names the session until its program reports a title or a folder: its profile's name.
        var fallback: String
        var customName: String?
        let commandLine: String
        /// beneath is a page row's terminal, which never runs: the store keeps none for a page (upstream #1516).
        var beneath: NativeTerminal?
        var exited = false
        /// attention is a bell since the session was last in view.
        var attention = false
        /// overlayFrame and pageFrame draw the store session's program or page overlay.
        var overlayFrame: OverlayFrame?
        var pageFrame: PageOverlayFrame?
        /// textPage drives a text page's document in `pageFrame`.
        var textPage: (any TextPageDriver)?
        /// unseen, indicator, context and info are the store session's, which keeps and publishes them as on a Mac.
        var unseen: Int { stored.unseenCount }
        var indicator: AgentIndicator { stored.agentIndicator }
        var context: String? { stored.context }
        var info: SessionInfo? { stored.info }
        /// activePanes is the tree's `activePanes`: the panes still reporting work.
        var activePanes: [String] { StatusPane.allCases.filter { stored.paneActivity[$0] != nil }.map(\.rawValue) }

        var programTitle: String? {
            get { stored.oscTitle }
            nonmutating set { stored.oscTitle = newValue }
        }
        /// directory is the folder the shell last reported, decoded.
        var directory: String? {
            get { stored.currentCwd }
            nonmutating set { stored.currentCwd = newValue }
        }
        var splitTitle: String? {
            get { stored.splitTitle }
            nonmutating set { stored.splitTitle = newValue }
        }
        var splitDirectory: String? {
            get { stored.splitCwd }
            nonmutating set { stored.splitCwd = newValue }
        }
        var scratchDirectory: String? {
            get { stored.scratchCwd }
            nonmutating set { stored.scratchCwd = newValue }
        }
        /// terminal is the primary pane's, which a swap exchanges with the split's, or the one under a page row's page.
        var terminal: NativeTerminal { stored.surface as? NativeTerminal ?? beneath! }
        /// split and its terminal are the second pane, both nil without one; a hidden split keeps its shell.
        var split: NativeSplit? {
            guard stored.hasSplit else { return nil }
            return NativeSplit(axis: stored.splitAxis, ratio: stored.splitRatio ?? NativeSplit.defaultRatio, shown: stored.isSplit,
                               focused: stored.splitFocused)
        }
        var splitTerminal: NativeTerminal? { stored.splitSurface as? NativeTerminal }
        /// scratch is the session's third shell, kept while hidden; it covers the panes while `scratchShown`.
        var scratch: NativeTerminal? { stored.scratchSurface as? NativeTerminal }
        var scratchShown: Bool { stored.scratchActive }
        var allPanesBackedByZmx: Bool { terminal.backedByZmx && splitTerminal?.backedByZmx != false }
        var overlay: Overlay? {
            guard let overlayFrame, stored.programOverlayActive else { return nil }
            var state = NativeOverlay(sizePercent: stored.overlaySizePercent, wait: stored.overlayWait)
            state.hidden = stored.overlayHidden
            return Overlay(state: state, frame: overlayFrame)
        }
        var overlayExitCode: Int? { stored.overlayExitCode }
        var pageOverlay: (page: HtmlOverlay, sizePercent: Int?, hidden: Bool, frame: PageOverlayFrame)? {
            guard let pageFrame, let page = stored.htmlOverlay else { return nil }
            return (page, stored.overlaySizePercent, stored.overlayHidden, pageFrame)
        }

        /// name follows the focused pane's title and folder, as a Mac's split session's does.
        var name: String {
            // a page row is named after its page, as core's `Session.displayName` names it
            if customName == nil, stored.content == .page,
               let identity = stored.htmlOverlay?.identity.trimmingCharacters(in: .whitespaces), !identity.isEmpty { return identity }
            let inSplit = split?.focused == true && splitTerminal != nil
            // an attached row's local alias wins, then the origin's manual name (upstream #1196, #623)
            let mirrored = stored.mirroredName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let named = customName ?? (mirrored?.isEmpty == false ? mirrored : nil)
            return SessionNaming.displayName(customName: named, title: inSplit ? splitTitle : programTitle,
                                             directory: inSplit ? splitDirectory ?? directory : directory, fallback: fallback)
        }

        /// terminals are every terminal the session owns but its overlay's.
        var terminals: [NativeTerminal] { [terminal] + [splitTerminal, scratch].compactMap { $0 } }

        /// onScreen is the pane in view: a shown scratch, else the focused pane.
        var onScreen: NativeTerminal {
            switch NativePane.onScreen(split: splitTerminal == nil ? nil : split, scratchShown: scratchShown && scratch != nil) {
            case .scratch: scratch ?? terminal
            case .split: splitTerminal ?? terminal
            case .primary: terminal
            }
        }

        func pane(_ pane: NativePane) -> NativeTerminal? {
            switch pane {
            case .primary: terminal
            case .split: splitTerminal
            case .scratch: scratch
            }
        }
    }

    struct Overlay {
        var state: NativeOverlay
        let frame: OverlayFrame
        var terminal: NativeTerminal { frame.terminal }
    }

    /// ServerOverlay is a catalog session's program overlay, run on its remote through the job helper the origin handed over.
    struct ServerOverlay {
        var state: NativeOverlay
        let frame: OverlayFrame
        let job: String
        var exitCode: Int?
        var terminal: NativeTerminal { frame.terminal }
    }

    struct ServerPageOverlay {
        var page: HtmlOverlay
        var sizePercent: Int?
        var hidden: Bool
        let frame: PageOverlayFrame
        var channel: ReplicaPageServeClient?
        var offer: Int?
        var textPage: (any TextPageDriver)?
        var appliedSeq = 0
        /// presentation is what the origin sent, which Reload loads again.
        var presentation: PresentationPage?
        /// review is the page's review, which the server keeps, and the channel it goes back over.
        var review: ServerReview?
    }

    /// ServerReview is this window's copy of a review a server keeps, on its page.
    struct ServerReview {
        let bridge: ReviewWebBridge
        let replica: ReviewReplica
        let channel: PageServeClient
    }

    /// Server is an agterm-server started this launch, under its sidebar group.
    @MainActor
    final class Server {
        let remote: RemoteWindow
        let group = Foundation.UUID()
        /// bootstrapNotice is shown in the notice bar until the catalog connects or install refuses.
        var bootstrapNotice: NoticeBar.Message?
        /// attempt is the running connect, which Stop, Retry and the window closing end.
        var attempt: ConnectAttempt?
        /// retryAfterStop starts a connect again once the one Retry ended has finished.
        var retryAfterStop = false
        /// panesAwaitCatalog holds server panes that lost their link from the window's Retry until its catalog is back.
        var panesAwaitCatalog = false
        /// overdue fires when the running probe has gone `inspectDeadline` seconds without an answer.
        var overdue: DispatchWorkItem?
        /// waited is how long the running probe has gone unanswered, in whole deadlines.
        var waited: Double = 0

        init(_ remote: RemoteWindow) { self.remote = remote }

        /// state is what `window list` reads: a running connect is connecting, one that ended in an error notice is
        /// disconnected with that notice as its reason, else the catalog's own.
        var state: RemoteCatalogMirror.State {
            if attempt != nil { return .connecting }
            if let notice = bootstrapNotice, notice.severity == .error { return .disconnected(notice.text) }
            return remote.mirror.state
        }

        /// name is the window's `NativeControl.serverKey`; `remote.host` reaches the remote.
        var name: String { remote.key }
        var label: String { NativeApp.serverLabel(name) }
        var isOrigin: Bool { remote.mirror.originWindow != nil }
    }

    /// windowID is the window's library id, or a server window's `NativeControl.remoteWindowID`.
    let windowID: Foundation.UUID
    /// serverName is a server window's remote, nil for a local window.
    let serverName: String?
    /// servers is a server window's started agterm-server, empty in a local window and until it starts, so nothing runs
    /// its command before then.
    private(set) var servers: [Server] = []
    /// remotes are the names `remotes.conf` defines, each a remote that can hold a server, read again on each use.
    private var remotes: [String] { RemoteCommands.current.names }
    private var settingsURL: URL { NativeApp.settingsURL }
    var settings: NativeSettings {
        get { NativeApp.settings }
        set { NativeApp.settings = newValue }
    }
    /// localStore is a local window's tree: its workspaces and the order and grouping of `locals`; a server window's is empty.
    let localStore: AppStore
    var zmx: ZmxLaunch { NativeApp.zmx }
    var zmxClient: ZmxClient { NativeApp.zmxClient }
    var window: HWND?
    /// beforeFullscreen is the style and placement full screen replaced, nil while the window is not full screen.
    var beforeFullscreen: (style: LONG_PTR, placement: WINDOWPLACEMENT)?
    /// tintPlacement is the last Tint ▸ Show On pick, app-wide and in memory only, as on a Mac: an untinted row shows it
    /// checked and a menu color starts the row on it.
    var tintPlacement: Set<TintPart> = [.icon]
    var noticeWindow: NoticeBarWindow?
    var findBar: HWND?
    /// paletteScale is `InterfaceMetrics.scale` for the palettes' font size, which their width grows by.
    var paletteScale = 1.0
    private var findFailed = false
    private(set) var tooltip: UnsafeMutableRawPointer?
    var palette: UnsafeMutableRawPointer?
    // the open palette, what it lists, and the rows its query leaves, which Enter's index refers to
    private(set) var paletteMode: Palette.Mode? {
        didSet { if paletteMode == .attention || oldValue == .attention { invalidateTitleBar() } }
    }
    private var paletteRows: [Palette.Row] = []
    private var paletteShown: [Palette.Row] = []
    // the title bar's button under the mouse, and the one a press started on, which acts if the release is on it too
    private var hovered: TitleBar.Button?
    private var pressed: TitleBar.Button?
    private var pressedMenuTab: Int?
    private var pressedAppIcon = false
    private var appIconHighlight = false
    private var windowActive = true
    private var shownTitle = "agterm"
    /// paintedTitle is the bar's text: `shownTitle` less what Settings ▸ Interface hides.
    private var paintedTitle = "agterm"
    var locals: [LocalSession] = [] {
        didSet { syncEvents() }
    }
    /// parked are the soft-closed local sessions, their terminals hidden and running until Reopen Closed Item brings
    /// them back or the store's grace period ends them.
    private var parked: [Foundation.UUID: LocalSession] = [:]
    /// foregroundSamples is each local session's last foreground pass and zmxLeaders the Live daemons' shells it found
    /// (`NativeShell+ForegroundSample`).
    var foregroundSamples: [Foundation.UUID: ForegroundSample] = [:]
    var zmxLeaders: [String: UInt32?] = [:]
    var zmxListedAt = Date.distantPast
    /// foregroundSampledAt is when the last pass ended, foregroundPass the one running, foregroundPasses their count.
    var foregroundSampledAt = Date.distantPast
    var foregroundPass: Task<Void, Never>?
    var foregroundPasses = 0
    /// windowLoops are the foreground autosave, cancelled when the window closes.
    var windowLoops: [Task<Void, Never>] = []
    /// browserClearing is true while `browser.clear` empties the saved WebView2 profile.
    private(set) var browserClearing = false
    /// events is the `events.read` history; `syncEvents` reports what the local sessions' runtime changed.
    var events: NativeEvents { NativeApp.events }
    var hooks: NativeHooks { NativeApp.hooks }
    /// serverOverlays holds a program overlay per catalog session the presentation stream opened.
    var serverOverlays: [Foundation.UUID: ServerOverlay] = [:]
    var serverPageOverlays: [Foundation.UUID: ServerPageOverlay] = [:]
    /// closedReplicaPages are the origin ids of the last pages closed here: the close and the end of the page's channel
    /// reach the origin apart, and when the channel's end comes first a loaded page reads as lost and is offered here
    /// again, under the same id, which a new open never reuses (#994)
    var closedReplicaPages: [String] = []
    /// reviewPages are the bridges of the review pages local sessions show, by session (NativeShell+Review).
    var reviewPages: [Foundation.UUID: ReviewWebBridge] = [:]
    /// HudPanel is a session's HUD, local or on a catalog session: a disabled terminal running no program, fed
    /// `HudPainter`'s frames, so the terminal under it keeps the keyboard and the clicks.
    private struct HudPanel {
        let frame: OverlayFrame
        var spec: HudSpec
        /// body is what the panel last painted from, so a placement that changes nothing repaints nothing.
        var body: HudPainter.Body?
        var tick = 0
        var hideTask: Task<Void, Never>?
        var spinTask: Task<Void, Never>?
    }
    private var huds: [Foundation.UUID: HudPanel] = [:]
    /// phonePairing is Pair Phone's pairing while its dialogs are up.
    private var phonePairing: PhonePairingDialogs?
    let attachedPresentations = AttachedPresentations()
    let attachedPages = AttachedPages()
    let pickController = PickController()
    /// appDialogs are the Terminal-style app dialogs waiting for or shown in the window modal slot.
    let appDialogs = AppDialogQueue()
    /// closeWaiters wait for the quit question's answer.
    private var closeWaiters: [(Bool) -> Void] = []
    /// reviewsSaved is whether the closing window's review pages already saved what was typed in them (`ReviewClosing`).
    var reviewsSaved = false
    /// pickPalette is set while the palette lists a pick; it shares the palette with the session and command lists.
    var pickPalette: PendingPick?
    /// terminalClickAt is when a click into one of the window's terminals activated it (GetTickCount64), 0 once
    /// cameToFront read it: the window that click brings forward keeps the keyboard there.
    var terminalClickAt: UInt64 = 0
    /// heldSteps is how many steps the session step running now takes: more than 1 only inside `windowSteps`.
    var heldSteps = 1
    /// testStepDelay is how long a session step holds the window after it switches under the slow-session-step test hook
    static let testStepDelay = TestHooks.enabled(.slowSessionStep)
        ? DWORD(ProcessInfo.processInfo.environment["AGTERM_WIN_TEST_STEP_MS"].flatMap { Int($0) }.map { max(0, min($0, 5000)) } ?? 0) : 0
    /// headingsPalette is the markdown page whose headings the palette lists: their titles, what a pick does, and what
    /// gets the keys back when the palette closes without one
    private var headingsPalette: (titles: [String], go: (Int) -> Void, done: () -> Void)?
    /// pickSeedQuery is the query the shown pick opened with while it is unedited: its `--select` seed holds until
    /// then, since the field's own change notices arrive after the first list.
    private var pickSeedQuery: String?
    /// windowAskPanel draws the window modal slot's GUI ask, sessionAskPanel the selected session's own ask.
    var windowAskPanel: AskPanel?
    var sessionAskPanel: AskPanel?
    private var profiles: [LaunchProfile] { NativeApp.profiles }
    var selected: Foundation.UUID?
    /// ownSidebar is the sidebar drawn from SidebarLayout (#720).
    var ownSidebar: UnsafeMutableRawPointer?
    var ownSource: (roots: [SidebarRoot], rows: [SidebarRow])?
    var ownLayout: SidebarLayout?
    var ownFontSize = 13.0
    /// ownCursor is the keyboard's entry in the drawn sidebar when it is not the selected session: a workspace.
    var ownCursor: Foundation.UUID?
    /// ownRowFold counts the clicks on each drawn sidebar row, so a later click on the same row drops the fold a row click
    /// left waiting; the setting turned off drops it too.
    var ownRowFold: [Foundation.UUID: Int] = [:]
    var ownShownSelection: Foundation.UUID?
    /// ownNoReveal is the session a `session select --no-reveal` selected, which the drawn sidebar does not scroll to.
    var ownNoReveal: Foundation.UUID?
    var ownReveal: Foundation.UUID?
    /// revealHeld is the session a `session select --no-reveal` selected, whose folded groups stay folded until it moves.
    var revealHeld: Foundation.UUID?
    /// lastRowClick is the uptime of the last click on a sidebar row, which a fold-back waits out.
    var lastRowClick = -TimeInterval.infinity
    var foldGeneration = 0
    private(set) var ownRenaming: Foundation.UUID?
    /// autoFollow is Settings ▸ Agent Status ▸ Auto-follow blocked sessions for this window.
    var autoFollow = AutoFollow()
    var ownDragSource: Int64?
    var ownTyped = ""
    var ownTypedAt: UInt64 = 0
    private var pendingCreatedSession: (server: Foundation.UUID, session: Foundation.UUID, records: Bool)?
    /// navigationHistory is Back/Forward over the window's local and server sessions; userMoves is above 0 while a
    /// user's menu or key command runs, whose selection records a visit, as a Mac records by the initiating action.
    var navigationHistory = NavigationHistory()
    private(set) var userMoves = 0
    /// running is the server session the remote terminals show.
    var running: Foundation.UUID?
    /// serverOpeners are the clicks on server files waiting for a copy, for an `open` rule or a save (upstream #1465, #1472).
    let serverOpeners = ServerOpeners()
    var serverOpenersTicking = false
    /// serverDeck is every server session's terminals, by session; idleDeck shows while none is in view.
    var serverDeck: [Foundation.UUID: ServerDeckEntry] = [:]
    var idleDeck: ServerDeckEntry!
    private enum SidebarDestination: Equatable {
        case local(workspace: Foundation.UUID?)
        case server(Foundation.UUID, workspace: Foundation.UUID?)

        var isLocal: Bool {
            if case .local = self { true } else { false }
        }
    }
    // Positive tree tags address sessions. Negative tags address group rows, which take no selection.
    private(set) var tagged: [Foundation.UUID] = []
    private var sidebarGroups: [SidebarDestination] = []
    private var footerButtons: [NativeMenu.Command: HWND] = [:]
    /// footerStrip is the sidebar footer's band in the client, empty while the sidebar is hidden.
    private var footerStrip = RECT()
    /// sidebarPanelView is the page drawing the local store's sidebar panel (NativeShell+SidebarPanel).
    var sidebarPanelView: SidebarPanelView?
    private var items: [Foundation.UUID: Int64] = [:]
    /// sidebarMarks are the session rows a Ctrl or Shift click marked with the selection, all in one tree, so a drag moves
    /// them together (#662); a selection the user makes, or Esc, clears them.
    private var sidebarMarks: [Foundation.UUID] = []
    var sidebarMarksForOwnSidebar: [Foundation.UUID] { sidebarMarks }
    /// SidebarShape places a row: its id, depth in display order, kind and fold. SidebarDrawn is what the row shows.
    struct SidebarShape: Equatable, Sendable {
        let id: Foundation.UUID
        let depth: Int
        let workspace: Bool
        let expanded: Bool
    }
    struct SidebarDrawn: Equatable, Sendable {
        var title: String
        var ended: Bool
        var glyph: String?
        var rgb: UInt32
        var blink: Bool
        var info: SidebarInfoLine?
        var tintLight: UInt32
        var tintDark: UInt32
        var tintParts: Int32
        /// icon is the row's icon code point, 0 for none; iconStyle is NtSidebarEntry's icon_style.
        var icon: UInt16 = 0
        var iconStyle: Int32 = 0
        var progress: ShownProgress?
        /// tip is NtSidebarEntry's tip_text.
        var tip: String?

        /// state is the row's bar as NtSidebarEntry's progress_state takes it, 0 for none.
        var progressState: Int32 {
            switch progress?.progress.state {
            case nil: 0
            case .set: 1
            case .error: 2
            case .indeterminate: 3
            case .pause: 4
            }
        }

        /// sameButProgress is whether the rows differ in their bar alone, which redraws in place even mid-rename.
        func sameButProgress(_ other: SidebarDrawn) -> Bool {
            var other = other
            other.progress = progress
            return self == other
        }
    }
    typealias SidebarRow = SidebarReconcile.Row<SidebarShape, SidebarDrawn>
    /// SidebarRoot is a top-level row with the server whose tree it is, nil for the window's own.
    struct SidebarRoot {
        let item: SessionSidebar.Item
        let server: Server?
    }
    /// renderedRows is what the sidebar shows, nil until the first pass; rowTags line up with it.
    private(set) var renderedRows: [SidebarRow]?
    private(set) var rowTags: [Int64] = []
    private var rebuildPosted = false
    /// progressObserved lists the stores a sidebar pass is armed to watch for the next change to a shown progress report,
    /// nil when none is armed.
    private var progressObserved: Set<ObjectIdentifier>?
    /// snoozeObserved is whether a sidebar pass is armed to watch which sessions a snooze hides.
    private var snoozeObserved = false
    /// idleNoticeShown is the idle terminal's notice once `started()` replaced the restoring one; nil before.
    private var idleNoticeShown: String?
    private var catalogPosted = false
    private var sidebarSyncDeferred = false
    private var laidOutNotices: [NoticeBar.Message] = []
    /// laidOutMark is the title bar's window mark at the last layout; a server window's name arrives with its catalog.
    private var laidOutMark: WindowMark?
    var darkBrush = CreateSolidBrush(0x262525)
    var dpi: UInt32 = 96
    var version: String { NativeApp.version }
    var quick: QuickWindow? {
        get { NativeApp.quick }
        set { NativeApp.quick = newValue }
    }
    /// dashboard is the open dashboard, nil while closed; dashboardCards are its cards as last laid out, and
    /// dashboardPendingClick the clicked card whose ring shows before the click enters it.
    var dashboard: NativeControl.Dashboard?
    var dashboardCards: [DashboardCard] = []
    var dashboardPendingClick: DashboardMember?
    var dashboardPulsing = false
    let zoom = TerminalZoomController()
    /// recentSessions are the sessions most recently selected first, which the dashboard opens with.
    var recentSessions: [Foundation.UUID] = []
    /// switcher is the Ctrl+Tab recent-session switch in progress, if any.
    var switcher = SessionSwitcher()
    /// dragging is the session whose divider the mouse is moving, and the area its panes share.
    var dragging: (id: Foundation.UUID, area: NativeOverlay.Rect)?
    /// sidebarDragging moves the sidebar divider in client pixels.
    var sidebarDragging = false
    /// sidebarPanelDragging moves the sidebar panel's top edge, setting its height (NativeShell+SidebarPanel).
    var sidebarPanelDragging = false
    /// sidebarPanelDragOrigin is where a drag on the panel's edge began and the page height in points shown then.
    var sidebarPanelDragOrigin: (y: Int32, shown: Double)?
    var menuBarHighlight: Int?
    var highlightBrush = CreateSolidBrush(0x784F26)
    /// closeSessionCoalesced swallows a second Close Session chord right after one dismissed an overlay; arm64 can deliver two.
    private var closeSessionCoalesced: Date?

    init(windowID: Foundation.UUID, serverName: String?, store: AppStore) {
        self.windowID = windowID
        self.serverName = serverName
        localStore = store
        // a session a snooze newly holds says nothing on screen, as a Mac clears its delivered banners
        store.onSnoozeHeld = { id in if NativeApp.toastsReady { nt_toast_remove_group(Array(id.uuidString.utf16) + [0]) } }
        applyChrome()
    }

    /// create makes the window and its children and shows it where it last was.
    func create() {
        let instance = GetModuleHandleW(nil)
        // a server window's own class tells it apart from a local one, for UI tests and window tools
        let className = Array((serverName == nil ? "agterm-shell" : "agterm-server").utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            // a divider's double-click evens its split
            windowClass.style = UINT(CS_DBLCLKS)
            windowClass.lpfnWndProc = shellWindowProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512)) // IDC_ARROW
            windowClass.hIcon = LoadIconW(instance, UnsafePointer<WCHAR>(bitPattern: 1))
            windowClass.hbrBackground = darkBrush
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        guard let window = CreateWindowExW(0, className, Array("agterm".utf16) + [0],
                                           DWORD(WS_OVERLAPPEDWINDOW) | DWORD(WS_CLIPCHILDREN), CW_USEDEFAULT, CW_USEDEFAULT, 1300, 760,
                                           nil, nil, instance, nil) else {
            log(.error, "native shell: CreateWindowExW failed: \(GetLastError())")
            exit(1)
        }
        self.window = window
        PCDisplay.register(window)
        nt_dark_title_bar(UnsafeMutableRawPointer(window), ChromePalette.recompute(theme: NativeTerminal.theme).isDark ? 1 : 0)
        nt_window_icons(UnsafeMutableRawPointer(window))
        dpi = GetDpiForWindow(window)
        tooltip = nt_tooltip_create(UnsafeMutableRawPointer(window))
        palette = nt_palette_create(UnsafeMutableRawPointer(window), dpi)
        ownSidebar = nt_sidebar_create(UnsafeMutableRawPointer(window), dpi)
        applyInterfaceFonts(settings.appearance)
        makeSidebarFooter()
        makeNoticeBar()
        findBar = nt_find_bar_create(UnsafeMutableRawPointer(window), dpi)?.assumingMemoryBound(to: HWND__.self)
        idleDeck = makeServerDeckEntry(nil)
        PickRegistry.shared.register(windowID, controller: pickController)
        NativeStructure.wireOwners { NativeApp.shells }
        // WM_NCCALCSIZE gives the caption to the client from here on; the taller client's WM_SIZE lays out every child,
        // so they all exist by now
        SetWindowPos(window, nil, 0, 0, 0, 0, UINT(SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
        restorePlacement()
        applyGeneral()
        layout()
        if settings.placement(windowID)?.fullscreen == true { setFullscreen(true) }
    }

    /// started runs once the window is listed: a local window starts its saved sessions.
    func started() {
        restoreLocals()
        syncReviewPages()
        startForegroundAutosave()
        catalogChanged()
        showIdleNotice()
    }

    /// noSessionNotice is what a local window shows with no session in view, as upstream's detail pane does.
    static var noSessionNotice: String { L10n.t("shell.noSession") }

    /// idleNotice is what the window shows with no session in view: the snoozed count once a snooze hides every
    /// session, as a Mac's detail pane says, else a local window's `noSessionNotice` and nothing on a server window.
    private var idleNotice: String {
        let store = serverName == nil ? localStore : servers.first?.remote.store
        if let store, store.allSessionsSnoozeHidden {
            let count = store.snoozedSessions().count
            return L10n.plural("shell.snoozedNotice", count: count, ["command": String(NativeMenu.Command.goToSnoozed.title.dropLast())])
        }
        return serverName == nil ? NativeShell.noSessionNotice : ""
    }

    /// lookSample is a prompt and a `git status`, in the theme's own colors.
    static let lookSample = "\u{1b}[32mPS C:\\src\\my-project>\u{1b}[0m git status\r\nOn branch \u{1b}[36mmain\u{1b}[0m\r\n"
        + "Changes not staged for commit:\r\n  \u{1b}[31mmodified:   README.md\u{1b}[0m\r\n\r\n\u{1b}[32mPS C:\\src\\my-project>\u{1b}[0m "

    /// showLookSample puts `lookSample` on the idle terminal while the onboarding's look step is up, so a window with no
    /// session in view still shows what the step changes; false puts the idle notice back. A session in view hides the
    /// idle terminal, sample and all.
    func showLookSample(_ shown: Bool) {
        if shown { idleDeck.primary.show(sample: Self.lookSample) } else if idleNoticeShown != nil { showIdleNotice() }
    }

    /// showIdleNotice puts `idleNotice` on the idle terminal; refreshIdleNotice redraws it once shown when it changed.
    private func showIdleNotice() {
        idleNoticeShown = idleNotice
        idleDeck.primary.show(notice: idleNoticeShown ?? "")
    }

    private func refreshIdleNotice() {
        guard let shown = idleNoticeShown, shown != idleNotice else { return }
        showIdleNotice()
    }

    /// showRestoring is what a launch's window shows between its first paint and `started()`.
    func showRestoring() {
        idleDeck.primary.show(notice: L10n.t("shell.restoring"))
    }

    // MARK: agterm-server

    /// menuServers are the servers the menus offer: every remote the file defines, then any started that it no longer does.
    private var menuServers: [String] { NativeApp.remoteNames }

    // attaching and new remote sessions go into this window's own sidebar, which a server window does not have
    private var canNewRemoteSession: Bool { serverName == nil && !menuServers.isEmpty }
    private var canOpenRemoteWindow: Bool { !menuServers.isEmpty }
    private var canRecreateContainer: Bool { !(RemoteCommands.current.conf?.containerNames.isEmpty ?? true) }

    /// startedServer is `name`'s started server, in whichever window holds it.
    private func startedServer(_ name: String) -> Server? { server(name) ?? NativeApp.serverShell(name)?.server(name) }

    func server(_ name: String) -> Server? { servers.first { $0.name == name } }

    /// server(of:) is the server holding session `id`.
    func server(of id: Foundation.UUID) -> Server? { servers.first { $0.remote.session(id) != nil } }

    func agentIndicator(of id: Foundation.UUID) -> AgentIndicator? {
        hudStore(id)?.session(withID: id)?.agentIndicator
    }

    func agentStatus(of id: Foundation.UUID) -> AgentStatus? { agentIndicator(of: id)?.status }

    private func serverSession(_ id: Foundation.UUID) -> Session? { servers.lazy.compactMap { $0.remote.session(id) }.first }

    /// currentServer is where New Session on Server opens one: the selected session's server, else the first connected.
    private var currentServer: Server? {
        selected.flatMap(server(of:)) ?? servers.first { $0.remote.connected }
    }

    private var serverEntries: [NativeMenu.Server] { serverEntries(for: menuServers) }

    private func serverEntries(for names: [String]) -> [NativeMenu.Server] {
        let current = currentServer?.name
        return names.map { name in
            let started = startedServer(name)
            return NativeMenu.Server(label: name, started: started != nil, connected: started?.remote.connected == true,
                                     current: name == current, own: name == serverName)
        }
    }

    /// windowHost is what File's and the title bar's New Session start on: this PC in a local window, the window's server
    /// in a server window, never the other.
    private var windowHost: NativeMenu.Host {
        guard serverName != nil else { return .local(profiles, defaultProfile: defaultProfile) }
        let own = servers.first, connected = own?.remote.connected == true
        guard let own, let remote = own.remote.profiles else { return NativeMenu.Host(canLaunch: connected) }
        return NativeMenu.Host(profiles: remote.names, defaultProfile: remote.defaultIndex(chosen: settings.remoteDefaultProfiles[own.name]),
                               canEditProfiles: connected && remote.editorCommand != nil, canLaunch: connected)
    }

    /// elsewhere is Session ▸ New Session Elsewhere: this PC's profiles from a server window, and the other servers.
    private var elsewhere: NativeMenu.Elsewhere {
        NativeMenu.Elsewhere(localProfiles: serverName == nil ? [] : profiles.map(\.name), servers: serverEntries)
    }

    /// chosenProfile is the default picked on this PC for `server`'s remote while it still lists it; nil leaves the
    /// server's own default.
    private func chosenProfile(on server: Server) -> String? {
        guard let remote = server.remote.profiles, let chosen = settings.remoteDefaultProfiles[server.name],
              let index = remote.defaultIndex(chosen: chosen), remote.names[index].caseInsensitiveCompare(chosen) == .orderedSame
        else { return nil }
        return remote.names[index]
    }

    /// newHostSession starts profile `index` of the window's own host, as `windowHost` listed it.
    private func newHostSession(profile index: Int) {
        guard serverName != nil else {
            if profiles.indices.contains(index) { newSession(profiles[index]) }
            return
        }
        guard let server = servers.first, let names = server.remote.profiles?.names, names.indices.contains(index) else { return }
        newServerSession(on: server, shell: RemoteShellOptions(profile: names[index]))
    }

    /// setHostDefault makes profile `index` the window's host default: the setting in a local window, the remote's own
    /// entry, kept on this PC, in a server window.
    private func setHostDefault(_ index: Int) {
        if serverName == nil {
            guard profiles.indices.contains(index) else { return }
            settings.defaultProfile = profiles[index].name
        } else {
            guard let server = servers.first, let names = server.remote.profiles?.names, names.indices.contains(index) else { return }
            settings.remoteDefaultProfiles[server.name] = names[index]
        }
        saveSettings()
    }

    /// editHostProfiles edits the window's host's profiles.properties: here in its editor, on a server in a new session
    /// running the server's console editor.
    private func editHostProfiles() {
        guard serverName != nil else { return editProfiles() }
        guard let server = servers.first, server.remote.connected, let command = server.remote.profiles?.editorCommand else { return }
        newServerSession(on: server, shell: RemoteShellOptions(name: "profiles.properties", command: command))
    }

    /// startServer opens `name`'s server window, as Start agterm-server in does; a Live sessions host opens the window
    /// mirroring the one of its windows picked.
    private func startServer(_ name: String) {
        Task { @MainActor [weak self] in
            guard let self, let key = await serverKey(name, action: L10n.t("remote.action.openWindow")) else { return }
            if let refusal = NativeApp.openServerWindow(key) { present(.notice("Open Remote Window: \(refusal)")) }
        }
    }

    /// serverKey is the server window the UI opens for `name`: the remote's own, or for a Live sessions host the one
    /// mirroring its window, the picker asking which when it has several, as a Mac's picker does. nil when cancelled.
    private func serverKey(_ name: String, action: String) async -> String? {
        let hud = NativeRemoteAttachHud(host: self, session: localStore.selectedSessionID, action: action) { [weak self] in
            self?.present(.notice($0))
        }
        hud.progress(L10n.t("remote.askingWindows", ["host": name]))
        let listed = await NativeApp.liveWindows(name, requested: nil)
        switch listed {
        case .failure(let refusal):
            hud.fail(refusal.message)
            return nil
        case .success(nil):
            hud.close()
            return name
        case .success(let windows?):
            hud.close()
            let offered = RemoteOriginWindow.offered(windows)
            var requested: String?
            if offered.count > 1 {
                let items = offered.map { ControlPickItem(id: $0.id, label: $0.name) }
                guard let picked = await pick(items, prompt: L10n.t("remote.whichWindow", ["host": name]), action: action) else { return nil }
                requested = picked.id
            }
            switch RemoteOriginWindow.choose(host: name, windows: windows, requested: requested) {
            case .failure(let refusal):
                present(.notice("\(action): \(refusal.message)"))
                return nil
            case .success(let origin):
                let key = NativeControl.serverKey(name, origin: UUID(uuidString: origin.id))
                NativeApp.nameOrigin(key, origin.name)
                return key
            }
        }
    }

    /// connect starts a server window's agterm-server, installing it first when `installing`; while nothing is chosen
    /// for the name, a start that is `asking` first asks whether the server starts at launch.
    func connect(installing: Bool, asking ask: Bool, timeout: Double? = nil, claiming: Bool = false) {
        guard let name = serverName, server(name) == nil, !NativeApp.asking.contains(name) else { return }
        let origin = NativeControl.serverParts(name).origin != nil
        if !origin, ask, ServerLaunch.asks(settings.serverLaunch[name]) {
            NativeApp.asking.insert(name)
            askServerLaunch(name)
        }
        let started = Server(RemoteWindow(key: name, stateDirectory: stateDirectory, claimOnOpen: claiming,
                                          controlEventSink: events.sink(window: NativeControl.remoteWindowID(name))))
        started.remote.changed = { [weak self] in self?.setNeedsCatalogChanged() }
        started.remote.onNotification = { [weak self] id, notification in
            self?.deliver(id, title: notification.title, body: notification.body, source: notification.source == "control" ? .control : .terminal)
        }
        started.remote.onReplicaOverlay = { [weak self, weak started] id, overlay in
            guard let self, let started else { return false }
            return self.showReplicaOverlay(on: started, sessionID: id, overlay: overlay)
        }
        started.remote.onReplicaOverlayClose = { [weak self] id, change in
            self?.closeServerReplicaOverlay(id, change: change)
        }
        started.remote.onReplicaOverlayResize = { [weak self] id, change in
            self?.resizeServerReplicaOverlay(id, change: change)
        }
        started.remote.onSound = { [weak self] _, sound in
            guard let self, let name = sound.name ?? self.settings.blockedStatusSound, !name.isEmpty else { return }
            StatusSoundPlayer.shared.play(name, source: "server")
        }
        started.remote.onPaneNeedsAttach = { [weak self] identity, id in self?.serverPaneNeedsAttach(identity, session: id) }
        started.remote.onRespawns = { [weak self] id, respawns, seed in self?.applyServerRespawns(respawns, seed: seed, forSession: id) }
        started.remote.onViewed = { [weak self] id in self?.viewedServerPanes(id) ?? [] }
        started.remote.onLeadDevices = { [weak self] id in self?.syncLeadCovers(of: id) }
        started.remote.onPresentationStopped = { [weak self] id in
            self?.clearServerReplicaOverlay(id, notifyOrigin: false)
            self?.clearServerPageOverlay(id, notifyOrigin: false)
            self?.dismissReplicaAsk(ifShownFor: id)
            self?.clearBridgedHud(id)
            SessionPickBook.shared.dropReplicas(forSession: id)
        }
        started.remote.onReplicaPick = { [weak self, weak started] id, pick in
            guard let self, let started else { return false }
            return self.showReplicaPick(sessionID: id, pick: pick) { [weak started] in started?.remote.answerPresentation(id, $0) }
        }
        started.remote.onReplicaPickDismiss = { [weak self, weak started] id, ref in
            guard let self, let started else { return }
            self.dismissReplicaPick(sessionID: id, ref: ref)
        }
        started.remote.onFocusSplit = { [weak self] id in self?.serverSplitAdded(id) }
        started.remote.onReplicaHud = { [weak self, weak started] id, hud in
            guard let self, let started else { return }
            self.showReplicaHud(in: started.remote.store, sessionID: id, hud: hud)
        }
        started.remote.onReplicaAsk = { [weak self, weak started] id, ask in
            guard let self, let started else { return false }
            return self.showReplicaAsk(in: started.remote.store, sessionID: id, ask: ask) { [weak started] in
                started?.remote.answerPresentation(id, $0)
            }
        }
        started.remote.onReplicaAskDismiss = { [weak self, weak started] id, ref in
            guard let self, let started else { return }
            self.dismissReplicaAsk(in: started.remote.store, sessionID: id, ref: ref)
        }
        started.remote.onReplicaPage = { [weak self, weak started] id, page in
            guard let self, let started else { return RemotePresentationClient.pagesUnsupported }
            return self.showReplicaPage(on: started, sessionID: id, page: page)
        }
        started.remote.onReplicaPageClose = { [weak self] id, change in
            self?.closeReplicaPage(sessionID: id, change: change)
        }
        started.remote.onReplicaPageCommand = { [weak self, weak started] id, command in
            guard let self, let started else { return }
            self.applyReplicaPageCommand(on: started, sessionID: id, command: command)
        }
        installServerOpeners(started.remote)
        started.remote.onLinkRefused = { id, refusal in
            log(.warn, "native shell: the server refused a click on session [\(id)]: \(refusal.rawValue)")
            MessageBeep(UINT(MB_OK))
        }
        started.remote.store.onReplicaPageChanged = { [weak self] pageID in
            guard let self else { return }
            for (sessionID, slot) in self.serverPageOverlays where slot.page.id == pageID {
                self.reportReplicaPageState(sessionID: sessionID, local: pageID)
                return
            }
        }
        if HtmlOverlayReleases.shared.onReplicaRelease == nil {
            HtmlOverlayReleases.shared.onReplicaRelease = { local, origin in
                NativeApp.shells.forEach { $0.replicaPageReleased(local: local, origin: origin) }
            }
        }
        started.remote.store.onSnoozeHeld = localStore.onSnoozeHeld
        started.remote.store.snoozeWakeDefault = settings.notifications.effectiveSnoozeWakeMode
        servers.append(started)
        log("native shell: starting agterm-server in \(started.label)")
        // the server's pages come from a host that is often still booting: their browser starts now rather than on the first
        WebOverlayPage.prewarm(dataFolder: stateDirectory.appendingPathComponent("WebView2"))
        if running == nil { showIdleNotice() }
        catalogChanged()
        // a Live sessions host runs agterm itself: nothing to install or start there
        if origin { started.remote.start() } else { prepareAndConnect(started, forceInstall: installing, giveUpAfter: timeout) }
    }

    /// reconnect probes a server window's server again while it is not connected.
    func reconnect(timeout: Double? = nil) {
        // the probe logs in on its own; after an agent refusal only the window's Retry starts one
        guard let server = servers.first, !server.remote.connected, !server.remote.logins.paused else { return }
        if server.isOrigin { server.remote.start() } else { prepareAndConnect(server, forceInstall: false, giveUpAfter: timeout) }
    }

    private func showAbout() {
        let channel = NativeUpdates.shared.channel, offered = NativeUpdates.shared.offeredVersion, info = appBuildInfo(serverVersion: version)
        let details = info.aboutDetails(channel: channel, offered: offered), update = offered.map { WindowsUpdates.aboutButton(version: $0) }
        let links = info.aboutLinks(licensesFolder: licensesFolder(), channel: channel)
        guard shownDialogStyle == .classic else {
            // the terminal style draws no icon: the version lines and a row of link buttons
            let about = AppDialog(caption: L10n.t("shell.aboutCaption"), title: info.aboutTitle, message: details,
                                  buttons: (update.map { [ControlAskButton(id: "update", label: $0)] } ?? []) + [ControlAskButton(id: "close", label: L10n.t("common.close"))],
                                  defaultID: "close", cancelID: "close", links: links.map { AppDialog.Link(label: $0.label, target: $0.target) })
            return present(about) { if $0.buttonID == "update" { NativeUpdates.shared.checkFromMenu() } }
        }
        let labels = links.map { Array($0.label.utf16) + [0] }, targets = links.map { Array($0.target.utf16) + [0] }
        let action: [UInt16]? = update.map { Array($0.utf16) + [0] }
        let picked = withWideStrings(labels) { labels in
            withWideStrings(targets) { targets in
                (action ?? []).withUnsafeBufferPointer { action in
                    nt_about_card(UnsafeMutableRawPointer(window), Array(L10n.t("shell.aboutCaption").utf16) + [0], Array(info.aboutTitle.utf16) + [0],
                                  Array(details.utf16) + [0], labels, targets, Int32(links.count), update == nil ? nil : action.baseAddress,
                                  Array(L10n.t("common.close").utf16) + [0])
                }
            }
        }
        if picked == 1 { NativeUpdates.shared.checkFromMenu() }
    }

    private func askServerLaunch(_ name: String) {
        let question = ServerLaunch.question(server: name)
        let answers = ServerLaunch.Answer.allCases
        let dialog = AppDialog(title: question.title, message: question.text,
                               buttons: answers.map { ControlAskButton(id: "\($0)", label: $0.title) })
        present(dialog) { [self] picked in
            let answer = answers.first { "\($0)" == picked.buttonID } ?? .notNow
            settings.serverLaunch[name] = ServerLaunch.choice(after: answer)
            saveSettings()
            log("native shell: agterm-server on \(name) at launch: \(answer)")
            NativeApp.asking.remove(name)
        }
    }

    nonisolated static let inspectDeadline = TestHooks.deadline(30)

    /// prepareAndConnect probes agterm-server on the remote, installs or starts it when needed, then opens the catalog
    /// stream. A call while one runs for the same remote is dropped; its source line is logged. A probe unanswered for
    /// `giveUpAfter` seconds ends the connect, as agtermctl asks; without one it asks whether to keep waiting, since ssh
    /// may be waiting on a passphrase prompt the user has yet to answer.
    private func prepareAndConnect(_ server: Server, forceInstall: Bool, giveUpAfter: Double? = nil, line: Int = #line) {
        guard NativeApp.ensuring.insert(server.name).inserted else {
            return log("remote ensure \(server.name): one is running, skipped the one from NativeShell.swift:\(line)")
        }
        server.bootstrapNotice = NoticeBar.Message(source: server.name, text: L10n.t("remote.checking", ["host": server.label]), severity: .progress)
        server.waited = 0
        let attempt = ConnectAttempt()
        server.attempt = attempt
        layout()
        let host = { var host = server.remote.host; host.attempt = attempt; return host }()
        let label = server.label
        let policy = settings.general.serverUpdatePolicy
        DispatchQueue.global().async {
            let finish: (NoticeBar.Message?) -> Void = { notice in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        NativeApp.ensuring.remove(host.name)
                        attempt.settle()
                        if server.attempt === attempt {
                            server.attempt = nil
                            server.overdue?.cancel()
                        }
                        let owner = NativeApp.serverShell(host.name)
                        if let ended = attempt.reason {
                            log(.warn, "remote ensure \(host.name): ended, \(ended)\(attempt.details)")
                            server.bootstrapNotice = NoticeBar.Message(source: host.name, text: "\(label): \(ended)\(attempt.details)",
                                                                       severity: .error, actions: [.retry, .editRemotes, .openLog])
                            owner?.layout()
                            if server.retryAfterStop {
                                server.retryAfterStop = false
                                owner?.prepareAndConnect(server, forceInstall: false)
                            }
                            return
                        }
                        server.bootstrapNotice = notice
                        owner?.layout()
                        owner?.catalogChanged()
                        server.remote.start()
                    }
                }
            }
            let release: (version: String, checksums: String)
            do {
                release = try serverRelease()
            } catch {
                log(.warn, "server release info unavailable: \(error)")
                finish(NoticeBar.Message(source: host.name, text: "\(label): this build cannot download agterm-server (\(error)). "
                                         + "Install from a release build or run install.sh there.", severity: .error, actions: [.openLog]))
                return
            }
            if forceInstall {
                finish(Self.installWithRetries(host: host, label: label, shipped: release.version))
                return
            }
            // upstream has no such step (a Mac user starts the server); the deadline keeps a hung ssh from spinning unseen
            let inspection = host.inspect {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { NativeApp.serverShell(host.name)?.armOverdue(server, attempt, giveUpAfter: giveUpAfter) }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { NativeApp.serverShell(host.name)?.probeAnswered(server, attempt) } }
            log("remote inspect \(host.name): \(inspection.health) — \(inspection.detail)")
            if attempt.reason != nil { return finish(nil) }
            let action = WSLServerEnsure.plan(health: inspection.health, expectedVersion: release.version, policy: policy)
            log("remote ensure \(host.name): \(action)")
            Self.carryOut(action, host: host, label: label, shipped: release.version, finish: finish)
        }
    }

    /// armOverdue starts the probe's deadline: past `giveUpAfter` the connect ends; without it, past `inspectDeadline` the
    /// notice asks whether to keep waiting.
    private func armOverdue(_ server: Server, _ attempt: ConnectAttempt, giveUpAfter: Double?) {
        guard server.attempt === attempt else { return }
        let seconds = giveUpAfter ?? Self.inspectDeadline
        let check = DispatchWorkItem { [weak server] in
            MainActor.assumeIsolated {
                guard let server, server.attempt === attempt, attempt.reason == nil else { return }
                guard giveUpAfter == nil else { return attempt.end("did not answer within \(Int(seconds)) s") }
                server.waited += seconds
                log(.warn, "remote ensure \(server.name): no answer for \(Int(server.waited)) s")
                server.bootstrapNotice = NoticeBar.Message(source: server.name, text: L10n.t("remote.notAnswered", ["host": server.label, "seconds": "\(Int(server.waited))"]),
                                                           severity: .progress, actions: [.keepWaiting, .stop, .openLog])
                NativeApp.serverShell(server.name)?.layout()
            }
        }
        server.overdue?.cancel()
        server.overdue = check
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: check)
    }

    /// probeAnswered stops the probe's deadline and takes back a keep-waiting question it no longer needs.
    private func probeAnswered(_ server: Server, _ attempt: ConnectAttempt) {
        guard server.attempt === attempt else { return }
        server.overdue?.cancel()
        server.waited = 0
        guard server.bootstrapNotice?.actions.contains(.keepWaiting) == true else { return }
        server.bootstrapNotice = NoticeBar.Message(source: server.name, text: L10n.t("remote.checking", ["host": server.label]), severity: .progress)
        layout()
    }

    /// carryOut runs the step `WSLServerEnsure.plan` chose; a version question asks in the server's window first.
    nonisolated private static func carryOut(_ action: WSLServerEnsureAction, host: RemoteHost, label: String, shipped: String,
                                             finish: @escaping (NoticeBar.Message?) -> Void) {
        switch action {
        case .connect:
            finish(nil)
        case .startServiceThenConnect:
            Self.awaitUserManager(host, label: label)
            Self.dispatchNotice(host.name, L10n.t("remote.startingServer", ["host": label]), .progress)
            let start = host.startService()
            if start.ok {
                finish(nil)
            } else {
                log(.warn, "remote start service failed: \(start.message)")
                carryOut(.askInstall(ServerInstallQuestion(found: "agterm-server did not start (\(start.message))", expected: shipped)),
                         host: host, label: label, shipped: shipped, finish: finish)
            }
        case .install(let reason):
            finish(Self.installWithRetries(host: host, label: label, shipped: shipped, preamble: reason))
        case .refuse(let reason):
            finish(NoticeBar.Message(source: host.name, text: "\(label): \(reason)", severity: .error, actions: [.retry, .editRemotes, .openLog]))
        case .askTerminal(let serverInstalled):
            Self.dispatchNotice(host.name, WSLServerEnsure.summarize(action: action, label: label), .progress)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let answered: (Bool?) -> Void = { start in
                        DispatchQueue.global().async {
                            switch start {
                            case true?:
                                carryOut(serverInstalled ? .startServiceThenConnect
                                            : .askInstall(ServerInstallQuestion(found: L10n.t("server.notInstalled"), expected: shipped)),
                                         host: host, label: label, shipped: shipped, finish: finish)
                            case false?:
                                finish(Self.waitForTerminal(host, label: label))
                            case nil:
                                finish(NoticeBar.Message(source: host.name, text: WSLServerEnsure.summarize(action: action, label: label),
                                                         severity: .error, actions: [.retry, .openLog]))
                            }
                        }
                    }
                    guard let owner = NativeApp.serverShell(host.name) else { return answered(nil) }
                    owner.present(TerminalQuestion.dialog(label: label)) { answer in
                        let start = TerminalQuestion.start(answer)
                        log(.warn, "native shell: agterm-linux stopped on \(host.name): " + (start.map { $0 ? "start agterm-server" : "wait" } ?? "no answer"))
                        answered(start)
                    }
                }
            }
        case .askVersion(let question):
            Self.dispatchNotice(host.name, WSLServerEnsure.summarize(action: action, label: label), .progress)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let answered: (Bool) -> Void = { update in
                        DispatchQueue.global().async { carryOut(question.action(update: update), host: host, label: label, shipped: shipped, finish: finish) }
                    }
                    guard let owner = NativeApp.serverShell(host.name) else { return answered(false) }
                    owner.present(question.dialog(label: label)) { answer in
                        let reply = ServerVersionQuestion.answer(answer)
                        if let reply { owner.setServerUpdates(reply.policy) }
                        log("native shell: agterm-server \(question.installed) on \(host.name), this build \(question.expected): "
                            + (reply.map { "\($0.update ? "update" : "keep"), from now on \($0.policy.rawValue)" } ?? "no answer, keep"))
                        answered(reply?.update == true)
                    }
                }
            }
        case .askInstall(let question):
            Self.dispatchNotice(host.name, WSLServerEnsure.summarize(action: action, label: label), .progress)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let answered: (AppDialog.Answer) -> Void = { answer in
                        DispatchQueue.global().async { carryOut(question.action(answer), host: host, label: label, shipped: shipped, finish: finish) }
                    }
                    guard let owner = NativeApp.serverShell(host.name) else { return answered(AppDialog.Answer(buttonID: nil)) }
                    owner.present(question.dialog(label: label)) { answer in
                        log("native shell: \(question.found) on \(host.name): \(answer.buttonID ?? "no answer")")
                        answered(answer)
                    }
                }
            }
        }
    }

    /// waitForTerminal polls the remote until agterm-linux answers, showing the wait, up to `TerminalQuestion.wait`.
    nonisolated private static func waitForTerminal(_ host: RemoteHost, label: String) -> NoticeBar.Message? {
        let started = Date()
        while Date().timeIntervalSince(started) < TerminalQuestion.wait {
            if host.inspect().health == .terminalRunning { return nil }
            dispatchNotice(host.name, TerminalQuestion.waitingText(label: label, seconds: Int(Date().timeIntervalSince(started))), .progress)
            Thread.sleep(forTimeInterval: 1)
        }
        return NoticeBar.Message(source: host.name, text: "\(label): agterm-linux did not start within \(Int(TerminalQuestion.wait)) s",
                                 severity: .error, actions: [.retry, .openLog])
    }

    /// awaitUserManager waits for a just-booted distribution's systemd user manager, showing the wait, and gives up quietly
    /// when it stays down or hides its bus: the start or install after it then reports that. A hidden bus is first handed
    /// to the installed server's heal, once.
    @discardableResult
    nonisolated private static func awaitUserManager(_ host: RemoteHost, label: String) -> UserManagerState {
        let started = Date()
        var hiddenSince: Date?
        var healed = false
        while true {
            let state = host.userManager()
            if state == .busHidden, !healed {
                healed = true
                dispatchNotice(host.name, WSLServerEnsure.healingText(label: label), .progress)
                let after = host.healUserManager()
                log("remote \(host.name): heal-user-manager left the systemd user manager \(after)")
                if after == .ready { continue }
            }
            let now = Date()
            if state == .busHidden { hiddenSince = hiddenSince ?? now } else { hiddenSince = nil }
            let elapsed = now.timeIntervalSince(started)
            guard WSLServerEnsure.waitsForUserManager(state, elapsed: elapsed, hiddenFor: hiddenSince.map { now.timeIntervalSince($0) } ?? 0) else {
                log("remote \(host.name): systemd user manager \(state) after \(Int(elapsed)) s")
                return state
            }
            dispatchNotice(host.name, WSLServerEnsure.waitingText(label: label, seconds: Int(elapsed)), .progress)
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// installWithRetries runs the install after the user manager answers, and again while it fails in a way another
    /// attempt can fix, up to `WSLServerEnsure.installAttempts`. A hidden bus is not one: an install.sh predating exit 4
    /// fails there with 1, so the failure is reported as exit 4, whose notice offers Restart WSL.
    nonisolated private static func installWithRetries(host: RemoteHost, label: String, shipped: String, preamble: String? = nil) -> NoticeBar.Message? {
        var notice: NoticeBar.Message?
        for attempt in 1...WSLServerEnsure.installAttempts {
            let manager = awaitUserManager(host, label: label)
            notice = runServerInstall(host: host, label: label, preamble: attempt == 1 ? preamble : WSLServerEnsure.retryText(attempt: attempt))
            guard WSLServerEnsure.retriesInstall(notice, manager: manager) else { break }
            if WSLServerEnsure.installedDespiteFailure(host.inspect().health, installing: shipped) {
                log(.warn, "server install on \(host.name): exited with a failure, but agterm-server \(shipped) answers")
                return nil
            }
            if manager == .busHidden {
                return WSLServerEnsure.installNotice(exitCode: 4, error: nil, label: label, source: host.name)
            }
            log(.warn, "server install on \(host.name): attempt \(attempt) failed")
        }
        return notice
    }

    /// runServerInstall runs `agtermctl server install <name>`, the one install, showing each line it prints in the notice
    /// bar. agtermctl finds the same `remotes.conf` through the `AGTERM_STATE_DIR` main.swift exports.
    nonisolated private static func runServerInstall(host: RemoteHost, label: String, preamble: String? = nil) -> NoticeBar.Message? {
        if let preamble { dispatchNotice(host.name, "\(label): \(preamble)", .progress) }
        let ctl = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
            .appendingPathComponent("agtermctl.exe").path
        let install: HiddenProcess
        do {
            // the app has decided by now: a question answered, the setting applied, or an explicit install
            install = try HiddenProcess(commandLine: RemoteHost.commandLine([ctl, "server", "install", host.name, "--if-different", "replace"]),
                                        captureErrors: true)
        } catch {
            log(.warn, "server install failed: \(error)")
            return WSLServerEnsure.installNotice(exitCode: 1, error: String(describing: error), label: label, source: host.name)
        }
        if let attempt = host.attempt, !attempt.add(install, command: "agtermctl server install \(host.name)") { install.terminate() }
        defer { host.attempt?.remove(install) }
        install.closeInput()
        var pending = Data()
        while case let chunk = install.read(), !chunk.isEmpty {
            pending += chunk
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: pending[..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                pending = Data(pending[pending.index(after: end)...])
                guard !line.isEmpty else { continue }
                log("server install: \(line)")
                dispatchNotice(host.name, "\(label): \(line)", .progress)
            }
        }
        let errors = String(decoding: install.readErrorsToEnd(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        host.attempt?.note(errors)
        install.waitUntilExit()
        let code = install.terminationStatus
        let installed = code == 0 || code == 3 || code == 4
        log(.outcome(installed), installed ? "server install exited \(code)" : "server install failed (exit \(code)): \(errors)")
        // ArgumentParser prefixes a thrown error; the notice names the failure itself
        let reason = errors.hasPrefix("Error: ") ? String(errors.dropFirst("Error: ".count)) : errors
        return WSLServerEnsure.installNotice(exitCode: code, error: installed || reason.isEmpty ? nil : reason, label: label,
                                             source: host.name)
    }

    nonisolated private static func dispatchNotice(_ name: String, _ text: String, _ severity: NoticeBar.Severity) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let owner = NativeApp.serverShell(name), let server = owner.server(name) else { return }
                server.bootstrapNotice = NoticeBar.Message(source: name, text: text, severity: severity)
                owner.layout()
            }
        }
    }

    func makeTerminal() -> NativeTerminal {
        let terminal = NativeTerminal(parent: window, points: terminalPoints)
        terminal.onWindowCommand = { [unowned self] in windowCommand($0) }
        terminal.onWindowSteps = { [unowned self] in windowSteps($0, $1) }
        terminal.onFontSize = { [unowned self] in setFontSize($0) }
        wirePaste(terminal)
        terminal.setDPI(dpi)
        return terminal
    }

    /// wirePaste points `terminal`'s paste at the host its program runs on and at the panel over its row.
    func wirePaste(_ terminal: NativeTerminal) {
        terminal.pasteOrigin = { [unowned self, unowned terminal] in pasteOrigin(terminal) }
        terminal.inputRefusal = { [unowned self, unowned terminal] in disconnectedRefusal(terminal) }
        terminal.pasteRelay = { [unowned self, unowned terminal] in
            guard let id = paneOrigin(terminal)?.session else { return nil }
            return (server(of: id)?.remote.session(id) ?? local(id)?.stored)?.relayWindow
        }
        terminal.pasteHud = { [unowned self, unowned terminal] in
            NativeRemoteAttachHud.paste(host: self, session: paneOrigin(terminal)?.session) { [weak self] in
                self?.present(.notice($0))
            }
        }
    }

    /// pasteOrigin is the host `terminal`'s program runs on: a server session's agterm-server, an attached row's origin for
    /// the panes it attaches there, nil for this PC.
    private func pasteOrigin(_ terminal: NativeTerminal) -> String? {
        guard let (id, pane) = paneOrigin(terminal) else { return serverName }
        if let server = server(of: id) { return server.name }
        guard let stored = local(id)?.stored, let host = stored.remoteHost else { return serverName }
        return pane != .scratch || stored.originScratch != nil ? host : nil
    }

    // MARK: settings

    func setFontSize(_ points: Float) {
        settings.fontPoints = points
        shown.points = terminalPoints
        allTerminals.forEach { $0.setFontSize(shown.points) }
        saveSettings()
    }

    /// terminalPoints is the size terminals draw at: the chosen one, or ghostty.conf's in place of the default.
    var terminalPoints: Float { TerminalAppearance.points(settings.fontPoints) }

    /// reloadConfig reads ghostty.conf again and redraws every terminal with it, saying what it found wrong unless
    /// `quiet`; it returns how many problems it found.
    @discardableResult
    func reloadConfig(quiet: Bool = false) -> Int {
        TerminalAppearance.config = GhosttyConfig.load(configDirectory: Keys.configDirectory,
                                                       inheritGlobal: settings.general.inheritsGlobalGhosttyConfig, home: Keys.home)
        let diagnostics = TerminalAppearance.config.diagnostics
        log(.outcome(diagnostics.isEmpty), "ghostty.conf: \(diagnostics.count) diagnostic(s)")
        var values = shown
        values.points = terminalPoints
        let refit = TerminalAppearance.use(values.appearance)
        applyChrome()
        for terminal in allTerminals {
            terminal.applyTheme()
            if refit { terminal.applyFontFamily() }
            terminal.setFontSize(values.points)
        }
        shown = values
        // only new reports are dropped while it is off; the shown ones would stay until they expire
        if !TerminalAppearance.config.progressStyle {
            ([localStore] + servers.map(\.remote.store)).forEach { $0.clearAllProgress(reason: .disabled) }
        }
        if !quiet, !diagnostics.isEmpty {
            let lines = diagnostics.prefix(12).map(KeyMappingSettings.diagnosticLine)
            let path = GhosttyConfig.path(configDirectory: Keys.configDirectory).path
            let text = "\(path)\n\n" + lines.joined(separator: "\n") + (diagnostics.count > 12 ? "\n\u{2026}" : "")
            present(.notice(text, caption: "agterm ghostty.conf"))
        }
        return diagnostics.count
    }

    /// editGhosttyConfig opens ghostty.conf as Edit Keymap opens keymap.conf, writing the commented starter first;
    /// Reload Config applies it.
    private func editGhosttyConfig() {
        let file = GhosttyConfig.path(configDirectory: Keys.configDirectory)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: Keys.configDirectory, withIntermediateDirectories: true)
            try? Data(GhosttyConfig.starter.utf8).write(to: file)
        }
        Self.openInEditor(file, owner: window)
    }

    /// editHooks opens hooks.conf as Edit ghostty.conf opens its file, writing the commented starter first; Reload Hooks
    /// applies it.
    private func editHooks() {
        hooks.ensureStarter()
        Self.openInEditor(hooks.path, owner: window)
    }

    /// reloadHooks reads hooks.conf again and says what it found wrong, as Reload Config does.
    private func reloadHooks() {
        let count = hooks.reload()
        log(.outcome(count == 0), "hooks: \(count) diagnostic(s), \(hooks.list().hooks.count) hook(s)")
        let diagnostics = hooks.diagnostics
        guard !diagnostics.isEmpty else { return }
        let lines = diagnostics.prefix(12).map(KeyMappingSettings.diagnosticLine)
        let text = "\(hooks.path.path)\n\n" + lines.joined(separator: "\n") + (diagnostics.count > 12 ? "\n\u{2026}" : "")
        present(.notice(text, caption: "agterm hooks.conf"))
    }

    /// reportHookFailure banners a hook's failure once, as a Mac's HookController does, until it runs cleanly or reloads.
    func reportHookFailure(_ entry: HookEntry, detail: String) {
        guard toastsReady, settings.notifications.banners else { return }
        let xml = NotificationRules.toast(title: "Hook \(entry.kind.rawValue) failed", body: detail, session: "agterm", sound: false)
        _ = nt_toast_show(Array(xml.utf16) + [0], Array("hooks".utf16) + [0], Array("agterm-hooks".utf16) + [0])
    }

    // what the terminals draw with now: the saved appearance, or Settings' preview while it is open
    private lazy var shown = SettingsWindow.Values(appearance: settings.appearance, points: terminalPoints,
                                                    notifications: settings.notifications, general: settings.general)

    /// previewDensity is the onboarding's sidebar density on trial, nil for the kept one.
    var previewDensity: SidebarDensity?

    /// previewLook shows `look` in this window without keeping it, as Settings' preview does; nil shows the kept settings.
    func previewLook(_ look: OnboardingLook?) {
        previewDensity = look?.density
        applyAppearance(.init(appearance: look?.appearance ?? settings.appearance, points: look?.points ?? settings.fontPoints,
                              notifications: settings.notifications, general: settings.general))
        applySidebarDensity()
        layout()
        invalidateTitleBar()
    }

    /// applyAppearance draws every terminal with `values`, without saving them.
    private func applyAppearance(_ values: SettingsWindow.Values) {
        let refit = TerminalAppearance.use(values.appearance)
        applyChrome()
        applyInterfaceFonts(values.appearance)
        for terminal in allTerminals {
            terminal.applyTheme()
            if refit { terminal.applyFontFamily() }
            if values.points != shown.points { terminal.setFontSize(values.points) }
        }
        shown = values
        applyPaneMute()
    }

    // the sessions a floating overlay is up over, as placeOverlays last found them
    private var paneBackdrops: Set<Foundation.UUID> = []

    /// applyPaneMute washes the unfocused pane of every shown split and each pane behind a floating overlay, by Settings ▸
    /// Appearance's Inactive pane and backdrop mute as shown now (agtermCore `PaneMute`, a Mac's `paneDim` and
    /// `backdropWash`). A zoomed pane and the dashboard's cards are alone on screen, so they stay clear.
    func applyPaneMute() {
        let strength = shown.appearance.inactivePaneMuteStrength
        func mute(_ terminals: (primary: NativeTerminal, split: NativeTerminal?, scratch: NativeTerminal?), of id: Foundation.UUID,
                  split: NativeSplit?) {
            let alone = dashboard != nil || zoomSurface(of: id) != nil
            let splitShown = !alone && split?.shown == true, backdrop = !alone && paneBackdrops.contains(id)
            let opacity = { (focused: Bool) in PaneMute.opacity(strength: strength, splitShown: splitShown, focused: focused, backdrop: backdrop) }
            terminals.primary.mute = opacity(split?.focused != true)
            terminals.split?.mute = opacity(split?.focused == true)
            terminals.scratch?.mute = PaneMute.opacity(strength: strength, splitShown: false, focused: true, backdrop: backdrop)
        }
        for session in locals {
            mute((session.terminal, session.splitTerminal, session.scratch), of: session.id, split: session.splitTerminal == nil ? nil : session.split)
        }
        for (id, entry) in serverDeck { mute((entry.primary, entry.split, entry.scratch), of: id, split: serverSplit(of: id)) }
    }

    /// applyInterfaceFonts sizes the sidebar's text and rows and the palettes' text, rows and width, by macOS's rules.
    private func applyInterfaceFonts(_ appearance: Appearance) {
        let sidebar = appearance.effectiveSidebarFontSize
        applySidebarMetrics(fontSize: sidebar)
        let metrics = InterfaceMetrics(fontSize: appearance.effectiveInterfaceFontSize)
        paletteScale = metrics.scale
        if let palette {
            nt_palette_set_metrics(palette, metrics.base, metrics.secondary, metrics.shortcut, metrics.scale)
            if nt_palette_visible(palette) != 0 { placePalette() }
        }
    }

    func showSettings(tab: SettingsTab = .general) {
        let listed = ServerLaunch.listed(available: remotes, choices: settings.serverLaunch)
        let openedPoints = terminalPoints
        let openedSshLinks = SshLinkHandler.state != .off
        let openedDefaultTerminal = DefaultTerminal.state == .agterm
        SettingsWindow.clearWebData = { [unowned self] in
            // Settings names the pages to close, not the core's `persistent`, a word someone who chose shared never saw
            let open = PageOverlayFrame.savedStorePages
            guard open == 0 || browserClearing else { return L10n.plural("settings.system.closePagesFirst", count: open) }
            return await clearBrowser()
        }
        SettingsWindow.show(owner: window, values: .init(appearance: settings.appearance, points: openedPoints,
                                                         notifications: settings.notifications, general: settings.general,
                                                         interface: settings.interface, agentStatus: settings.agentStatus, keyMapping: settings.keyMapping,
                                                         blockedStatusSound: settings.blockedStatusSound,
                                                         serverAtLaunch: Set(ServerLaunch.atLaunch(settings.serverLaunch)),
                                                         phoneIdleMinutes: settings.effectivePhoneIdleMinutes, pairingSshd: settings.pairingSshd,
                                                         phonesUseTheme: settings.phonesUseTheme == true,
                                                         liveUnavailable: zmx.decision.requested == .live ? zmx.decision.liveUnavailableReason : nil,
                                                         unreadableSettings: NativeApp.settingsUnreadable ? settingsURL.lastPathComponent : nil,
                                                         sshLinks: openedSshLinks, wslDistributions: WSLRegistry.distributionNames(),
                                                         sshRemotes: remotes.filter(SshRunner.isRemote), defaultTerminal: openedDefaultTerminal),
                            themes: TerminalAppearance.themes.catalog.names, fonts: TerminalAppearance.monospaceFonts,
                            distributions: listed, tab: tab,
                            preview: { [unowned self] in applyAppearance($0) },
                            finish: { [unowned self] kept in
                                guard let kept else { return }
                                settings.appearance = kept.appearance
                                applyInterfaceFonts(kept.appearance)
                                // a size left as shown keeps ghostty.conf's in place of the default
                                if kept.points != openedPoints { settings.fontPoints = kept.points }
                                let inherits = settings.general.inheritsGlobalGhosttyConfig
                                settings.notifications = kept.notifications
                                settings.blockedStatusSound = kept.blockedStatusSound
                                settings.phoneIdleMinutes = kept.phoneIdleMinutes
                                settings.pairingSshd = kept.pairingSshd
                                settings.phonesUseTheme = kept.phonesUseTheme ? true : nil
                                let relanguage = kept.general.language != settings.general.language
                                settings.general = kept.general
                                if relanguage { useLocale(settings.general.language) }
                                // Settings ▸ SSH registers agterm for ssh:// links or takes it off (#909)
                                if kept.sshLinks != openedSshLinks, SshLinkHandler.state != .packaged {
                                    if kept.sshLinks { SshLinkHandler.register() } else { SshLinkHandler.unregister() }
                                }
                                // and makes agterm Windows' default terminal or gives the choice back (#908)
                                if kept.defaultTerminal != openedDefaultTerminal, DefaultTerminal.state.canChoose {
                                    if kept.defaultTerminal { DefaultTerminal.register() } else { DefaultTerminal.unregister() }
                                }
                                // turning Active window only on shows this window's sidebar and hides the others', as on a Mac
                                if kept.interface.activeWindowOnly, !settings.interface.activeWindowOnly { settings.sidebarVisible = true }
                                settings.interface = kept.interface
                                nt_set_app_icon(appIcon.group)
                                settings.agentStatus = kept.agentStatus
                                applySidebarDensity()
                                if kept.keyMapping.terminalInputSource != settings.keyMapping.terminalInputSource
                                    || kept.keyMapping.inputSourceMode != settings.keyMapping.inputSourceMode {
                                    settings.keyMapping.terminalInputSource = kept.keyMapping.terminalInputSource
                                    settings.keyMapping.inputSourceMode = kept.keyMapping.inputSourceMode
                                    InputLayoutLock.use(kept.keyMapping.terminalInputSource, mode: kept.keyMapping.effectiveInputSourceMode)
                                }
                                let moved = kept.keyMapping.configDirectory != settings.keyMapping.configDirectory
                                settings.keyMapping.configDirectory = kept.keyMapping.configDirectory
                                settings.serverLaunch = ServerLaunch.choices(settings.serverLaunch, checked: kept.serverAtLaunch, listed: listed)
                                applyGeneral()
                                if kept.restorePicked, !NativeApp.recoverSettings() {
                                    present(.notice("Settings were not saved: agterm could not back up \(settingsURL.path).", caption: "Settings"))
                                }
                                saveSettings()
                                NativeOrigin.shared.publishAppearance()
                                if moved {
                                    Keys.move(to: Keys.directory(settings.keyMapping))
                                    hooks.reload()
                                }
                                if moved || settings.general.inheritsGlobalGhosttyConfig != inherits { reloadConfig(quiet: true) }
                                rebuild()
                                layout()
                                updateTips()
                                titleChanged()
                                invalidateTitleBar()
                                NativeApp.settingsChanged(from: self)
                            })
    }

    /// settingsApplied shows the settings another window's Settings kept.
    func settingsApplied() {
        applyAppearance(.init(appearance: settings.appearance, points: settings.fontPoints, notifications: settings.notifications,
                              general: settings.general))
        applyGeneral()
        applySidebarDensity()
        rebuild()
        layout()
        updateTips()
        titleChanged()
        invalidateTitleBar()
    }

    /// applySidebarDensity sizes the sidebar's rows for Settings ▸ Appearance ▸ Sidebar density.
    func applySidebarDensity() { applySidebarMetrics(fontSize: shown.appearance.effectiveSidebarFontSize) }

    /// applySidebarMetrics gives the sidebar its text size and macOS's row for it and the density.
    private func applySidebarMetrics(fontSize: Double) {
        ownFontSize = fontSize
        if ownSidebar != nil { pushOwnSidebar() }
    }

    /// systemAppearanceChanged follows Windows switching between light and dark mode.
    fileprivate func systemAppearanceChanged() {
        guard shown.appearance.followsSystem else { return }
        applyAppearance(shown)
    }

    /// restorePlacement shows the window where it last was, or where Windows put it when that rectangle is on no monitor
    /// now, fitted inside its monitor's work area either way.
    private func restorePlacement() {
        var current = RECT()
        GetWindowRect(window, &current)
        // CreateWindowExW's default size is in pixels; a first launch on a scaled monitor gets the same size in DIPs
        let scale = Int32(GetDpiForWindow(window))
        current.right = current.left + MulDiv(current.right - current.left, scale, 96)
        current.bottom = current.top + MulDiv(current.bottom - current.top, scale, 96)
        let saved = settings.placement(windowID)
        var rect = saved.map { RECT(left: $0.frame.left, top: $0.frame.top, right: $0.frame.right, bottom: $0.frame.bottom) } ?? current
        if MonitorFromRect(&rect, DWORD(MONITOR_DEFAULTTONULL)) == nil { rect = current }
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        if GetMonitorInfoW(MonitorFromRect(&rect, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) {
            let work = monitor.rcWork
            let fitted = NativeSettings.Frame(left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom)
                .fitted(in: .init(left: work.left, top: work.top, right: work.right, bottom: work.bottom))
            rect = RECT(left: fitted.left, top: fitted.top, right: fitted.right, bottom: fitted.bottom)
        }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        placement.showCmd = UINT(saved?.maximized == true ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL)
        placement.rcNormalPosition = rect
        SetWindowPlacement(window, &placement)
    }

    func saveSettings() { NativeApp.saveSettings() }

    /// confirmClose asks before running local sessions end with the window, unless Settings ▸ General's Confirm before
    /// quitting is off or Live sessions keep them running: about the whole app on Quit, about this window alone on its
    /// close box. It runs `then` with the answer. "Don't ask again" turns it off only on Quit or Close: Cancel confirmed
    /// nothing. A second request while the question is up waits for the same answer.
    func confirmClose(quitting: Bool = false, then: @escaping (Bool) -> Void) {
        let reviews = ReviewClosing(windows: [windowID])
        guard !reviews.isNeeded else {
            Task { [self] in
                guard let saved = await reviews.save(orAsk: quitting ? L10n.t("dialog.quitAnyway") : L10n.t("dialog.closeAnyway"), present: { present($0, then: $1) }) else {
                    return then(false)
                }
                reviewsSaved = saved
                confirmSessionsClose(quitting: quitting) { [self] going in
                    if !going { reviewsSaved = false }
                    then(going)
                }
            }
            return
        }
        confirmSessionsClose(quitting: quitting, then: then)
    }

    private func confirmSessionsClose(quitting: Bool, then: @escaping (Bool) -> Void) {
        guard settings.general.asksBeforeQuit, zmx.decision.active != .live else { return then(true) }
        let ending = locals.filter { !$0.exited && !$0.allPanesBackedByZmx }.count
        let question = quitting ? NativeMenu.quitQuestion(runningLocalSessions: ending)
            : NativeMenu.windowCloseQuestion(window: serverName.map(NativeApp.serverLabel) ?? NativeApp.book.entry(windowID)?.name ?? L10n.t("shell.window"), runningLocalSessions: ending)
        guard let question else { return then(true) }
        closeWaiters.append(then)
        guard closeWaiters.count == 1 else { return }
        let label = quitting ? L10n.t("dialog.quit") : L10n.t("common.close")
        let dialog = AppDialog(title: question.title, message: question.detail,
                               buttons: [ControlAskButton(id: "quit", label: label), ControlAskButton(id: "cancel", label: L10n.t("common.cancel"))],
                               defaultID: "quit", cancelID: "cancel", destructiveID: "quit", check: NativeMenu.QuitQuestion.dontAsk)
        present(dialog) { [self] answer in
            let quit = answer.buttonID == "quit"
            if quit, answer.checked {
                settings.general.confirmQuit = false
                saveSettings()
            }
            let waiters = closeWaiters
            closeWaiters = []
            waiters.forEach { $0(quit) }
        }
    }

    fileprivate func closing() {
        windowLoops.forEach { $0.cancel() }
        // read while the shells still run; the next launch replays what this saves, and the other modes keep nothing
        if [.rerun, .live].contains(settings.general.restoreMode) {
            captureForegroundCommands()
        } else {
            localStore.workspaces.flatMap(\.sessions).forEach { $0.clearCapturedForegroundCommands() }
        }
        for session in localStore.workspaces.flatMap(\.sessions) + servers.flatMap({ $0.remote.store.workspaces.flatMap(\.sessions) }) {
            session.cancelPendingAsk()
        }
        PickRegistry.shared.unregister(windowID)
        dropSidebarPanelView()
        for id in Array(huds.keys) {
            _ = server(of: id)?.remote.store.closeBridgedHud(forSession: id)
            dropHudPanel(id)
        }
        servers.forEach {
            $0.attempt?.end("the window closed")
            $0.remote.stop()
        }
        attachedPresentations.clients.values.forEach { $0.stop() }
        attachedPresentations.clients.removeAll()
        attachedPresentations.ticking?.cancel()
        // a review outlives its window: its page lets it go now, or the page that shows it next waits on this dead one
        reviewPages.values.forEach { $0.close(saved: reviewsSaved) }
        reviewPages = [:]
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        if let saved = beforeFullscreen?.placement { placement = saved } else if !GetWindowPlacement(window, &placement) { placement.length = 0 }
        if placement.length != 0 {
            let rect = placement.rcNormalPosition
            settings.setPlacement(.init(frame: .init(left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom),
                                        maximized: placement.showCmd == UINT(SW_SHOWMAXIMIZED), fullscreen: fullscreen), for: windowID)
        }
        localStore.finalizeAllPendingCloses()
        localStore.save()
        saveSettings()
    }

    // MARK: find

    private func showFindBar() {
        SetWindowPos(findBar, nil, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW))
        SetFocus(findBar)
        SendMessageW(findBar, UINT(EM_SETSEL), 0, -1)
    }

    private var findText: String {
        let length = GetWindowTextLengthW(findBar)
        var text = [UInt16](repeating: 0, count: Int(length) + 1)
        GetWindowTextW(findBar, &text, length + 1)
        return String(decodingCString: text, as: UTF16.self)
    }

    fileprivate func findChanged() { search(backward: true, restart: true) }

    fileprivate func findNext(newer: Bool) { search(backward: !newer, restart: false) }

    private func search(backward: Bool, restart: Bool) {
        let needle = findText
        findFailed = !needle.isEmpty && !visibleTerminal.find(needle, backward: backward, restart: restart)
        InvalidateRect(findBar, nil, true)
    }

    fileprivate func closeFindBar() {
        ShowWindow(findBar, SW_HIDE)
        focus()
    }

    fileprivate func editColors(_ context: HDC?) -> LRESULT {
        let palette = chromePalette
        SetTextColor(context, ChromePalette.colorref(findFailed ? palette.chromeAccent : palette.chromeText))
        SetBkColor(context, ChromePalette.colorref(palette.clientBg))
        return LRESULT(Int(bitPattern: darkBrush))
    }

    // MARK: launch profiles

    static func powerShell7() -> String? {
        LaunchProfiles.powerShell7(environment: ProcessInfo.processInfo.environment, fileExists: FileManager.default.fileExists(atPath:))
    }

    static func gitBash() -> String? {
        LaunchProfiles.gitBash(environment: ProcessInfo.processInfo.environment, fileExists: FileManager.default.fileExists(atPath:))
    }

    /// profilesChanged names the sessions and menus after NativeApp's launch profiles once they change.
    func profilesChanged() {
        refreshFallbacks()
        rebuild()
    }

    /// editProfiles opens profiles.properties as Edit Keymap opens keymap.conf; Reload Keymap applies it.
    private func editProfiles() {
        NativeApp.applyProfileFile()
        Self.openInEditor(LaunchProfiles.path(configDirectory: Keys.configDirectory), owner: window)
    }

    /// editRemotes opens remotes.conf, first writing the commented starter when it is missing; the menus read it
    /// again on each open, so there is no reload.
    private func editRemotes() {
        NativeApp.seedRemoteCommands([])
        Self.openInEditor(RemoteCommands.path(configDirectory: Keys.configDirectory), owner: window)
    }

    /// openInEditor opens `file` with what Windows opens its type with, else asks with Open with. `FindExecutableW` comes
    /// first because `ShellExecuteW` on a type with no program can show its own Open with without registering the pick.
    static func openInEditor(_ file: URL, owner: HWND?) {
        // OpenWith.exe opens no file named with forward slashes, the form `URL.path` gives
        let native = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
        let path = Array(native.utf16) + [0]
        var program = [UInt16](repeating: 0, count: Int(MAX_PATH))
        let opened = Int(bitPattern: FindExecutableW(path, nil, &program)) > 32
            && Int(bitPattern: ShellExecuteW(owner, Array("open".utf16) + [0], path, nil, nil, SW_SHOWNORMAL)) > 32
        log("native shell: open \(native) with \(opened ? String(decodingCString: program, as: UTF16.self) : "Open with")")
        if !opened { nt_open_with(path) }
    }

    func newSession(_ profile: LaunchProfile, in workspace: Foundation.UUID? = nil) {
        newLocal(command: profile.commandLine, in: workspace, profile: profile.name)
    }

    /// newLocal adds a session running `command` to `workspace`, the current one when nil, where Settings ▸ General
    /// places a new session, and shows it.
    @discardableResult
    func newLocal(command: String, in workspace: Foundation.UUID? = nil, cwd: String? = nil, profile: String? = nil,
                  name: String? = nil, wait: Bool = false) -> Foundation.UUID? {
        // local sessions live in local windows: a server window's opens in the local window last in front
        if serverName != nil {
            let local = NativeApp.localForSession()
            NativeApp.raise(local)
            return local.newLocal(command: command, cwd: cwd, profile: profile, name: name, wait: wait)
        }
        guard let target = workspace ?? localStore.currentWorkspaceID,
              let destination = localStore.workspaces.first(where: { $0.id == target }),
              let session = localStore.addSession(toWorkspace: target, cwd: cwd ?? newSessionDirectory(in: destination), command: command,
                                                  name: name, wait: wait,
                                                  at: newSessionIndex(destination, localStore.selectedSessionID)) else { return nil }
        session.launchProfile = profile
        let began = Date()
        Self.userStarted.insert(session.id)
        syncLocals()
        Self.userStarted.remove(session.id)
        let synced = Date()
        rebuild()
        select(session.id)
        log("native shell: New Session held the window \(Self.milliseconds(since: began)) ms, " +
            "\(Self.milliseconds(since: synced)) ms of it in rebuild and select")
        return session.id
    }

    /// newSessionIndex is where Settings ▸ General puts a session started without a placement, among `workspace`'s.
    func newSessionIndex(_ workspace: Workspace, _ selected: Foundation.UUID?) -> Int? {
        settings.general.insertionIndex(count: workspace.sessions.count, selected: workspace.sessions.firstIndex { $0.id == selected })
    }

    /// newSessionDirectory is where Settings ▸ General starts a session from the menu or a key.
    var newSessionDirectory: String {
        settings.general.startDirectory(current: locals.first { $0.id == selected }?.directory, home: Self.home, exists: Self.isFolder)
    }

    /// newSessionDirectory(in:) is `workspace`'s default folder while it exists, else Settings ▸ General's.
    func newSessionDirectory(in workspace: Workspace) -> String {
        WorkspaceDefaultDirectory.resolve(workspace: workspace.defaultDirectory, fallback: newSessionDirectory, exists: Self.isFolder)
    }

    private static var home: String { ProcessInfo.processInfo.environment["USERPROFILE"] ?? "C:\\" }

    private static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    /// applyGeneral hands Settings ▸ General's mouse choices to every terminal and Agent Status' attention rule to this
    /// window's sessions.
    func applyGeneral() {
        localStore.attentionIncludesActive = settings.agentStatus.includesActive
        applyAutoFollow()
        for store in dashboardStores { store.snoozeWakeDefault = settings.notifications.effectiveSnoozeWakeMode }
        NativeTerminal.rightClickPastes = settings.general.rightClickPastes
        NativeTerminal.scrollLines = settings.general.scrollLines
    }

    /// restoreLocals starts again the local sessions the store kept, fresh programs under their names.
    private func restoreLocals() {
        syncLocals()
        log("native shell: restored \(locals.count) local session(s)")
        if let id = localStore.selectedSessionID, locals.contains(where: { $0.id == id }) { select(id) }
    }

    /// syncLocals starts a terminal for each local store session without one and ends the terminals of sessions the
    /// store no longer has, keeping `locals` in the store's order.
    func syncLocals() {
        let sessions = localStore.workspaces.flatMap(\.sessions).filter { $0.content == .terminal || $0.content == .page }
        let ids = Set(sessions.map(\.id))
        let pending = Dictionary(localStore.pendingCloseMembers().map { ($0.session.id, $0.session) }) { first, _ in first }
        for gone in locals where !ids.contains(gone.id) {
            if pending[gone.id] === gone.stored { park(gone.id) } else { endLocal(gone.id) }
        }
        for (id, session) in parked where pending[id] !== session.stored && localStore.session(withID: id) !== session.stored {
            parked[id] = nil
            dispose(session)
        }
        for session in sessions where !locals.contains(where: { $0.id == session.id }) {
            if let back = parked.removeValue(forKey: session.id) {
                if back.stored === session {
                    locals.append(back)
                    continue
                }
                dispose(back)
            }
            startLocal(session)
        }
        let order = Dictionary(uniqueKeysWithValues: sessions.enumerated().map { ($1.id, $0) })
        locals.sort { order[$0.id, default: 0] < order[$1.id, default: 0] }
    }

    /// refreshFallbacks names local sessions after the launch profiles discovered since they started.
    private func refreshFallbacks() {
        var earlier: [String] = []
        for index in locals.indices {
            locals[index].fallback = LocalWindow.fallbackName(commandLine: locals[index].commandLine, profiles: profiles, earlier: earlier)
            earlier.append(locals[index].fallback)
        }
    }

    var stateDirectory: URL { settingsURL.deletingLastPathComponent() }

    var socketPath: String { ControlResolve.socketPath(stateDir: stateDirectory.path, appSupport: stateDirectory.path) }

    /// sessionEnvironment is what a local session's programs inherit: agtermCore's `SurfaceEnvironment.session` set, the
    /// app's own AGTERM_STATE_DIR, so agtermctl finds this window's socket, and agtermctl's folder on PATH. `pane` is nil for
    /// an overlay.
    /// serverPaneEnvironment lets a server window's pane ask the window what its ssh asks (#588); nil: the app's own.
    var serverPaneEnvironment: [String: String]? {
        serverName.flatMap { AskpassAccess.shared.environment(host: NativeControl.serverParts($0).name) }
    }

    func sessionEnvironment(_ id: Foundation.UUID, pane: StatusPane? = .left) -> [String: String] {
        let stored = localStore.session(withID: id)
        let token: Foundation.UUID? = switch pane {
        case .left: stored?.paneIdentity
        case .right: stored?.splitPaneIdentity
        case .scratch, nil: nil
        }
        var environment = ProcessInfo.processInfo.environment.merging(
            SurfaceEnvironment.session(sessionID: id, windowID: windowID, workspaceID: localStore.workspace(forSession: id)?.id,
                                       socketPath: socketPath, programVersion: version, pane: pane, paneToken: token?.uuidString)
        ) { $1 }
        if let folder = Bundle.main.executableURL?.deletingLastPathComponent().path {
            let key = environment.keys.first { $0.uppercased() == "PATH" } ?? "Path"
            environment[key] = folder + ";" + (environment[key] ?? "")
        }
        // an attached pane's ssh asks its server window what it asks (#588), as RemoteHost.attachCommandLine allows
        if let host = stored?.remoteHost, let asking = AskpassAccess.shared.environment(host: host, inherited: environment) {
            environment = asking
        }
        return environment
    }

    /// launch starts the session's program in the folder it was last in while that still exists, else the profile.
    private func launch(_ session: LocalSession, run restart: PaneRun? = nil) {
        localStore.clearProgress(token: session.terminal.progressToken, reason: .replaced)
        var isFolder: ObjCBool = false
        let last = session.directory.flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && isFolder.boolValue ? $0 : nil }
        // an attached row's pane runs the remote's attach itself, never under a local daemon
        let attached = session.stored.remoteHost != nil
        startPane(session.terminal, commandLine: session.commandLine, directory: last ?? ProcessInfo.processInfo.environment["USERPROFILE"],
                  environment: sessionEnvironment(session.id), paneIdentity: attached ? nil : session.stored.paneIdentity,
                  run: attached ? nil : restart ?? paneRun(session.stored, pane: .left))
        armLaunchHud(session.id, session.terminal, name: session.name)
        if attached { armAttachedPane(session.terminal, of: session.id) }
    }

    // MARK: Re-run commands

    /// restoreDenylist is `restore-denylist.conf`, read once a launch as on a Mac; without the file, the starter's
    /// multiplexers.
    private static let restoreDenylist: Set<String> = {
        let file = Keys.configDirectory.appendingPathComponent("restore-denylist.conf")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return CommandRestore.defaultDenylist }
        return CommandRestore.parseDenylist(text)
    }()

    /// paneRun takes pane `pane`'s `session.restore` pin and the argv it saved at the last quit, once, when this launch
    /// re-runs commands or is Live, where only a daemon that did not survive runs it: a surviving shell ignores the pin
    /// too, as macOS Live mode runs it only as the daemon's creation command (upstream 1786c51a).
    func paneRun(_ stored: Session, pane: StatusPane) -> PaneRun? {
        let mode = zmx.decision.active
        guard [.rerun, .live].contains(mode) else { return nil }
        let pin = stored.takePendingRestoreOverride(pane: pane)
        // a pane whose folder is gone starts elsewhere, where a captured `rm -rf build` must not run (#659)
        let capture = stored.takePendingForegroundCommand(pane: pane).flatMap {
            WindowsRestore.directoryIsGone(stored.launchDirectory(of: pane)) ? nil : $0
        }
        return WindowsRestore.paneRun(pin: pin, capture: capture, denylist: Self.restoreDenylist)
    }

    /// captureForegroundCommands fills each local pane's foreground slot from what its shell runs now, as macOS
    /// `captureForegroundCommands` does at quit and for `restore.capture`, and returns how many panes it read.
    @discardableResult func captureForegroundCommands() -> Int {
        let reader = foregroundReader()
        func read(_ terminal: NativeTerminal?, _ identity: Foundation.UUID?) -> [String]? { reader(terminal, identity)?.argv }
        var captured = 0
        for session in locals {
            session.stored.foregroundCommand = read(session.terminal, session.stored.paneIdentity)
            session.stored.splitForegroundCommand = read(session.splitTerminal, session.stored.splitPaneIdentity)
            captured += [session.stored.foregroundCommand, session.stored.splitForegroundCommand].compactMap { $0 }.count
        }
        log("native shell: captured \(captured) foreground command(s)")
        return captured
    }

    /// ForegroundRead is a pane's shell process and the program it runs, nil when the shell sits at its prompt.
    typealias ForegroundRead = (shell: UInt32, argv: [String]?)

    /// foregroundReader reads a pane's foreground from one process snapshot; nil when the pane's shell cannot be found,
    /// which says nothing about what it runs.
    func foregroundReader() -> (NativeTerminal?, Foundation.UUID?) -> ForegroundRead? {
        let snapshot = ForegroundCommand.snapshot()
        // a Live pane's shell is its daemon's child, which `zmx list` names
        let leaders = locals.contains { $0.terminals.contains(where: \.backedByZmx) }
            ? Dictionary((zmxClient.listSessions() ?? []).compactMap { row in row.leaderPID.map { (row.name, UInt32($0)) } }) { first, _ in first }
            : [:]
        return { terminal, identity in
            guard let terminal else { return nil }
            let shell = terminal.backedByZmx ? identity.flatMap { leaders[ZmxSupport.localDaemonName(for: $0)] } : terminal.shellProcessID
            return shell.map { ($0, ForegroundCommand.command(shell: $0, in: snapshot)) }
        }
    }

    /// startPane starts a primary or split pane's program, under its Live sessions daemon when this launch is Live, and
    /// running `argv` first when Re-run commands replays one.
    func startPane(_ terminal: NativeTerminal, commandLine: String, directory: String?, environment: [String: String],
                   paneIdentity: Foundation.UUID?, run: PaneRun? = nil) {
        // a console Windows handed over (#908) already runs: no Live sessions daemon and no shell integration can wrap it
        if DefaultTerminal.isHandoff(commandLine) {
            terminal.backedByZmx = false
            terminal.reattach = nil
            return terminal.start(commandLine)
        }
        let environment = ShellIntegration.environment(for: commandLine, merging: environment, agtermctl: wslAgtermctl)
        // without the claim, so a lead another client took and used stays theirs, as a Mac's Live pane
        if let paneIdentity, startUnderZmx(terminal, commandLine: commandLine, directory: directory, environment: environment,
                                           paneIdentity: paneIdentity, run: run,
                                           lead: ZmxLeadAttachment(claim: false, reclaim: ZmxLeadBook.shared.pendingReclaim(pane: paneIdentity))) {
            return
        }
        terminal.backedByZmx = false
        terminal.reattach = nil
        terminal.start(ShellIntegration.commandLine(commandLine, run: run), directory: directory, environment: environment)
    }

    /// runZmxInBackground is runZmx for a caller off the main thread, as the launch reap is.
    nonisolated static func runZmxInBackground(_ executable: String, _ invocation: ZmxClient.Invocation) -> (status: Int32, output: String)? {
        runZmxProcess(executable, invocation)
    }

    static func runZmx(_ executable: String, _ invocation: ZmxClient.Invocation) -> (status: Int32, output: String)? {
        runZmxProcess(executable, invocation)
    }

    /// runZmxProcess runs zmx.exe hidden, ending it when it outlives `timeout`, as macOS `ZmxClient.run` does.
    nonisolated private static func runZmxProcess(_ executable: String, _ invocation: ZmxClient.Invocation) -> (status: Int32, output: String)? {
        let line = RemoteHost.commandLine([executable] + invocation.arguments)
        guard let process = try? HiddenProcess(commandLine: line, captureErrors: invocation.mergesStderr,
                                               environment: invocation.environment) else { return nil }
        process.closeInput()
        nonisolated(unsafe) let running = process
        let overran = DispatchWorkItem { if running.isRunning { running.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: overran)
        let output = process.readToEnd()
        let errors = invocation.mergesStderr ? process.readErrorsToEnd() : Data()
        process.waitUntilExit()
        overran.cancel()
        return (process.terminationStatus, String(decoding: output + errors, as: UTF8.self))
    }

    static func milliseconds(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    /// startLocal starts the terminal of store session `stored`, with the split it was saved with.
    private func startLocal(_ stored: Session) {
        let commandLine = stored.initialCommand ?? quickProfileCommandLine ?? "cmd.exe"
        let fallback = LocalWindow.fallbackName(commandLine: commandLine, profiles: profiles, earlier: locals.map(\.fallback))
        if stored.currentCwd == nil, !stored.initialCwd.isEmpty { stored.currentCwd = stored.initialCwd }
        stored.initialCommand = commandLine
        let began = Date()
        let terminal = makeTerminal()
        let made = Self.milliseconds(since: began)
        stored.surface = terminal
        let session = LocalSession(stored: stored, fallback: fallback, customName: stored.customName, commandLine: commandLine,
                                   beneath: stored.content == .page ? terminal : nil)
        wirePane(terminal, of: session.id)
        locals.append(session)
        layout()
        log("native shell: new \(session.name) session [\(session.id)], terminal window \(made) ms, with layout \(Self.milliseconds(since: began)) ms")
        // a page row runs no program: its terminal stays unrealized under the page, as a Mac's page row has no shell
        if stored.content == .page {
            showStoredPage(session.id)
            return
        }
        launch(session)
        if stored.hasSplit { startSplitPane(session.id) }
    }

    func syncEvents() {
        events.sync(locals.map { (id: $0.id, name: $0.name, indicator: $0.indicator) }, store: localStore, window: windowID)
    }

    func localExited(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        locals[index].exited = true
        rebuild()
    }

    /// localNaming takes the title and folder a pane's program reported; the sidebar changes only when the name does.
    func localNaming(_ id: Foundation.UUID, _ terminal: NativeTerminal) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        let before = locals[index].name
        let title = SessionNaming.programTitle(terminal.title)
        let directory = SessionNaming.directory(fromReported: terminal.reportedDirectory)
        if terminal === locals[index].terminal {
            locals[index].programTitle = title
            if let directory { locals[index].directory = directory }
        } else if terminal === locals[index].splitTerminal {
            locals[index].splitTitle = title
            if let directory { locals[index].splitDirectory = directory }
        } else if terminal === locals[index].scratch {
            if let directory { locals[index].scratchDirectory = directory }
        }
        if locals[index].name != before { setNeedsRebuild() }
        if id == selected, settings.interface.toolbar == .normal { titleChanged() }
    }

    /// localAttention marks a session that rang or notified while it was not in view, and flashes the taskbar button
    /// while the window is in the background.
    func localAttention(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        guard !localStore.snoozeHoldsDelivery(locals[index].stored) else {
            log("attention: session \(id) is snoozed; not marked")
            return
        }
        flashTaskbar()
        guard selected != id, !locals[index].attention else { return }
        locals[index].attention = true
        setNeedsRebuild()
    }

    // MARK: notifications

    /// deliver shows a notification for session `id` under NotificationRules: the unseen count while the session is out
    /// of view, the taskbar flash while agterm is behind, and a banner when Settings allow one. It returns why no banner
    /// was shown, for `notify`'s reply.
    @discardableResult
    func deliver(_ id: Foundation.UUID, title: String, body: String, source: NotificationRules.Source) -> String? {
        let inFront = GetForegroundWindow() == window
        guard NotificationRules.delivers(source, sessionInView: selected == id, windowInFront: inFront) else {
            log("notification: dropped for \(id), the session is in view")
            return nil
        }
        // `.terminal` keeps a mirrored row's store from publishing the note back to viewers
        let owner = localStore.session(withID: id) != nil ? localStore : server(of: id)?.remote.store
        _ = owner?.recordNotificationEvent(forSession: id, title: title, body: body, origin: .terminal)
        if selected != id || !inFront {
            if let local = local(id) {
                local.stored.unseenCount += 1
            } else {
                serverUnseen[id, default: 0] += 1
            }
            setNeedsRebuild()
        }
        // counted, never shown, as a Mac's `snoozeHolds`
        if let owner, let session = owner.session(withID: id), owner.snoozeHoldsDelivery(session) {
            log("notification: session \(id) is snoozed; counted, not delivered")
            return ControlNotify.snoozedNote
        }
        flashTaskbar()
        guard settings.notifications.banners else {
            log("notification: banners are off; \(title): \(body)")
            return ControlNotify.bannersOffNote
        }
        let xml = NotificationRules.toast(title: title, body: body, session: name(of: id) ?? "agterm", sound: settings.notifications.sound,
                                          soundName: settings.notifications.notificationSoundName)
        let shown = toastsReady && nt_toast_show(Array(xml.utf16) + [0], Array(NotificationRules.tag(source).utf16) + [0],
                                                Array(id.uuidString.utf16) + [0]) != 0
        log("notification: \(shown ? "shown" : "not shown") for \(id): \(title): \(body)")
        return nil
    }

    /// flashTaskbar flashes the taskbar button as Settings say while agterm is behind another window.
    private func flashTaskbar() {
        guard GetForegroundWindow() != window else { return }
        let flags: DWORD, count: UINT
        switch settings.notifications.flash {
        case .off: return
        case .once: (flags, count) = (DWORD(FLASHW_TRAY), 3)
        case .untilFocused: (flags, count) = (DWORD(FLASHW_TRAY | FLASHW_TIMERNOFG), 0)
        }
        var flash = FLASHWINFO(cbSize: UINT(MemoryLayout<FLASHWINFO>.size), hwnd: window, dwFlags: flags, uCount: count, dwTimeout: 0)
        FlashWindowEx(&flash)
    }

    var toastsReady: Bool { NativeApp.toastsReady }
    // notifications each server session had out of view, kept here as a Mac keeps its own count for a remote row
    var serverUnseen: [Foundation.UUID: Int] = [:]
    private var blinking = false
    fileprivate static let blinkTimer: UINT_PTR = 0xA6E7
    fileprivate static let sidebarSyncTimer: UINT_PTR = 0xA6E8
    /// blinkFrame is the pulse's repaint interval in milliseconds, about 30 frames a second.
    private static let blinkFrame: UINT = 33
    private(set) var blinkLevel: Int32 = 0
    /// infoRevisions counts each session's `session.info` writes, so only the latest one's `--hide-after` takes it down.
    private var infoRevisions: [Foundation.UUID: Int] = [:]

    // agterm-win's identity outside the Store, under which Windows lists its notifications
    static let appUserModelID = "andriyg76.agterm-win"
    /// reveal answers a clicked banner: the window comes to the front with the session selected; false when it does
    /// not list the session.
    func reveal(_ id: Foundation.UUID) -> Bool {
        // a banner click is an explicit open, so a session snoozed since its banner wakes and comes back to the sidebar
        if let store = dashboardStores.first(where: { $0.session(withID: id) != nil }), let session = store.session(withID: id),
           store.snoozeHoldsDelivery(session) {
            wakeForOpen(id)
            rebuild()
        }
        guard tagged.contains(id) else { return false }
        NativeApp.raise(self)
        select(id, records: true)
        focus()
        return true
    }

    private var defaultProfile: Int { NativeMenu.defaultProfile(named: settings.defaultProfile, in: profiles) }

    /// The quick terminal runs the default local profile.
    var quickProfileCommandLine: String? { profiles.indices.contains(defaultProfile) ? profiles[defaultProfile].commandLine : nil }

    private func newServerSession(on server: Server?, workspace: Foundation.UUID? = nil, shell: RemoteShellOptions? = nil) {
        guard let server else { return }
        let shell = shell ?? RemoteShellOptions(profile: chosenProfile(on: server))
        Task { @MainActor in
            let response = await newSession(on: server, workspace: workspace, shell: shell)
            log(.outcome(response.ok), "native shell: new session on \(server.label): \(response.ok ? "ok" : response.error ?? "failed")")
            if !response.ok {
                present(.notice("New session on \(server.label) failed: \(response.error ?? "")"))
            }
        }
    }

    private func newSession(on server: Server, workspace target: Foundation.UUID? = nil,
                            shell: RemoteShellOptions = RemoteShellOptions()) async -> ControlResponse {
        guard server.remote.connected else { return ControlResponse(ok: false, error: "no connection to \(server.label)") }
        let store = server.remote.store
        guard let workspace = target ?? store.currentWorkspaceID, store.workspaces.contains(where: { $0.id == workspace }) else {
            return ControlResponse(ok: false, error: "workspace is unavailable on \(server.label)")
        }
        let response = await server.remote.perform(.newSession(workspace: workspace, shell: shell))
        if response.ok, let created = response.result?.id.flatMap(Foundation.UUID.init(uuidString:)) {
            pendingCreatedSession = (server.group, created, true)
            selectCreatedSession()
        }
        return response
    }

    @discardableResult
    private func selectCreatedSession() -> Bool {
        guard let pendingCreatedSession,
              sidebarServer(pendingCreatedSession.server)?.remote.session(pendingCreatedSession.session) != nil else { return false }
        self.pendingCreatedSession = nil
        select(pendingCreatedSession.session, records: pendingCreatedSession.records)
        focus()
        return true
    }

    private func sidebarDestination(for id: Foundation.UUID) -> SidebarDestination {
        guard let server = server(of: id) else {
            let workspace = localStore.workspace(forSession: id)
            return .local(workspace: workspace?.isRoot == false ? workspace?.id : nil)
        }
        let workspace = server.remote.store.workspace(forSession: id)
        return .server(server.group, workspace: workspace?.isRoot == true ? nil : workspace?.id)
    }

    private var activeSidebarDestination: SidebarDestination {
        selected.map(sidebarDestination(for:)) ?? rootSidebarDestination
    }

    /// rootSidebarDestination is the window's own top level, as on macOS: a local window's root workspace, a server
    /// window's server root. Until the server starts it names none, so nothing launches there.
    private var rootSidebarDestination: SidebarDestination {
        serverName == nil ? .local(workspace: nil) : .server(servers.first?.group ?? windowID, workspace: nil)
    }

    private func sidebarGroup(_ tag: Int64) -> SidebarDestination? {
        guard tag < 0, tag >= -Int64(sidebarGroups.count) else { return nil }
        return sidebarGroups[Int(-tag - 1)]
    }

    /// rowID is what a row stands for: a session, or a named workspace, local or a server's.
    private func rowID(_ tag: Int64) -> Foundation.UUID? {
        if tag > 0 { return Int(tag) <= tagged.count ? tagged[Int(tag) - 1] : nil }
        return sidebarGroup(tag).flatMap(rowID(destination:))
    }

    private func rowID(destination: SidebarDestination) -> Foundation.UUID? {
        switch destination {
        case .local(let workspace), .server(_, let workspace): workspace
        }
    }

    private func sidebarServer(_ id: Foundation.UUID) -> Server? { servers.first { $0.group == id } }

    private func sidebarWorkspace(on server: Server, target: Foundation.UUID?) -> Workspace? {
        let store = server.remote.store
        guard let target else { return store.rootWorkspace }
        return store.workspaces.first { $0.id == target }
    }

    private func canLaunchInSidebar(_ destination: SidebarDestination) -> Bool {
        switch destination {
        case .local: profiles.indices.contains(defaultProfile)
        case .server(let id, let target):
            if let server = sidebarServer(id), server.remote.connected {
                sidebarWorkspace(on: server, target: target) != nil
            } else {
                false
            }
        }
    }

    /// openDirectory starts a default-profile session in a folder the picker chooses, in the destination's local workspace
    /// as it was when the picker opened; Cancel starts nothing.
    private func openDirectory(_ destination: SidebarDestination) {
        guard canOpenDirectory(destination) else { return }
        let workspace = structureWorkspace(destination) ?? localStore.currentWorkspaceID
        let start = revealDirectory(selected) ?? ""
        var path = [UInt16](repeating: 0, count: 32768)
        let title = Array(L10n.t("shell.chooseDirectory").utf16) + [0]
        guard nt_pick_folder(UnsafeMutableRawPointer(window), title, Array(start.utf16) + [0], &path, Int32(path.count)) == 1 else {
            log("native shell: open directory cancelled")
            return
        }
        let folder = String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
        log("native shell: open directory \(folder)")
        newLocal(command: profiles[defaultProfile].commandLine, in: workspace, cwd: folder, profile: profiles[defaultProfile].name)
        focus()
    }

    private func canOpenDirectory(_ destination: SidebarDestination) -> Bool {
        destination.isLocal && profiles.indices.contains(defaultProfile)
    }

    /// launchInWorkspace is a workspace's "+": a new session there from the default profile, as Session ▸ New Session
    /// starts one beside the selection. False when `tag` is no workspace.
    func launchInWorkspace(_ tag: Int64) -> Bool {
        guard let destination = sidebarGroup(tag) else { return false }
        launchInSidebar(destination)
        return true
    }

    private func launchInSidebar(_ destination: SidebarDestination) {
        switch destination {
        case .local(let workspace):
            if profiles.indices.contains(defaultProfile) { newSession(profiles[defaultProfile], in: workspace ?? localStore.rootWorkspace?.id) }
        case .server(let id, let target):
            guard let server = sidebarServer(id), let workspace = sidebarWorkspace(on: server, target: target) else { return }
            newServerSession(on: server, workspace: workspace.id)
        }
    }

    /// perform sends `operation` to the server holding session `id`.
    func perform(_ operation: RemoteOperation, on id: Foundation.UUID) async -> ControlResponse {
        guard let server = server(of: id) else { return ControlResponse(ok: false, error: "no session \(id.uuidString) on a server") }
        let response = await server.remote.perform(operation)
        log(.outcome(response.ok), "native shell: \(operation) on \(server.label): \(response.ok ? "ok" : response.error ?? "failed")")
        return response
    }

    /// serverConnected is whether session `id` is on a server that is connected now.
    private func serverConnected(_ id: Foundation.UUID) -> Bool { server(of: id)?.remote.connected == true }

    /// closeServerSession is a Mac remote window's close: a group with nothing running left goes at once; otherwise
    /// Detach hides it here and keeps it running, and Terminate ends it on the server.
    private func closeServerSession(_ id: Foundation.UUID) {
        guard let server = server(of: id), let session = server.remote.session(id) else { return }
        let terminate: () -> Void = { [self] in Task { @MainActor in _ = await perform(.closeSession(id, undoable: true), on: id) } }
        let connected = server.remote.connected
        if connected, server.remote.mirror.closeScope(session: id)?.live == false { return terminate() }
        let blocked = connected ? nil : L10n.t("dialog.terminateNeedsConnection", ["host": server.label])
        present(.detachOrTerminate("“\(session.displayName)”", host: server.label, terminateBlocked: blocked, undoable: true)) { [self] in
            switch $0.buttonID {
            case "detach": detachServerRow(.sessionDetach, id)
            case "terminate": terminate()
            default: break
            }
        }
    }

    /// detachServerRow hides a server session or workspace through its `agtermctl` command.
    private func detachServerRow(_ command: Command, _ id: Foundation.UUID) {
        Task { @MainActor in
            let reply = await NativeControl.handle(ControlRequest(cmd: command, target: id.uuidString), host: self, version: "")
            log(.outcome(reply.ok), "native shell: \(command.rawValue) \(id): \(reply.ok ? "ok" : reply.error ?? "failed")")
        }
    }

    /// openDetachedSessions lists the active server's detached workspaces and sessions in the window picker; the pick
    /// is shown again, and an ended session's record is removed on the server.
    private func openDetachedSessions() {
        guard case .server(let group, _) = activeSidebarDestination, let server = sidebarServer(group) else { return }
        let detached = server.remote.mirror.detachedItems
        guard !detached.isEmpty else { return }
        let items = detached.map { item in
            ControlPickItem(id: item.id.uuidString, label: item.name,
                            subtitle: item.kind == .workspace ? L10n.t("remote.detached.workspace") : item.ended ? L10n.t("remote.detached.ended") : nil)
        }
        let pick = PendingPick(id: UUID().uuidString, items: items, prompt: L10n.t("remote.reattachWhich"))
        Task { @MainActor [weak self] in
            guard let self else { return }
            // pick() opens the slot before it suspends; the palette is drawn once the slot holds it
            let waiting = Task { @MainActor in await self.pickController.pick(pick) }
            for _ in 0..<8 where pickController.pending?.id != pick.id { await Task.yield() }
            interactionsChanged(follow: false)
            guard let picked = await waiting.value, picked.result == .picked else { return }
            guard let item = server.remote.mirror.detachedItems.first(where: { $0.id.uuidString == picked.id }) else {
                return present(.notice(picked.label.map { L10n.t("remote.noLongerDetached", ["name": $0]) } ?? L10n.t("remote.itNoLongerDetached")))
            }
            if item.kind == .session, item.ended {
                guard server.remote.connected else { return present(.notice(L10n.t("remote.notConnected", ["host": server.label]))) }
                _ = await perform(.closeSession(item.id), on: item.id)
                return
            }
            let reply = await NativeControl.handle(ControlRequest(cmd: item.kind == .workspace ? .workspaceReattach : .sessionReattach,
                                                                  target: item.id.uuidString), host: self, version: "")
            if !reply.ok { present(.notice(reply.error ?? "not reattached")) }
        }
    }

    /// pickRemote asks which `remotes.conf` remote in the window picker, as macOS does; a
    /// single one needs no question.
    func pickRemote(prompt: String, action: String) async -> String? {
        // a remotes.conf record that reaches this PC's own sshd is left out, as a Mac's pickers leave it out (umputun/agterm#1231)
        let commands = RemoteCommands.current
        let selfNames = await Task.detached { NativeControl.selfRemoteNames(commands) }.value
        let names = menuServers.filter { !selfNames.contains($0) }
        guard names.count > 1 else { return names.first }
        return await pick(names.map { ControlPickItem(id: $0, label: $0) }, prompt: prompt, action: action)?.id
    }

    /// pick asks in the window's picker and answers the picked row; nil when cancelled or another modal pick is up.
    /// With `action`, a pick refused for that other one is reported under the action's name, as macOS `remotePick` does.
    func pick(_ items: [ControlPickItem], prompt: String, action: String? = nil) async -> ControlPickResult? {
        let busy = { [weak self] in
            if let action { self?.present(.notice(CommandFailure.message(name: action, reason: "another picker or dialog is open in this window"))) }
        }
        guard !pickController.modalPending else { busy(); return nil }
        let pick = PendingPick(id: UUID().uuidString, items: items, prompt: prompt)
        let waiting = Task { @MainActor in await self.pickController.pick(pick) }
        for _ in 0..<8 where pickController.pending?.id != pick.id { await Task.yield() }
        interactionsChanged(follow: false)
        guard let picked = await waiting.value else {
            log("native shell: pick refused: another picker or dialog holds the window")
            busy()
            return nil
        }
        return picked.result == .picked ? picked : nil
    }

    /// focusedClass names the window class holding the keyboard, for a log line that says where focus went.
    static func focusedClass() -> String {
        guard let focus = GetFocus() else { return "nothing" }
        var name = [WCHAR](repeating: 0, count: 64)
        let count = GetClassNameW(focus, &name, Int32(name.count))
        return count > 0 ? String(decoding: name.prefix(Int(count)), as: UTF16.self) : "a window"
    }

    /// canExposeWindow is whether Show to Other Hosts acts on this window: any but a server window whose catalog its
    /// server relays from another host, since a relay goes one hop (#763).
    var canExposeWindow: Bool { serverRemote?.mirror.catalog?.relay != true }

    /// openRemoteWindowFromUI is Window ▸ Open Remote Window…: the picked remote's window opens, or the one already showing it
    /// comes forward. It opens the window `serverKey` probed, as upstream's `openRemoteWindow(_:in:)` does, so a host that
    /// does not answer is waited for once.
    private func openRemoteWindowFromUI() {
        Task { @MainActor [weak self] in
            guard let self, let name = await pickRemote(prompt: L10n.t("remote.openWindowWhichHost"), action: L10n.t("remote.action.openWindow")),
                  let key = await serverKey(name, action: L10n.t("remote.action.openWindow")) else { return }
            let refusal = NativeApp.openServerWindow(key, asking: false)
            log(.outcome(refusal == nil), "native shell: open remote window \(name): \(refusal ?? "ok")")
            if let refusal { present(.notice("Open Remote Window: \(refusal)")) }
        }
    }

    /// recreateContainerFromUI is Session ▸ Remote ▸ Recreate Container…: after a confirmation, the picked docker record's container is
    /// removed and created again from its `create` table, as `agtermctl server recreate` does, and its open server window
    /// connects again, installing agterm-server into the new container.
    private func recreateContainerFromUI() {
        let names = RemoteCommands.current.conf?.containerNames ?? []
        Task { @MainActor [weak self] in
            guard let self else { return }
            var name = names.first
            if names.count > 1 {
                name = await pick(names.map { ControlPickItem(id: $0, label: $0) }, prompt: L10n.t("remote.recreateWhich"),
                                  action: L10n.t("remote.action.recreateContainer"))?.id
            }
            guard let name else { return }
            present(.confirm(L10n.t("remote.recreateConfirm", ["name": name]),
                             action: L10n.t("remote.recreate"))) { [weak self] answer in
                guard answer.buttonID == "ok" else { return }
                Task { @MainActor [weak self] in
                    let refusal = await Task.detached { RemoteHost(name: name).ensureContainer(recreate: true) }.value
                    guard let refusal else { return NativeApp.serverShell(name)?.reconnect() ?? () }
                    self?.present(.notice("Recreate Container: \(refusal)"))
                }
            }
        }
    }

    /// newRemoteSessionFromUI is Session ▸ Remote ▸ New Remote Session…: a session on the picked remote, through `session.remote.new` in
    /// its server window. The destination is captured when the item is chosen, as on macOS: the session goes into the
    /// server workspace named like this window's current one, else where the server's sidebar is.
    private func newRemoteSessionFromUI() {
        let workspace = localStore.workspaces.first { $0.id == localStore.currentWorkspaceID && !$0.isRoot }?.name
        Task { @MainActor [weak self] in
            guard let self, let name = await pickRemote(prompt: L10n.t("remote.newSessionWhichHost"), action: L10n.t("remote.action.newSession")),
                  let key = await serverKey(name, action: L10n.t("remote.action.newSession")) else { return }
            var args = ControlArgs(host: name)
            args.workspaceName = workspace
            // a Live sessions host's session is attached here, as on agterm-linux; agterm-server's lands in its window
            if let origin = NativeControl.serverParts(key).origin {
                args.originWindow = origin.uuidString
                let reply = await NativeControl.handle(ControlRequest(cmd: .sessionRemoteNew, args: args), host: self, version: "")
                log(.outcome(reply.ok), "native shell: new remote session on \(name): \(reply.ok ? "ok" : reply.error ?? "failed")")
                if !reply.ok { present(.notice("New Remote Session: \(reply.error ?? "no session on \(name)")")) }
                return
            }
            if let refusal = NativeApp.openServerWindow(key) { return present(.notice("New Remote Session: \(refusal)")) }
            guard let owner = await Self.connectedServerShell(key) else {
                return present(.notice("New Remote Session: no connection to \(name)"))
            }
            let reply = await NativeControl.handle(ControlRequest(cmd: .sessionRemoteNew, args: args), host: owner, version: "")
            log(.outcome(reply.ok), "native shell: new remote session on \(name): \(reply.ok ? "ok" : reply.error ?? "failed")")
            if !reply.ok { owner.present(.notice("New Remote Session: \(reply.error ?? "no session on \(name)")")) }
        }
    }

    /// connectedServerShell waits up to 30 s for `name`'s server window to connect, as a just-started server takes a while.
    /// The 30 s are the clock's: while a question is up a sleep can take far longer than asked (#588).
    private static func connectedServerShell(_ name: String) async -> NativeShell? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while clock.now < deadline {
            if let owner = NativeApp.serverShell(name), owner.server(name)?.remote.connected == true { return owner }
            if NativeApp.serverShell(name) == nil { return nil }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return nil
    }

    /// canRename is whether `id` takes a new name: a local session, or a server session while the server is connected.
    private func canRename(_ id: Foundation.UUID?) -> Bool {
        guard let id else { return false }
        return locals.contains { $0.id == id } || serverConnected(id)
    }

    func name(of id: Foundation.UUID) -> String? {
        sessionName(id) ?? namedWorkspace(id)?.name
    }

    /// sessionName is the name of the local or server session `id`, the one a session link selects.
    func sessionName(_ id: Foundation.UUID) -> String? {
        locals.first { $0.id == id }?.name ?? serverSession(id)?.displayName
    }

    /// namedWorkspace is the named workspace `id`, the local window's or a server's.
    private func namedWorkspace(_ id: Foundation.UUID) -> Workspace? {
        ([localStore] + servers.map(\.remote.store)).lazy.flatMap(\.workspaces).first { $0.id == id && !$0.isRoot }
    }

    func startRename(_ id: Foundation.UUID?) {
        guard let id, items[id] != nil ? canRename(id) : sidebarGroups.contains(where: { rowID(destination: $0) == id }) else { return }
        ownRename(id)
    }

    /// ownRename opens the drawn sidebar's field over `id`'s name, scrolled into view first.
    private func ownRename(_ id: Foundation.UUID) {
        guard let view = ownSidebar, let layout = ownLayout, let index = layout.entries.firstIndex(where: { $0.id == id }),
              let name = name(of: id) else { return }
        nt_sidebar_scroll_to(view, layout.offset(revealing: index, from: nt_sidebar_offset(view), viewport: nt_sidebar_viewport(view)), 0)
        let rect = layout.entries[index].name
        var box = [rect.x, rect.y, rect.width, rect.height]
        ownRenaming = id
        nt_sidebar_edit(view, &box, Array(name.utf16) + [0])
    }

    /// ownRenamed ends a rename: the text renames the local session here or the server's session there, and an empty
    /// one restores the automatic name.
    fileprivate func ownRenamed(keep: Bool, text: UnsafePointer<UInt16>?) {
        guard let id = ownRenaming else { return }
        ownRenaming = nil
        let name = keep ? text.map { String(decodingCString: $0, as: UTF16.self) } : nil
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let name { rename(id, to: name) }
            focus()
        }
    }


    private func rename(_ id: Foundation.UUID, to name: String) {
        if namedWorkspace(id) != nil {
            if !name.isEmpty { structure(.workspaceRename, target: id, ControlArgs(name: name)) }
            return
        }
        if localStore.session(withID: id)?.remotePresentation != nil { return renameAttachedFromUI(id, to: name) }
        if let index = locals.firstIndex(where: { $0.id == id }) {
            locals[index].customName = SessionNaming.customName(name)
            localStore.renameSession(id, to: name)
            rebuild()
            return
        }
        Task { @MainActor in _ = await perform(.renameSession(id, name: name), on: id) }
    }

    /// canRestart is whether `id` is a session whose program ended: a local one, or a server one while it is connected.
    /// revealDirectory is a local session's focused-pane folder while it exists here; a server's is on its own host, as on a Mac.
    private func revealDirectory(_ id: Foundation.UUID?) -> String? {
        guard let id, locals.contains(where: { $0.id == id }) else { return nil }
        return DirectoryPanelDefaults.existingDirectoryURL(for: localStore.session(withID: id)?.focusedCwd)?.withUnsafeFileSystemRepresentation {
            $0.map { String(cString: $0) }
        }
    }

    /// revealSession opens Explorer on the folder's parent with the folder selected, as Reveal in Finder does.
    func revealSession(_ id: Foundation.UUID) -> Bool {
        guard let directory = revealDirectory(id) else { return false }
        let path = directory.count > 3 && (directory.hasSuffix("\\") || directory.hasSuffix("/")) ? String(directory.dropLast()) : directory
        let arguments = "/select,\"\(path.replacingOccurrences(of: "/", with: "\\"))\""
        _ = ShellExecuteW(window, Array("open".utf16) + [0], Array("explorer.exe".utf16) + [0], Array(arguments.utf16) + [0], nil, SW_SHOWNORMAL)
        return true
    }

    private func canRestart(_ id: Foundation.UUID?) -> Bool {
        guard let id else { return false }
        if let local = locals.first(where: { $0.id == id }) { return local.exited }
        return serverConnected(id) && serverSession(id)?.ended == true
    }

    private func restartFromUI(_ id: Foundation.UUID?) {
        guard let id, canRestart(id) else { return }
        if let index = locals.firstIndex(where: { $0.id == id }) {
            locals[index].exited = false
            launch(locals[index])
            rebuild()
            focus()
            return
        }
        Task { @MainActor in _ = await perform(.restart(id, pane: .left, command: nil), on: id) }
    }

    private func canClose(_ id: Foundation.UUID?) -> Bool {
        // a server session closes while disconnected too: Detach needs no connection
        locals.contains { $0.id == id } || id.map(isServerSession) == true
    }

    private func closeFromUI(_ id: Foundation.UUID?) {
        guard let id, canClose(id) else { return }
        if serverSession(id) != nil {
            closeServerSession(id)
            return
        }
        guard let session = locals.first(where: { $0.id == id }) else { return }
        if settings.general.confirmCloseSession, !session.exited {
            present(.confirm(NativeMenu.closeLocalQuestion(session: session.name))) { [self] in if $0.buttonID == "ok" { closeLocal(id) } }
            return
        }
        closeLocal(id)
    }

    /// closeLocal closes a local session with its companions; the store picks what is shown next. With Settings ▸ General
    /// allowing undo the close is soft: Reopen Closed Item brings the same terminals back within the grace period.
    private func closeLocal(_ id: Foundation.UUID) {
        guard locals.contains(where: { $0.id == id }) else { return }
        if settings.general.undoClose {
            softClosed(localStore.softCloseSession(id))
        } else {
            localStore.closeSession(id)
            localsChanged(selectionMoved: false)
        }
    }

    /// softClosed follows a soft close: the closed terminals are parked, and swept once the grace period has ended them.
    private func softClosed(_ closed: Bool) {
        guard closed else { return }
        localsChanged(selectionMoved: false)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((AppStore.pendingCloseGraceInterval + 0.5) * 1_000_000_000))
            self?.localsChanged(selectionMoved: false)
        }
    }

    var localRecent: LocalRecent { LocalRecent(store: localStore, items: LocalWindow.recentClosed(stateDirectory: stateDirectory)) }

    /// reopenRecent reopens Recent Closed entry `index`, the newest when nil, and shows what it brought back.
    private func reopenRecent(_ index: Int?) {
        let recent = localRecent
        if index == nil, let attached = recent.newestRemote { return openAttachedRecent(attached.id) }
        let items = recent.list
        guard let item = index.map({ items.indices.contains($0) ? items[$0] : nil }) ?? items.first else { return }
        let reopened = recent.reopen(item.id)
        log(.outcome(reopened), "native shell: reopen \(item.kind.rawValue) \(item.title) [\(item.id)]: \(reopened ? "ok" : "failed")")
        if reopened { localsChanged(selectionMoved: true) }
    }

    /// undoClose undoes the newest close still inside its grace period: a local one, else a server row's Terminate, as
    /// a Mac's chord follows Reopen Closed Item (upstream ff0e37be). The selected session's server goes first.
    private func undoClose() {
        if localStore.undoPendingClose() { return localsChanged(selectionMoved: true) }
        let owner = selected.flatMap(server(of:))
        guard let server = ([owner].compactMap { $0 } + servers).first(where: { !$0.remote.actions.undoIDs.isEmpty }),
              let undo = server.remote.actions.takeUndo() else { return }
        Task { @MainActor in
            let response = await server.remote.perform(.undoClose(undo))
            log(.outcome(response.ok), "native shell: undo close on \(server.label): \(response.ok ? "ok" : response.error ?? "failed")")
        }
    }

    /// canUndoClose is whether Reopen Closed Item has a close to undo: a local one, or a server row's Terminate.
    private var canUndoClose: Bool {
        localStore.pendingCloseSummary != nil || servers.contains { !$0.remote.actions.undoIDs.isEmpty }
    }

    /// localsChanged follows a change to the local store: terminals start and end with their sessions, and when the
    /// session in view is gone, or `selectionMoved`, the store's selection is shown.
    func localsChanged(selectionMoved: Bool) {
        syncLocals()
        syncAttachedPresentations()
        let lost = selected.map { id in localStore.session(withID: id) == nil && serverSession(id) == nil } ?? false
        if lost { selected = nil }
        rebuild()
        guard lost || selectionMoved else { return }
        if let next = localStore.selectedSessionID, locals.contains(where: { $0.id == next }) {
            select(next)
        } else if lost || (localStore.selectedSessionID == nil && local(selected) != nil) {
            // a snooze that hid every session leaves the store with no selection, and the window its idle notice
            selected = nil
            catalogChanged()
            titleChanged()
        }
    }

    /// endLocal ends what runs in a local session that left the store.
    private func endLocal(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        dispose(locals.remove(at: index))
    }

    /// park hides a soft-closed session's terminals and overlays, which keep running until it is undone or swept.
    private func park(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        let closing = locals.remove(at: index)
        leaveView(closing)
        closing.terminals.forEach { $0.setVisible(false) }
        if let frame = closing.overlayFrame?.window { ShowWindow(frame, SW_HIDE) }
        if let frame = closing.pageFrame?.window { ShowWindow(frame, SW_HIDE) }
        parked[id] = closing
    }

    private func dispose(_ closing: LocalSession) {
        leaveView(closing)
        closing.overlayFrame?.destroy()
        closing.pageFrame?.destroy()
        attachedPages.end(closing.id)
        closing.terminals.forEach { DestroyWindow($0.window) }
    }

    private func leaveView(_ closing: LocalSession) {
        endInteractions(of: closing.stored)
        recentSessions.removeAll { $0 == closing.id }
        if dashboard?.members.contains(where: { $0.session == closing.id }) == true { dashboardSessionsChanged() }
    }

    var selectedOverlayHidden: Bool? {
        guard let selected else { return nil }
        if let overlay = serverOverlayState(for: selected)?.overlay { return overlay.hidden }
        let session = locals.first { $0.id == selected }
        return session?.pageOverlay?.hidden ?? session?.overlay?.state.hidden
    }

    /// windowSteps runs a session step `steps` times in one switch, for a held key whose repeats Windows merged: the
    /// selection moves that far in the sidebar's order, as that many separate steps would, and only the session it lands
    /// on is shown. False for any other command, which the terminal then runs once.
    func windowSteps(_ command: NativeMenu.Command, _ steps: Int) -> Bool {
        guard [.nextSession, .previousSession, .nextVisibleSession, .previousVisibleSession].contains(command) else { return false }
        heldSteps = max(steps, 1)
        defer { heldSteps = 1 }
        windowCommand(command)
        return true
    }

    func windowCommand(_ command: NativeMenu.Command) {
        log(heldSteps > 1 ? "native shell: \(command) x\(heldSteps)" : "native shell: \(command)")
        userMoves += 1
        defer { userMoves -= 1 }
        if [.attentionPalette, .editFlaggedSessions, .editFocusedWorkspaces].contains(command), pickPalette != nil { return }
        if dashboard != nil, ![.dashboard, .quickTerminal, .settings, .selectTheme, .about, .quit, .editKeymap, .editProfiles, .editRemotes, .reloadKeymap, .editGhosttyConfig, .reloadConfig, .editHooks, .reloadHooks, .openLog, .commandPalette, .toggleSidebar,
              .logLevel,
              .toggleFullscreen, .checkForUpdates].contains(command) {
            closeDashboard()
        }
        if zoomed, Self.leavesZoom(command) {
            zoom.clear()
            zoomChanged()
            // Close Session leaves the zoom and nothing else, as ⌘W does on a Mac
            if command == .closeSession { return }
        }
        switch command {
        case .toggleTerminalZoom: toggleZoom()
        case .toggleFullscreen: setFullscreen(!fullscreen)
        case .toggleSidebar:
            setSidebarVisible(!settings.sidebarVisible)
            focus()
        case .newSession: launchInSidebar(activeSidebarDestination)
        case .newRootSession: launchInSidebar(rootSidebarDestination)
        case .newServerSession: newServerSessionInFront()
        // the drawn sidebar's keyboard may stand on a workspace, which is what F2 renames there
        case .renameSession: startRename(ownSidebar.map { nt_sidebar_has_focus($0) != 0 } == true ? ownCaretID : selected)
        case .restartSession: restartFromUI(selected)
        case .revealSession: if let selected { _ = revealSession(selected) }
        case .closeSession:
            if let since = closeSessionCoalesced, Date().timeIntervalSince(since) < 0.25 { break }
            if dismissOverlayForCloseSession() {
                closeSessionCoalesced = Date()
            } else {
                closeFromUI(selected)
            }
        case .nextSession, .previousSession:
            var next: Foundation.UUID?
            for _ in 0..<heldSteps {
                guard let step = SessionSidebar.neighbor(of: next ?? selected, in: tagged, forward: command == .nextSession) else { break }
                next = step
            }
            if let next {
                select(next)
                focus()
                if Self.testStepDelay > 0 { Sleep(Self.testStepDelay) }
            }
        case .nextVisibleSession, .previousVisibleSession:
            let shown = shownSessionIDs
            var next: Foundation.UUID?
            for _ in 0..<heldSteps {
                // a step with nowhere further to go keeps the last one, as a separate press past it would
                guard let step = SessionSidebar.visibleNeighbor(of: next ?? selected, in: tagged, shown: shown,
                                                                forward: command == .nextVisibleSession) else { break }
                next = step
            }
            if let next {
                select(next)
                focus()
            }
        case .firstSession, .lastSession:
            if let next = command == .firstSession ? tagged.first : tagged.last, next != selected {
                select(next)
                focus()
            }
        case .sessionBack, .sessionForward:
            if stepHistory(forward: command == .sessionForward) != nil { focus() }
        case .find: if !zoomed, !coverTakesSearch() { showFindBar() }
        case .sessionPalette: openPalette(.sessions)
        case .commandPalette: openPalette(.commands)
        case .customCommandPalette:
            if paletteMode == .customCommands { closePalette(refocus: true) } else { openPalette(.customCommands) }
        case .editFlaggedSessions: openPalette(.flagEditor)
        case .editFocusedWorkspaces: openPalette(.focusEditor)
        case .goToSnoozed: showSnoozed()
        case .attentionPalette:
            if paletteMode == .attention { closePalette(refocus: true) } else { openPalette(.attention) }
        case .quit: NativeApp.quit()
        case .closeWindow: PostMessageW(window, UINT(WM_CLOSE), 0, 0)
        case .newWindow: NativeApp.newWindow()
        case .renameWindow: renameWindowFromUI()
        case .exposeWindow: if canExposeWindow { _ = NativeApp.setExposed(windowID, !NativeApp.isExposed(windowID)) }
        case .deleteWindow: deleteWindowFromUI()
        case .previousWindow, .nextWindow: NativeApp.stepWindow(command == .nextWindow ? .next : .previous, from: self)
        case .settings: showSettings()
        case .selectTheme: showSettings(tab: .appearance)
        case .about: showAbout()
        case .developerDocumentation: AppDialogs.open(NativeMenu.developerDocumentation, owner: window)
        case .editKeymap: Keys.edit(owner: window)
        case .editProfiles: editProfiles()
        case .editRemotes: editRemotes()
        case .resetLiveSessions: resetLiveFromMenu()
        case .reloadKeymap: Keys.reload(owner: window)
        case .editGhosttyConfig: editGhosttyConfig()
        case .reloadConfig: reloadConfig()
        case .editHooks: editHooks()
        case .reloadHooks: reloadHooks()
        case .checkForUpdates: NativeUpdates.shared.checkFromMenu()
        case .toggleSplit: splitKey(.leftRight)
        case .toggleHorizontalSplit: splitKey(.topBottom)
        case .closeSplit:
            guard let selected else { break }
            if forwardAttached(ControlRequest(cmd: .sessionSplitClose, target: selected.uuidString), row: selected, action: L10n.t("shell.action.closeSplit")) { break }
            closeSplit(selected)
        case .swapPanes: if let selected { swapPanes(selected) }
        case .focusLeftPane, .focusRightPane: focusPaneKey(split: command == .focusRightPane)
        case .toggleScratch: if let selected, canSplit(selected) { setScratch(selected, shown: !viewState.scratchShown, command: nil) }
        case .toggleOverlay:
            if let selected, let hidden = selectedOverlayHidden { setOverlayHidden(selected, !hidden) }
        case .reloadPage: if let target = pageReloadTarget { _ = reloadPage(target, current: true) }
        case .quickTerminal: toggleQuick()
        case .dashboard: toggleDashboard()
        case .previousAttention: stepAttention(forward: false)
        case .nextAttention: stepAttention(forward: true)
        case .reopenRecent: reopenRecent(nil)
        case .detachedSessions: openDetachedSessions()
        case .pairPhone: pairPhoneToCurrentWindow()
        case .attachRemote: attachRemoteFromUI()
        case .attachRemoteAttention: attachRemoteFromUI(scope: .attention)
        case .newRemoteSession: newRemoteSessionFromUI()
        case .openRemoteWindow: openRemoteWindowFromUI()
        case .recreateContainer: recreateContainerFromUI()
        case .openLog: openLog()
        case .performanceCounters: NativeApp.togglePerfCounters(owner: self)
        case .logLevel: pickLogLevel()
        case .undoClose: undoClose()
        case .clearStatus: clearStatus(selected)
        case .clearRecent: _ = localRecent.clear()
        case _ where command.isStructure:
            runStructure(command, session: selected, destination: activeSidebarDestination)
        default: visibleTerminal.perform(command)
        }
    }

    // MARK: workspaces

    /// structureWindow is the `--window` of a window-scoped action: the remote window the destination is on, nil for
    /// the local one.
    private func structureWindow(_ destination: SidebarDestination) -> String? {
        guard case .server(let group, _) = destination, let server = sidebarServer(group) else { return nil }
        return NativeControl.remoteWindowID(server.name).uuidString
    }

    /// structureWorkspace is the named workspace an action on `destination` means: its row's, or the selected
    /// session's while it is in one.
    private func structureWorkspace(_ destination: SidebarDestination) -> Foundation.UUID? { rowID(destination: destination) }

    /// runStructure does a workspace, flag or companion command for `session` (the selected one from a key) or for
    /// the row `destination` is; each goes through the control API, so it does what its `agtermctl` command does.
    private func runStructure(_ command: NativeMenu.Command, session: Foundation.UUID?, destination: SidebarDestination) {
        var args = ControlArgs()
        args.window = structureWindow(destination)
        let workspace = structureWorkspace(destination)
        switch command {
        case .newWorkspace:
            structure(.workspaceNew, target: nil, args) { [weak self] id in
                if let id { self?.startRename(id) }
            }
        case .renameWorkspace: startRename(workspace)
        case .openDirectory: openDirectory(destination)
        case .deleteWorkspace:
            guard let workspace, let named = namedWorkspace(workspace) else { return }
            if case .server(let group, _) = destination, let server = sidebarServer(group) {
                return deleteServerWorkspace(workspace, name: named.name, on: server)
            }
            guard !named.sessions.isEmpty else { return deleteWorkspace(workspace) }
            let question = L10n.t("dialog.deleteWorkspace", ["name": named.name, "count": "\(named.sessions.count)"])
            present(.confirm(question)) { [self] in if $0.buttonID == "ok" { deleteWorkspace(workspace) } }
        case .focusWorkspace:
            guard let target = focusTarget(workspace, session: session, destination: destination) else { return }
            structure(.workspaceFocus, target: target)
        case .toggleWorkspaceFilter: structure(.workspaceFilter, target: nil, args)
        case .expandWorkspaces: structure(.sidebarExpand, target: nil, args)
        case .collapseWorkspaces: structure(.sidebarCollapse, target: nil, args)
        case .toggleWorkspaceCollapse:
            guard let workspace, let named = namedWorkspace(workspace) else { return }
            let open = SidebarReveal.of(storeOf(destination)).state.isOpen(workspace, saved: named.isExpanded)
            structure(open ? .workspaceCollapse : .workspaceExpand, target: workspace, args)
        case .toggleFlaggedView: structure(.sidebarMode, target: nil, args)
        case .clearFlagged:
            let count = storeOf(destination).clearableFlagCount
            guard count > 0 else { return }
            let question = L10n.plural("dialog.clearFlagged", count: count)
            args.mode = "clear"
            present(.confirm(question)) { [self, args] in if $0.buttonID == "ok" { structure(.sessionFlag, target: nil, args) } }
        case .addToFocus:
            guard let target = focusTarget(workspace, session: session, destination: destination) else { return }
            setFocus(target, member: !storeOf(destination).focusedWorkspaceIDs.contains(target))
        case .clearFocus:
            storeOf(destination).focusedWorkspaceIDs.forEach { setFocus($0, member: false) }
        case .flagAllSessions:
            guard let workspace, namedWorkspace(workspace) != nil else { return }
            args.mode = storeOf(destination).workspaceAllFlagged(workspace) ? "off" : "on"
            structure(.workspaceFlag, target: workspace, args)
        case .previousWorkspace, .nextWorkspace:
            args.to = command == .nextWorkspace ? "next" : "prev"
            structure(.workspaceGo, target: nil, args)
        case .toggleFlag:
            guard let session else { return }
            args.window = nil
            args.mode = "toggle"
            structure(.sessionFlag, target: session, args)
        case .newCompanion:
            guard let session else { return }
            structure(.sessionCompanionNew, target: session)
        case .duplicateSession:
            guard let session else { return }
            structure(.sessionDuplicate, target: session)
        case .duplicateCompanion:
            guard let session else { return }
            structure(.sessionCompanionDuplicate, target: session)
        case .convertCompanion:
            guard let session else { return }
            structure(.sessionCompanionConvert, target: session)
        case _ where command.snoozePreset != nil:
            guard let session, let seconds = command.snoozePreset.flatMap(SessionSnooze.preset) else { return }
            args.until = Date().addingTimeInterval(seconds).timeIntervalSince1970
            structure(.sessionSnooze, target: session, args)
        case .chooseDefaultFolder:
            guard let container = defaultFolderContainer(workspace: workspace, session: session, destination: destination) else { return }
            chooseDefaultFolder(for: container, destination: destination)
        case .clearDefaultFolder:
            guard let container = defaultFolderContainer(workspace: workspace, session: session, destination: destination) else { return }
            setDefaultFolder(nil, workspace: container.id, destination: destination)
        case .setDefaultFolder:
            guard let session, let container = defaultFolderContainer(workspace: nil, session: session, destination: destination),
                  let folder = sessionFolder(session, in: storeOf(destination)) else { return }
            confirmDefaultFolder(folder, for: container, destination: destination)
        default: break
        }
    }

    /// defaultFolderContainer is what a row's Default Folder submenu sets: the workspace row, or the session's workspace,
    /// which for a top-level session is the root, the window's.
    private func defaultFolderContainer(workspace: Foundation.UUID?, session: Foundation.UUID?, destination: SidebarDestination) -> Workspace? {
        let store = storeOf(destination)
        if let workspace { return store.workspaces.first { $0.id == workspace } }
        return session.flatMap(store.workspace(forSession:))
    }

    /// sessionFolder is the folder Use This Session's Folder takes: a local session's while it exists, a server session's as
    /// that server reports it.
    private func sessionFolder(_ session: Foundation.UUID, in store: AppStore) -> String? {
        guard store !== localStore else { return revealDirectory(session) }
        guard let cwd = store.session(withID: session)?.focusedCwd, !cwd.isEmpty else { return nil }
        return cwd
    }

    /// chooseDefaultFolder asks for a workspace's folder: the folder picker for a local one, a path on the server for a
    /// server one, which this PC cannot browse.
    private func chooseDefaultFolder(for workspace: Workspace, destination: SidebarDestination) {
        guard destination.isLocal else {
            let initial = workspace.defaultDirectory ?? selected.flatMap { sessionFolder($0, in: storeOf(destination)) } ?? ""
            let label = workspace.isRoot ? L10n.t("defaultFolder.serverRoot") : L10n.t("defaultFolder.server", ["name": workspace.name])
            present(.prompt(caption: L10n.t("defaultFolder.caption"), label: label, initial: initial)) {
                [self] answer in
                guard answer.buttonID == "ok", let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                confirmDefaultFolder(text, for: workspace, destination: destination)
            }
            return
        }
        let start = workspace.defaultDirectory ?? revealDirectory(selected) ?? ""
        var path = [UInt16](repeating: 0, count: 32768)
        let title = Array((workspace.isRoot ? L10n.t("defaultFolder.chooseRoot") : L10n.t("defaultFolder.choose", ["name": workspace.name])).utf16) + [0]
        guard nt_pick_folder(UnsafeMutableRawPointer(window), title, Array(start.utf16) + [0], &path, Int32(path.count)) == 1 else { return }
        confirmDefaultFolder(String(decoding: path.prefix { $0 != 0 }, as: UTF16.self), for: workspace, destination: destination)
    }

    /// confirmDefaultFolder sets `folder` on `workspace` (the root is the window's), asking first when it replaces one.
    private func confirmDefaultFolder(_ folder: String, for workspace: Workspace, destination: SidebarDestination) {
        guard let current = workspace.defaultDirectory, current != folder else {
            return setDefaultFolder(folder, workspace: workspace.id, destination: destination)
        }
        let question = WorkspaceDefaultDirectory.replacePrompt(workspace: workspace.isRoot ? nil : workspace.name, current: current, new: folder)
        present(.confirm(question, action: L10n.t("defaultFolder.change"))) { [self] in
            if $0.buttonID == "ok" { setDefaultFolder(folder, workspace: workspace.id, destination: destination) }
        }
    }

    /// setDefaultFolder runs `workspace.default-dir` for the menus, so they do what `agtermctl` does, and says why it failed.
    private func setDefaultFolder(_ folder: String?, workspace: Foundation.UUID, destination: SidebarDestination) {
        var args = ControlArgs(cwd: folder, mode: folder == nil ? "clear" : "set")
        args.window = structureWindow(destination)
        let request = ControlRequest(cmd: .workspaceDefaultDir, target: workspace.uuidString, args: args)
        Task { @MainActor in
            let response = await NativeControl.structure(request, host: self)
            log(.outcome(response.ok), "native shell: workspace.default-dir \(workspace): \(response.ok ? "ok" : response.error ?? "failed")")
            if !response.ok { present(.notice(response.error ?? "The default folder could not be set.")) }
        }
    }

    private func structureState(session: Foundation.UUID?, destination: SidebarDestination) -> NativeMenu.Structure {
        let store = storeOf(destination)
        let workspace = structureWorkspace(destination)
        let stored = session.flatMap(store.session(withID:))
        var state = NativeMenu.Structure(workspace: workspace != nil, focused: workspace.map(store.focusedWorkspaceIDs.contains) ?? false,
                                         flagged: stored?.flagged, flaggedView: !store.showsOrdinaryTree, filtered: store.focusEnabled)
        if workspace == nil, stored != nil, let root = store.rootWorkspace?.id {
            state.rootFocus = store.focusedWorkspaceIDs.contains(root)
        }
        if let stored {
            state.canConvert = stored.parentID == nil && store.workspace(forSession: stored.id).map { $0.sessions.first?.id != stored.id } == true
        }
        state.canFilter = !store.focusedWorkspaceIDs.isEmpty
        state.canToggleFlaggedView = state.flaggedView || !store.flaggedSessions.isEmpty
        state.workspaceRows = store.showsOrdinaryTree && store.workspaces.contains { !$0.isRoot }
        state.canClearFlagged = store.clearableFlagCount > 0 && !store.marksBlocked
        state.canTint = !store.marksBlocked
        state.canOpenDirectory = canOpenDirectory(destination)
        let container = workspace.flatMap { id in store.workspaces.first { $0.id == id } } ?? session.flatMap(store.workspace(forSession:))
        state.defaultFolder = container?.defaultDirectory
        state.topLevel = workspace == nil && container?.isRoot == true
        state.sessionFolder = session.flatMap { sessionFolder($0, in: store) } != nil
        if let workspace {
            state.workspaceSessions = store.workspaceHasSessions(workspace)
            state.allFlagged = state.workspaceSessions && store.workspaceAllFlagged(workspace)
        }
        // what the row shows, so the item's title says what it does to a revealed row
        state.collapsed = workspace.flatMap { id in store.workspaces.first { $0.id == id } }
            .map { !SidebarReveal.of(store).state.isOpen($0.id, saved: $0.isExpanded) } ?? false
        return state
    }

    private var activeStructure: NativeMenu.Structure {
        structureState(session: selected, destination: activeSidebarDestination)
    }

    /// structureMenu is the sidebar menu's workspace section for the clicked row.
    /// structureMenu also returns what its Move to and Move Under items name: workspaces, and a companion's new parents.
    private func structureMenu(session: Foundation.UUID?, destination: SidebarDestination, batch: [Foundation.UUID] = [])
        -> (entries: [NativeMenu.Entry], targets: [Workspace], parents: [Foundation.UUID]) {
        let store = storeOf(destination)
        var state = structureState(session: session, destination: destination)
        if batch.count > 1 {
            // several marked sessions: Move to lists every workspace, and Flag reads Unflag only when all are flagged
            state.sessionCount = batch.count
            state.workspace = nil
            state.flagged = batch.allSatisfy { store.session(withID: $0)?.flagged == true }
            state.moveTargets = store.displayWorkspaces.map { $0.isRoot ? L10n.t("shell.topLevel") : $0.name }
            state.tints = batch.map { store.session(withID: $0)?.tint }
            state.tintPlacement = tintPlacement
            return (NativeMenu.structure(state, shortcuts: menuShortcuts), store.displayWorkspaces, [])
        }
        var targets = session.flatMap { store.workspace(forSession: $0) }.map { home in store.workspaces.filter { $0.id != home.id } } ?? []
        var parents: [Foundation.UUID] = []
        if let session, let parent = store.session(withID: session)?.parentID {
            // a companion's Move to promotes it, its own workspace included, and Move Under gives it another parent, as on a Mac
            targets = store.displayWorkspaces.filter { workspace in
                if case .success = store.canPromoteCompanion(session, to: .workspace(workspace.id, slot: nil)) { return true }
                return false
            }
            state.parents = store.displayWorkspaces.compactMap { workspace in
                let candidates = workspace.sessions.filter { candidate in
                    guard candidate.parentID == nil, candidate.id != parent else { return false }
                    if case .success = store.canMoveCompanion(session, under: candidate.id) { return true }
                    return false
                }
                guard !candidates.isEmpty else { return nil }
                parents += candidates.map(\.id)
                return NativeMenu.ParentGroup(workspace: workspace.isRoot ? L10n.t("shell.topLevel") : workspace.name, sessions: candidates.map(\.displayName))
            }
        }
        if session != nil { state.workspace = nil }
        state.moveTargets = targets.map { $0.isRoot ? L10n.t("shell.topLevel") : $0.name }
        if let session {
            state.tints = [store.session(withID: session)?.tint]
        } else if state.workspace == true, let id = structureWorkspace(destination) {
            state.tints = [store.workspaces.first { $0.id == id }?.tint]
        }
        state.tintPlacement = tintPlacement
        return (NativeMenu.structure(state, shortcuts: menuShortcuts), targets, parents)
    }

    /// activeStore is the tree of the window the selection is in, which a window-scoped command from a key acts on.
    var activeStore: AppStore { storeOf(activeSidebarDestination) }

    /// storeOf is the tree `destination` is in: the local window's or a server's.
    private func storeOf(_ destination: SidebarDestination) -> AppStore {
        guard case .server(let group, _) = destination, let server = sidebarServer(group) else { return localStore }
        return server.remote.store
    }

    // MARK: overlays

    /// placeOverlays lays each overlay over its session's area, shown only for the selected session while not hidden.
    /// A shown overlay disables the terminal under it, so a click beside a floating panel never reaches the session.
    func placeOverlays() {
        guard window != nil else { return }
        // the store places a waiting review on its own once a slot frees
        syncReviewPages()
        let area = sessionArea
        let stripColors = pageStripColors
        var remoteEnabled = true
        var backdrops: Set<Foundation.UUID> = []
        for session in locals {
            refreshPageOverlayState(session)
            if let page = session.pageOverlay {
                let shown = session.id == selected && !page.hidden && dashboard == nil && zoomSurface(of: session.id) == nil
                let floating = (page.sizePercent ?? 100) < 100
                if PaneMute.backdrop(shown: shown, sizePercent: page.sizePercent) { backdrops.insert(session.id) }
                let panel = NativeOverlay.panel(in: area, sizePercent: page.sizePercent), border = floating ? scaled(1) : 0
                let strip = reviewStrip(session.id, page: page.page, width: panel.width - 2 * border) ?? pageStrip(page.page)
                page.frame.place(panel, border: border, shown: shown, strip: strip, colors: stripColors)
                page.frame.showFailure(page.page, keysOff: page.page.loadState == .failed)
                session.terminals.forEach { EnableWindow($0.window, !shown && dashboard == nil) }
                continue
            }
            guard let overlay = session.overlay else {
                session.terminals.forEach { EnableWindow($0.window, dashboard == nil) }
                continue
            }
            let zoomed = zoomSurface(of: session.id)
            let shown = session.id == selected && !overlay.state.hidden && dashboard == nil && (zoomed == nil || zoomed == .overlay)
            let sizePercent = zoomed == .overlay ? nil : overlay.state.sizePercent
            let floating = (sizePercent ?? 100) < 100
            if PaneMute.backdrop(shown: shown, sizePercent: sizePercent) { backdrops.insert(session.id) }
            overlay.frame.place(NativeOverlay.panel(in: area, sizePercent: sizePercent), border: floating ? scaled(1) : 0, shown: shown)
            session.terminals.forEach { EnableWindow($0.window, !shown && dashboard == nil) }
        }
        for (sessionID, overlay) in serverOverlays {
            let zoomed = zoomSurface(of: sessionID)
            let shown = sessionID == selected && running == sessionID && !overlay.state.hidden && dashboard == nil && (zoomed == nil || zoomed == .overlay)
            let sizePercent = zoomed == .overlay ? nil : overlay.state.sizePercent
            let floating = (sizePercent ?? 100) < 100
            if PaneMute.backdrop(shown: shown, sizePercent: sizePercent) { backdrops.insert(sessionID) }
            overlay.frame.place(NativeOverlay.panel(in: area, sizePercent: sizePercent), border: floating ? scaled(1) : 0, shown: shown)
        }
        for (sessionID, page) in serverPageOverlays {
            refreshServerPageOverlayState(sessionID)
            let shown = sessionID == selected && running == sessionID && !page.hidden && dashboard == nil && zoomSurface(of: sessionID) == nil
            let floating = (page.sizePercent ?? 100) < 100
            if PaneMute.backdrop(shown: shown, sizePercent: page.sizePercent) { backdrops.insert(sessionID) }
            page.frame.place(NativeOverlay.panel(in: area, sizePercent: page.sizePercent), border: floating ? scaled(1) : 0, shown: shown,
                             strip: reviewStrip(sessionID, page: page.page, width: NativeOverlay.panel(in: area, sizePercent: page.sizePercent).width
                                 - 2 * (floating ? scaled(1) : 0)) ?? pageStrip(serverPageOverlays[sessionID]?.page ?? page.page), colors: stripColors)
            let overlay = serverPageOverlays[sessionID]?.page ?? page.page
            page.frame.showFailure(overlay, keysOff: overlay.loadState == .failed)
            if shown { remoteEnabled = false }
        }
        for id in Array(huds.keys) where hudStore(id)?.session(withID: id)?.hudActive != true { dropHudPanel(id) }
        for id in Array(huds.keys) {
            if let session = local(id) {
                placeLocalHud(session, in: area)
            } else {
                placeServerHud(id, in: area)
            }
        }
        if let running, let overlay = serverOverlays[running], selected == running, !overlay.state.hidden,
           zoomSurface(of: running) == nil || zoomSurface(of: running) == .overlay { remoteEnabled = false }
        // the grid takes every click and key, as a local session's terminals give way to it above
        enableServerDeck(remoteEnabled && dashboard == nil)
        paneBackdrops = backdrops
        applyPaneMute()
        // an ask draws above the overlays, and the find bar and the palette stay above both
        syncAskPanels()
        for panel in [findBar, palette?.assumingMemoryBound(to: HWND__.self)] where panel.map({ IsWindowVisible($0) }) == true {
            SetWindowPos(panel, nil, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE))
        }
    }

    /// hasFocus is whether the keyboard is in session `id`'s terminal or its overlay, which a change to the overlay
    /// then hands to whichever of them is in view.
    func hasFocus(_ id: Foundation.UUID) -> Bool {
        guard let focused = GetFocus() else { return false }
        if serverPageOverlays[id]?.frame.hasFocus == true || locals.first(where: { $0.id == id })?.pageFrame?.hasFocus == true { return true }
        if let overlay = serverOverlays[id] {
            if [overlay.terminal.window, overlay.frame.window].contains(focused) { return true }
        }
        if id == running, local(id) == nil {
            return inViewDeck.terminals.contains { $0.window == focused }
        }
        guard let session = locals.first(where: { $0.id == id }) else { return false }
        return (session.terminals.map(\.window) + [session.overlay?.terminal.window, session.overlay?.frame.window]).contains(focused)
    }

    /// dismissOverlayForCloseSession ends a shown overlay before Close Session touches the session underneath it.
    @discardableResult
    private func dismissOverlayForCloseSession() -> Bool {
        if let focused = GetFocus() {
            for (sessionID, overlay) in serverOverlays where !overlay.state.hidden {
                if focused == overlay.terminal.window || focused == overlay.frame.window {
                    removeServerOverlay(sessionID, frame: overlay.frame, notifyOrigin: true)
                    return true
                }
            }
            for session in locals {
                guard let overlay = session.overlay, !overlay.state.hidden else { continue }
                if focused == overlay.terminal.window || focused == overlay.frame.window {
                    removeOverlay(session.id, frame: overlay.frame)
                    return true
                }
            }
        }
        if let selected, let overlay = serverOverlays[selected], !overlay.state.hidden {
            removeServerOverlay(selected, frame: overlay.frame, notifyOrigin: true)
            return true
        }
        guard let selected,
              let overlay = locals.first(where: { $0.id == selected })?.overlay,
              !overlay.state.hidden
        else { return false }
        removeOverlay(selected, frame: overlay.frame)
        return true
    }

    private func overlayExited(_ id: Foundation.UUID, frame: OverlayFrame, code: Int) {
        guard let overlay = local(id)?.overlay, overlay.frame === frame else { return }
        // a held overlay keeps its slot but no longer runs, as a Mac's onExitHeld; a closing one clears on close
        if overlay.state.wait { localStore.clearProgress(token: frame.terminal.progressToken, reason: .exited) }
        localStore.recordOverlayExit(id, code: code)
        log("native shell: overlay of [\(id)] exited \(code)")
        if !overlay.state.wait { removeOverlay(id, frame: frame) }
    }

    // MARK: replica asks (catalog sessions and attached sessions)

    /// showReplicaAsk holds an ask the origin handed over on a row of `store`, shown once the row is; `answer` sends its
    /// outcome back on the row's stream.
    func showReplicaAsk(in store: AppStore, sessionID: Foundation.UUID, ask: PresentationAsk,
                        answer: @escaping @MainActor (PresentationFrame.Body) -> Void) -> Bool {
        guard store.presentReplicaAsk(ask, forSession: sessionID, answer: answer) else { return false }
        syncInteractions()
        rebuild()
        log("native shell: replica ask on [\(sessionID)]: \(ask.id)")
        return true
    }

    func dismissReplicaAsk(in store: AppStore, sessionID: Foundation.UUID, ref: PresentationAskRef) {
        store.dismissReplicaAsk(ref, forSession: sessionID)
        syncInteractions()
        rebuild()
    }

    func dismissReplicaAsk(ifShownFor sessionID: Foundation.UUID) {
        guard let session = hudStore(sessionID)?.session(withID: sessionID), session.askReplica else { return }
        session.releaseAsk()
        syncInteractions()
        rebuild()
    }

    // MARK: replica picks (catalog sessions and attached sessions)

    func showReplicaPick(sessionID: Foundation.UUID, pick: PresentationPick,
                         answer: @escaping @MainActor (PresentationFrame.Body) -> Void) -> Bool {
        guard pick.fitsFrame, !pick.items.isEmpty else { return false }
        guard SessionPickBook.shared.openReplica(pick, session: sessionID, window: windowID, controller: pickController,
                                               answer: answer) else { return false }
        if pick.follow == true { followSession(sessionID) }
        syncInteractions()
        rebuild()
        log("native shell: replica pick on [\(sessionID)]: \(pick.id)")
        return true
    }

    func dismissReplicaPick(sessionID: Foundation.UUID, ref: PresentationPickRef) {
        SessionPickBook.shared.dismissReplica(ref, session: sessionID)
        syncInteractions()
        rebuild()
    }

    /// openPickPalette lists `pick` in the palette: `--prompt` as the field's hint, `--query` in it selected, so the first
    /// keystroke replaces it, and the highlight on the `--select` item.
    func openPickPalette(_ pick: PendingPick) {
        guard let palette else { return }
        pickPalette = pick
        pickSeedQuery = pick.query ?? ""
        paletteMode = nil
        let cue = Array((pick.prompt ?? L10n.t("shell.selectCue")).utf16) + [0]
        let (left, top, width) = paletteFrame
        nt_palette_open(palette, cue, left, top, width)
        if let query = pick.query, !query.isEmpty { nt_palette_set_query(palette, Array(query.utf16) + [0]) }
        paletteQueryChanged()
    }

    /// dropPickPalette takes the palette down for a pick that ended elsewhere, without answering it.
    func dropPickPalette() {
        closePalette(refocus: !focusAsk())
    }

    /// resolvePick answers the palette's pick with the row run: an item, or the free text of a custom row.
    private func resolvePick(_ target: Palette.Target) {
        guard let pick = pickController.pending else { return }
        switch target {
        case .pickChoice(let id):
            guard let index = pick.items.firstIndex(where: { $0.id == id }) else { return }
            pickController.resolve(ControlPickResult(result: .picked, id: id, label: pick.items[index].label, index: index))
        case .pickCustom(let query):
            pickController.resolve(ControlPickResult(result: .custom, query: query))
        default:
            return
        }
        closePalette(refocus: true)
        syncInteractions()
        rebuild()
    }

    // MARK: replica HUDs (catalog sessions and attached sessions)

    /// showReplicaHud shows, updates or clears the HUD the origin mirrors on a row of `store`.
    func showReplicaHud(in store: AppStore, sessionID: Foundation.UUID, hud: PresentationHud?) {
        guard let session = store.session(withID: sessionID) else { return }
        guard let hud, hud.remaining != 0 else {
            clearBridgedHud(sessionID)
            return
        }
        if serverOverlays[sessionID] != nil,
           !(session.hudActive && session.remotePresentation?.hudBridged == true) { return }
        let spec = HudSpec(message: hud.spec.message, detail: hud.spec.detail, spinner: hud.spec.spinner,
                             backgroundColor: hud.spec.backgroundColor, textColor: hud.spec.textColor,
                             sizePercent: hud.spec.sizePercent, position: hud.spec.position,
                             hideAfter: hud.remaining ?? hud.spec.hideAfter, markdown: hud.spec.markdown, fontSize: hud.spec.fontSize,
                             sticky: hud.spec.sticky, frame: hud.spec.frame)
        let bridged = session.hudActive && session.remotePresentation?.hudBridged == true
        if !bridged && session.overlayActive && !session.hudActive { return }
        store.markViewerHud(forSession: sessionID, spec: spec)
        session.hudPaneIdentity = Self.replicaHudPane(hud.pane, in: session)
        upsertHudPanel(sessionID, spec: spec)
        store.markHudBridged(forSession: sessionID)
        armHudHide(sessionID, seconds: hud.remaining ?? hud.spec.hideAfter)
        // drawn over its session where that is on screen, as a local HUD: the origin's HUD selects nothing here (#888)
        placeOverlays()
        rebuild()
        log("native shell: replica HUD on [\(sessionID)]")
    }

    /// replicaHudPane is this window's identity for the pane an origin's HUD sits over (#887): an attached row maps the
    /// origin's identity, a server row uses it as it is. Nil, session-wide, for the scratch or a pane not laid out here,
    /// as a Mac's `showRemoteHud` resolves it.
    static func replicaHudPane(_ pane: PresentationPane?, in session: Session) -> Foundation.UUID? {
        guard case .identity(let remote)? = pane else { return nil }
        let identity = session.remotePresentation?.binding.localPane(forRemote: remote) ?? remote
        guard let role = session.paneRole(forIdentity: identity), session.rendersPane(role) else { return nil }
        return identity
    }

    // MARK: HUDs

    func hasScratch(_ id: Foundation.UUID) -> Bool {
        local(id).map { $0.scratch != nil } ?? (serverPane(.scratch, of: id) != nil)
    }

    func backgroundChanged(_ id: Foundation.UUID) {
        applyBackgrounds()
    }

    /// applyBackgrounds hands every pane the background its row gives it, a pane override over the session's (#126); a
    /// terminal redraws only when its own changed, so a swap, a restore or a new pane picks it up here.
    func applyBackgrounds() {
        let panes: [(NativePane, StatusPane)] = [(.primary, .left), (.split, .right), (.scratch, .scratch)]
        for session in locals {
            for (pane, status) in panes { session.pane(pane)?.watermark = session.stored.effectiveBackground(for: status) }
        }
        for id in serverDeck.keys {
            guard let row = serverRow(id)?.row else { continue }
            for (pane, status) in panes { serverPane(pane, of: id)?.watermark = row.effectiveBackground(for: status) }
        }
    }

    var reviews: HostReviews { NativeApp.reviews }

    var reviewStore: AppStore { servers.first?.remote.store ?? localStore }

    var remoteReviews: Set<Foundation.UUID> { Set(NativeApp.reviewHosts.keys) }

    func runRemoteReview(_ request: ControlRequest, id: Foundation.UUID) async -> ControlResponse {
        guard let host = NativeApp.reviewHosts[id], let command = request.remoteReview(id) else {
            return ControlResponse(ok: false, error: "\(request.cmd.rawValue): the host that keeps the review cannot be addressed")
        }
        return await originCommand(host, command.arguments, operands: command.operands)
    }

    func reviewChanged(_ id: Foundation.UUID?, opened: Bool) {
        if opened, let id, let session = reviewStore.session(withID: id) ?? localStore.session(withID: id), !reviewStore.snoozeHoldsDelivery(session),
           let sound = settings.blockedStatusSound {
            StatusSoundPlayer.shared.play(sound, source: "review.open")
        }
        placeOverlays()
        rebuild()
    }

    func hudStore(_ id: Foundation.UUID) -> AppStore? {
        local(id) != nil ? localStore : server(of: id)?.remote.store
    }

    func hudChanged(_ id: Foundation.UUID, rearm: Bool) {
        if let session = hudStore(id)?.session(withID: id), session.hudActive, let spec = session.hudSpec {
            upsertHudPanel(id, spec: spec)
            if rearm { armHudHide(id, seconds: spec.effectiveHideAfter) }
        } else {
            dropHudPanel(id)
        }
        placeOverlays()
        rebuild()
    }

    /// placeLocalHud lays a local HUD over its session, or over the pane now carrying its pane identity; a pane gone,
    /// or a session not on screen, leaves it unmounted.
    private func placeLocalHud(_ session: LocalSession, in area: NativeOverlay.Rect) {
        let stored = session.stored
        let layout = PaneLayout(area: area, split: session.splitTerminal == nil ? nil : session.split, divider: dividerThickness)
        var rect: NativeOverlay.Rect? = area
        var terminal = session.terminal
        if let identity = stored.hudPaneIdentity {
            switch stored.paneRole(forIdentity: identity) {
            case .left?: rect = layout.primary
            case .right?:
                rect = layout.split
                terminal = session.splitTerminal ?? terminal
            case nil: rect = nil
            }
        }
        let covered = session.scratchShown && session.scratch != nil
        let shown = session.id == selected && dashboard == nil && zoomSurface(of: session.id) == nil && !covered && rect != nil
        placeHud(session.id, in: rect ?? area, under: terminal, shown: shown)
    }

    /// placeServerHud lays a server row's HUD over the row, or over the pane carrying its pane identity, and leaves it
    /// unshown under the scratch, as `placeLocalHud` does for a local session.
    private func placeServerHud(_ id: Foundation.UUID, in area: NativeOverlay.Rect) {
        let shown = id == selected && running == id && dashboard == nil && !serverScratchShown(of: id)
        guard let row = serverRow(id)?.row, let identity = row.hudPaneIdentity, let role = row.paneRole(forIdentity: identity) else {
            return placeHud(id, in: area, under: remoteTerminal, shown: shown)
        }
        let layout = PaneLayout(area: area, split: serverSplit(of: id), divider: dividerThickness)
        let rect = role == .right ? layout.split : layout.primary
        placeHud(id, in: rect ?? area, under: role == .right ? remoteSplitTerminal : remoteTerminal, shown: shown && rect != nil)
    }

    private func upsertHudPanel(_ sessionID: Foundation.UUID, spec: HudSpec) {
        if huds[sessionID] == nil {
            let frame = OverlayFrame(parent: window, points: terminalPoints, dpi: dpi)
            // a HUD is a message about the session, never a place to type: only a Ctrl+click on a link it shows reaches it
            frame.passive = true
            frame.terminal.onLink = { [unowned self] raw, _ in openHudLink(raw, local: local(sessionID) != nil) }
            frame.terminal.sessionName = { [unowned self] in sessionName($0) }
            frame.terminal.paint(HudPainter.hideCursor)
            huds[sessionID] = HudPanel(frame: frame, spec: spec)
        }
        guard var hud = huds[sessionID] else { return }
        hud.spec = spec
        hud.body = nil
        let terminal = hud.frame.terminal
        terminal.background = spec.backgroundColor.flatMap { UInt32($0.dropFirst(), radix: 16) }
        let points = Float(spec.fontSize ?? Double(terminalPoints))
        if terminal.points != points { terminal.setFontSize(points) }
        huds[sessionID] = hud
    }

    /// placeHud sizes and anchors the panel in `area` as macOS does, measured in `terminal`'s cells, records that size
    /// for `tree`, and repaints the panel when its body changed.
    private func placeHud(_ sessionID: Foundation.UUID, in area: NativeOverlay.Rect, under terminal: NativeTerminal, shown: Bool) {
        guard var hud = huds[sessionID] else { return }
        let cells = terminal.cellMetrics
        let metrics = HudPlacement.metrics(cellWidth: Double(cells.width), cellHeight: Double(cells.height), padding: Double(cells.padding),
                                           area: area, terminalPoints: Double(terminal.points), spec: hud.spec)
        let size = HudLayout.panelSize(for: hud.spec, pane: metrics)
        if let store = hudStore(sessionID), let session = store.session(withID: sessionID) {
            store.setHudSize(sessionID, size: size, forcedWidthPercent: session.hudResizedWidthPercent)
        }
        hud.frame.place(HudPlacement.rect(for: hud.spec, size: size, in: area), border: hud.spec.frame ? scaled(1) : 0, shown: shown)
        let body = HudPainter.body(for: hud.spec, size: size, pane: metrics)
        guard body != hud.body else {
            if hud.frame.terminal.accessStale { hud.frame.terminal.publishAccess() }
            return
        }
        hud.body = body
        huds[sessionID] = hud
        paintHud(sessionID)
        hud.frame.terminal.publishAccess()
    }

    /// paintHud draws the current tick, and while a spinner shows, schedules the next one.
    private func paintHud(_ sessionID: Foundation.UUID) {
        guard var hud = huds[sessionID], let body = hud.body else { return }
        let frame = HudPainter.frame(body, tick: hud.tick)
        hud.frame.terminal.paint(frame.output)
        hud.spinTask?.cancel()
        hud.spinTask = frame.spins ? Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(frame.interval * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.huds[sessionID]?.tick += 1
            self.paintHud(sessionID)
        } : nil
        huds[sessionID] = hud
    }

    /// armHudHide closes the HUD after `seconds`, replacing the timer an earlier open or update armed.
    private func armHudHide(_ sessionID: Foundation.UUID, seconds: Double?) {
        huds[sessionID]?.hideTask?.cancel()
        huds[sessionID]?.hideTask = nil
        guard let seconds, seconds > 0, huds[sessionID] != nil else { return }
        huds[sessionID]?.hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(seconds, HudSpec.maxHideAfter) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.hudStore(sessionID)?.closeHud(sessionID)
            self.hudChanged(sessionID, rearm: false)
        }
    }

    /// clearBridgedHud takes down the HUD the presentation stream showed; one this window's agtermctl opened stays.
    func clearBridgedHud(_ sessionID: Foundation.UUID) {
        hudStore(sessionID)?.closeBridgedHud(forSession: sessionID)
        hudChanged(sessionID, rearm: false)
    }

    private func dropHudPanel(_ sessionID: Foundation.UUID) {
        guard let hud = huds.removeValue(forKey: sessionID) else { return }
        hud.hideTask?.cancel()
        hud.spinTask?.cancel()
        hud.frame.destroy()
    }

    // MARK: replica overlays (catalog sessions)

    private func showReplicaOverlay(on server: Server, sessionID: Foundation.UUID, overlay: PresentationOverlay) -> Bool {
        guard overlay.pane == nil, overlay.width == nil, overlay.height == nil else { return false }
        guard serverOverlays[sessionID] == nil, serverPageOverlays[sessionID] == nil else { return false }
        let command: String
        do {
            command = RemoteHost.commandLine(try RemoteSession.runJobCommand(host: server.remote.host.name, job: overlay.job, token: overlay.token))
        } catch {
            log(.warn, "native shell: replica overlay for [\(sessionID)]: \(error)")
            return false
        }
        let job = overlay.job
        guard server.remote.store.prepareReplicaOverlay(overlay, forSession: sessionID, closed: { [weak server] closedJob in
            server?.remote.answerPresentation(sessionID, .overlayClosed(PresentationOverlayChange(job: closedJob)))
        }) else { return false }
        server.remote.store.markViewerProgramOverlay(forSession: sessionID, command: command, sizePercent: overlay.sizePercent,
                                                   wait: overlay.wait)
        openServerReplicaOverlay(sessionID, job: job, command: command, wait: overlay.wait, sizePercent: overlay.sizePercent,
                                 background: NativeOverlay.background(overlay.backgroundColor))
        if overlay.follow { followSession(sessionID) }
        rebuild()
        log("native shell: replica overlay over server session [\(sessionID)]: \(job)")
        return true
    }

    private func openServerReplicaOverlay(_ id: Foundation.UUID, job: String, command: String, wait: Bool, sizePercent: Int?, background: UInt32?) {
        if selected != id { select(id) }
        let frame = OverlayFrame(parent: window, points: terminalPoints, dpi: dpi)
        let terminal = frame.terminal
        terminal.onWindowCommand = { [unowned self] in windowCommand($0) }
        terminal.onWindowSteps = { [unowned self] in windowSteps($0, $1) }
        wirePaste(terminal)
        terminal.onFontSize = { [unowned self] in setFontSize($0) }
        terminal.onExit = { [unowned self, weak frame] code in
            if let frame { serverOverlayExited(id, frame: frame, code: code) }
        }
        if wait {
            terminal.onCloseKey = { [unowned self, weak frame] in
                if let frame { removeServerOverlay(id, frame: frame, notifyOrigin: true) }
            }
        }
        terminal.onProgress = { [unowned self, weak terminal] in if let terminal { serverOverlayProgress(id, terminal, $0) } }
        terminal.background = background
        serverOverlays[id] = ServerOverlay(state: NativeOverlay(sizePercent: sizePercent, wait: wait), frame: frame, job: job)
        // the row's overlay slot names this terminal, so its reports count for the row as a Mac's remote window's do
        server(of: id)?.remote.store.session(withID: id)?.overlaySurface = terminal
        placeOverlays()
        terminal.start(command, environment: serverPaneEnvironment)
        // as on a Mac, a new overlay over the selected session takes the keyboard, wherever focus was in the window
        if GetForegroundWindow() == window { focus() }
    }

    private func serverOverlayExited(_ id: Foundation.UUID, frame: OverlayFrame, code: Int) {
        guard var slot = serverOverlays[id], slot.frame === frame else { return }
        log("native shell: replica overlay of [\(id)] exited \(code)")
        if slot.state.wait { server(of: id)?.remote.store.clearProgress(token: frame.terminal.progressToken, reason: .exited) }
        let hasReplica = server(of: id)?.remote.session(id)?.overlayReplica != nil
        if slot.state.wait {
            slot.exitCode = code
            serverOverlays[id] = slot
            server(of: id)?.remote.session(id)?.overlayExitCode = code
        } else {
            removeServerOverlay(id, frame: frame, notifyOrigin: hasReplica == true)
        }
    }

    /// serverOverlayProgress hands a server overlay's OSC 9;4 report to the store mirroring its row, under the overlay's
    /// own token; dropped while `progress-style` is off and once the terminal no longer holds the row's overlay slot.
    private func serverOverlayProgress(_ id: Foundation.UUID, _ terminal: NativeTerminal, _ report: ProgressReport) {
        guard TerminalAppearance.config.progressStyle, let store = server(of: id)?.remote.store, let row = store.session(withID: id),
              row.progressSlot(of: terminal) != nil else { return }
        store.reportProgress(report, token: terminal.progressToken, session: row)
    }

    private func serverOverlayOriginNotify(_ id: Foundation.UUID) -> Bool {
        server(of: id)?.remote.session(id)?.overlayReplica != nil
    }

    private func closeServerReplicaOverlay(_ id: Foundation.UUID, change: PresentationOverlayChange) {
        guard let slot = serverOverlays[id], slot.job == change.job else { return }
        removeServerOverlay(id, frame: slot.frame, notifyOrigin: false)
        rebuild()
    }

    private func resizeServerReplicaOverlay(_ id: Foundation.UUID, change: PresentationOverlayChange) {
        guard var slot = serverOverlays[id], slot.job == change.job else { return }
        slot.state.sizePercent = change.sizePercent
        serverOverlays[id] = slot
        server(of: id)?.remote.session(id)?.overlaySizePercent = change.sizePercent
        placeOverlays()
        rebuild()
    }

    private func clearServerReplicaOverlay(_ id: Foundation.UUID, notifyOrigin: Bool) {
        guard let slot = serverOverlays[id] else { return }
        removeServerOverlay(id, frame: slot.frame, notifyOrigin: notifyOrigin)
        rebuild()
    }

    // MARK: replica pages (catalog sessions)

    private func showReplicaPage(on server: Server, sessionID: Foundation.UUID, page offered: PresentationPage) -> String? {
        var page = offered
        // a page closed here comes back only as a lost one: it is closed again rather than shown
        if closedReplicaPages.contains(page.page) {
            server.remote.answerPresentation(sessionID, .pageClosed(PresentationPageChange(page: page.page, offer: page.offer)))
            log("native shell: a page closed here was offered again over server session [\(sessionID)]: \(page.page), closed again")
            return nil
        }
        // a window here draws no page in one pane: refused, a server's review in one would block its session unseen
        if case .review = page.source { page.pane = nil }
        guard page.pane == nil, page.width == nil, page.height == nil else { return PaneOverlayError.paneNotVisible }
        guard serverPageOverlays[sessionID] == nil, serverOverlays[sessionID] == nil else { return "overlay already open" }
        if case .forwarded = page.source { return "no free local port for the page's forward" }
        if let reason = server.remote.store.presentReplicaPage(page, forSession: sessionID) { return reason }
        guard let slot = server.remote.store.replicaPage(page.page, forSession: sessionID),
              slot.page.replicaOf != nil else { return "page not shown" }
        var channel: ReplicaPageServeClient?
        let reviewID = slot.page.source.reviewID
        if page.source.usesChannel, reviewID == nil {
            do {
                channel = try ReplicaPageServeClient.start(host: server.remote.host, token: page.token)
            } catch {
                server.remote.store.closeReplicaPage(page.page, forSession: sessionID)
                return "the origin cannot be reached for this page"
            }
        }
        let frame = PageOverlayFrame(parent: window, dataFolder: stateDirectory.appendingPathComponent("WebView2"), page: slot.page,
                                     sharedProfile: webPagesShared, tooltip: tooltip) { [weak self] in
            self?.closeOverlay(sessionID)
        }
        frame.applyTheme(pageTheme(sessionID, store: server.remote.store))
        frame.onHide = { [weak self] in self?.setOverlayHidden(sessionID, true) }
        frame.onNavigate = { [weak self] in self?.pageButton(sessionID, $0) }
        let pageID = slot.page.id
        frame.page.onEscape = { [weak self] in
            self?.pageEscape(self?.server(of: sessionID)?.remote.store.escapeAction(pageID), page: pageID, session: sessionID)
        }
        frame.page.onReload = { [weak self] in self?.windowCommand(.reloadPage) }
        frame.web?.onFailureReload = { [weak self] in _ = self?.reloadPage(sessionID, current: true) }
        frame.text?.onFailureReload = { [weak self] in _ = self?.reloadPage(sessionID, current: true) }
        frame.page.onFind = { [weak self] in self?.windowCommand(.find) }
        frame.page.onChord = { [weak self] in self?.pageChord($0) }
        frame.web?.onCtrlTab = { [weak self] in self?.pageCtrlTab(reverse: $0) }
        frame.web?.lendCtrlTab(slot.page.ctrlTab && slot.page.javascript)
        var overlay = slot.page
        overlay.loadState = .loading
        serverPageOverlays[sessionID] = ServerPageOverlay(page: overlay, sizePercent: page.sizePercent, hidden: false,
                                                          frame: frame, channel: channel, offer: page.offer, presentation: page)
        if let reviewID {
            if let reason = showServerReview(reviewID, on: server, sessionID: sessionID, token: page.token, frame: frame) {
                serverPageOverlays.removeValue(forKey: sessionID)
                frame.destroy()
                server.remote.store.closeReplicaPage(page.page, forSession: sessionID)
                return reason
            }
        } else {
            loadServerPageContent(on: server, sessionID: sessionID, presentation: page, frame: frame, channel: channel)
        }
        if page.follow { followSession(sessionID) }
        placeOverlays()
        rebuild()
        if selected == sessionID { focus() }
        log("native shell: replica page over server session [\(sessionID)]: \(page.page)")
        return nil
    }

    /// reloadServerPage loads a replica page's content again from its origin; false once the page is gone.
    func reloadServerPage(_ sessionID: Foundation.UUID) -> Bool {
        guard let slot = serverPageOverlays[sessionID], let server = server(of: sessionID) else { return false }
        if let text = slot.textPage {
            text.load()
        } else if let presentation = slot.presentation {
            loadServerPageContent(on: server, sessionID: sessionID, presentation: presentation, frame: slot.frame, channel: slot.channel)
        } else {
            slot.frame.reload()
        }
        return true
    }

    private func loadServerPageContent(on server: Server, sessionID: Foundation.UUID, presentation: PresentationPage,
                                       frame: PageOverlayFrame, channel: ReplicaPageServeClient?) {
        guard let slot = serverPageOverlays[sessionID] else { return }
        let pageID = slot.page.id
        loadReplicaPageContent(sessionID, pageID: pageID, presentation: presentation, frame: frame, channel: channel,
                               store: server.remote.store, host: server.name,
                               bridge: { [weak self] json in self?.serverPageBridgeRequest(sessionID, pageID: pageID, json: json) },
                               text: { [weak self] in self?.serverPageOverlays[sessionID]?.textPage = $0 })
    }

    /// loadReplicaPageContent loads a page another host serves into `frame`: a file page through `channel`, whose bridge
    /// requests go to `bridge`, and a text page through the controller handed to `text`. `store` holds the page's row.
    func loadReplicaPageContent(_ sessionID: Foundation.UUID, pageID: Foundation.UUID, presentation: PresentationPage,
                                frame: PageOverlayFrame, channel: ReplicaPageServeClient?, store: AppStore, host: String,
                                bridge: @escaping (String) -> Void, text attach: @escaping (any TextPageDriver) -> Void) {
        Task { @MainActor in
            // the channel lives as long as the page: the origin ends a page whose channel ends
            do {
                switch presentation.source {
                case .url(let text):
                    guard let url = HtmlSource.webURL(text) else {
                        throw PageLoadFailure.invalidURL
                    }
                    // its own scripts run only with --js (#865); with them, --esc hears of an Esc they left unhandled, as a
                    // viewer does, and without them WebView2 reads Esc itself
                    let escapeKeys = presentation.esc != nil && presentation.javascript
                    frame.web?.configure(scripts: escapeKeys ? PageEscapeKeys.script : nil, pageScripts: presentation.javascript, blockNetwork: false)
                    frame.web?.load(url: url)
                case .file(let path, _):
                    guard let channel else { throw PageLoadFailure.noChannel }
                    // an accepting page's bridge runs on the server, so its files are copied there
                    let accepts = presentation.acceptFiles == true && presentation.javascript
                    // a page another host serves offers expose and emit as stand-ins; its events go to that host
                    frame.web?.setStartScript(Self.pageStartScript(javascript: presentation.javascript, acceptsFiles: accepts,
                                                                   members: .replica))
                    if accepts {
                        frame.web?.fileDrop = pageFileDrop(sessionID, frame: frame, origin: host, relayWindow: store.session(withID: sessionID)?.relayWindow)
                    }
                    frame.web?.onMessage = bridge
                    // the server serves what the page's grant admits, as it does a Mac's
                    frame.web?.load(page: pageID, path: path, local: false, scripts: presentation.javascript) { address in
                        guard let file = HtmlPageAddress.path(of: address, page: pageID) else { return nil }
                        return try? await channel.fetch(path: file)
                    }
                case .image(let path, _, _):
                    guard let channel else { throw PageLoadFailure.noChannel }
                    let fetched = try await channel.fetch(path: path)
                    let file = try Self.writeTempPageData(fetched.data, path: path)
                    frame.web?.configure(scripts: PageEscapeKeys.script, pageScripts: true, blockNetwork: false)
                    frame.web?.load(file: file)
                case .text(let path, let line):
                    guard let channel else { throw PageLoadFailure.noChannel }
                    if let native = frame.text {
                        let text = NativeTextController(page: native, store: store, sessionID: sessionID, pageID: pageID,
                                                        path: path, line: line, channel: channel)
                        text.onChange = { [weak self] in self?.textPageChanged(sessionID) }
                        text.onScreen = { [weak self] in self?.pageOnScreen(sessionID) ?? false }
                        attach(text)
                        text.load()
                        return
                    }
                    guard let web = frame.web else { return }
                    let text = TextPageController(page: web, store: store, sessionID: sessionID, pageID: pageID,
                                                  path: path, line: line, assets: pageAssets, channel: channel)
                    web.textPage = text
                    text.onChange = { [weak self] in self?.textPageChanged(sessionID) }
                    text.onScreen = { [weak self] in self?.pageOnScreen(sessionID) ?? false }
                    attach(text)
                    text.load()
                    return
                case .markdown(let path):
                    guard let channel else { throw PageLoadFailure.noChannel }
                    if let native = frame.text {
                        let text = NativeMarkdownController(page: native, store: store, sessionID: sessionID, pageID: pageID, path: path,
                                                            channel: channel)
                        text.onChange = { [weak self] in self?.textPageChanged(sessionID) }
                        text.openHeadings = { [weak self] in self?.openHeadings($0, current: $1, go: $2, done: $3) }
                        attach(text)
                        text.load()
                        return
                    }
                    guard let web = frame.web else { throw PageLoadFailure.unreadable }
                    let assets = pageAssets
                    let text = TextPageController(page: web, store: store, sessionID: sessionID, pageID: pageID,
                                                  path: path, line: nil, assets: assets, channel: channel) {
                        guard let fetched = try? await channel.fetch(path: path),
                              let markdown = String(data: fetched.data, encoding: .utf8) else { return .failure(PageFailure("unreadable markdown file: \(path)")) }
                        // pictures come over the page channel as the Mac's replica fetches them; the origin judges each
                        return await FilePageContent.remoteMarkdown(markdown, path: path, assets: assets) {
                            try? await channel.fetch(path: $0).data
                        }
                    }
                    web.textPage = text
                    text.onChange = { [weak self] in self?.textPageChanged(sessionID) }
                    attach(text)
                    text.load()
                    return
                case .document(let path):
                    guard let channel else { throw PageLoadFailure.noChannel }
                    let fetched = try await channel.fetch(path: path)
                    let content = try FilePageContent.document(fetched.data, path: path).get()
                    frame.web?.configure(scripts: nil, pageScripts: content.pageScripts, blockNetwork: true)
                    frame.web?.load(document: content.html)
                case .pdf(let path):
                    guard let channel else { throw PageLoadFailure.noChannel }
                    let fetched = try await channel.fetch(path: path)
                    guard PdfPage.isPdf(fetched.data) else { throw PageLoadFailure.unreadable }
                    let file = try Self.writeTempPageData(fetched.data, path: path)
                    frame.web?.configure(scripts: nil, pageScripts: false, blockNetwork: true)
                    frame.web?.load(file: file)
                case .forwarded:
                    return
                case .review:
                    // an attached row's hello (WindowsPresentation.attachedKinds) lists no page.review kind, so its origin never sends one
                    throw PageLoadFailure.unreadable
                case .folder:
                    // no hello of this app lists page.folder yet (#992)
                    throw PageLoadFailure.unreadable
                }
            } catch {
                store.failHtmlOverlay(pageID, error: String(describing: error))
            }
        }
    }

    /// serverPageBridgeRequest sends a file page's request to its origin, which places and runs it as a Mac's replica
    /// page does, and settles the page's promise with the reply. A document it navigated to past its origin is refused.
    private func serverPageBridgeRequest(_ sessionID: Foundation.UUID, pageID: Foundation.UUID, json: String) {
        guard let slot = serverPageOverlays[sessionID], slot.page.id == pageID else { return }
        replicaBridgeRequest(json, frame: slot.frame, channel: slot.channel)
    }

    /// replicaBridgeRequest sends a replica file page's bridge request to the host serving it through `channel`.
    func replicaBridgeRequest(_ json: String, frame: PageOverlayFrame, channel: ReplicaPageServeClient?) {
        guard let message = WindowsHtmlBridgeScripts.request(fromMessage: json) else { return }
        guard frame.web?.servedPath() != nil else {
            Task { @MainActor in
                _ = await frame.web?.execute(WindowsHtmlBridgeScripts.failureScript(id: message.id, error: "navigation left the page"))
            }
            return
        }
        guard let channel else { return }
        let request = String(decoding: message.request, as: UTF8.self)
        Task { @MainActor in
            let script: String
            do {
                script = WindowsHtmlBridgeScripts.replyScript(id: message.id, raw: try await channel.bridge(request: request))
            } catch {
                script = WindowsHtmlBridgeScripts.failureScript(id: message.id, error: "\(error)")
            }
            _ = await frame.web?.execute(script)
        }
    }

    private enum PageLoadFailure: Error {
        case invalidURL, noChannel, unreadable
    }

    /// writeTempPageData keeps the file's own name inside a folder of its own, since a viewer titles the page by it.
    private static func writeTempPageData(_ data: Data, path: String) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let url = folder.appendingPathComponent(name.isEmpty ? "page.bin" : name)
        try data.write(to: url, options: .atomic)
        return url.path
    }

    private func refreshServerPageOverlayState(_ sessionID: Foundation.UUID) {
        guard var slot = serverPageOverlays[sessionID], let server = server(of: sessionID) else { return }
        var page = slot.page
        page.loadState = slot.frame.loadState()
        page.loadError = slot.frame.loadError()
        if page.loadState == .loaded {
            let history = slot.frame.history
            page.current = HtmlPageLocation.pageInfo(page, shown: slot.frame.address(), title: slot.frame.documentTitle(),
                                                     canGoBack: history.back, canGoForward: history.forward)
        }
        let prior = slot.page.loadState
        slot.page = page
        serverPageOverlays[sessionID] = slot
        server.remote.store.setHtmlLoadState(page.id, state: page.loadState, error: page.loadError)
        if let current = page.current { server.remote.store.setHtmlPage(page.id, current) }
        if page.replicaOf != nil, page.loadState != prior || page.current != nil {
            reportReplicaPageState(sessionID: sessionID, local: page.id)
        }
    }

    private func reportReplicaPageState(sessionID: Foundation.UUID, local: Foundation.UUID) {
        guard let server = server(of: sessionID), let slot = serverPageOverlays[sessionID],
              var state = server.remote.store.replicaPageState(local, appliedSeq: slot.appliedSeq) else { return }
        state.offer = slot.offer
        server.remote.answerPresentation(sessionID, .pageState(state))
    }

    private func closeReplicaPage(sessionID: Foundation.UUID, change: PresentationPageChange) {
        if change.reason == PresentationPageChange.channelLost,
           let slot = serverPageOverlays[sessionID], slot.page.replicaOf?.uuidString == change.page {
            serverPageOverlays[sessionID]?.channel?.close()
        }
        server(of: sessionID)?.remote.store.closeReplicaPage(change.page, forSession: sessionID)
        rebuild()
    }

    private func applyReplicaPageCommand(on server: Server, sessionID: Foundation.UUID, command: PresentationPageCommand) {
        guard server.remote.store.replicaPage(command.page, forSession: sessionID) != nil else { return }
        switch command.action {
        case .hide, .show:
            server.remote.store.setReplicaPageHidden(command.page, forSession: sessionID, hidden: command.action == .hide)
            if var slot = serverPageOverlays[sessionID] {
                slot.hidden = server.remote.session(sessionID)?.overlayHidden ?? false
                serverPageOverlays[sessionID] = slot
                placeOverlays()
                rebuild()
            }
        case .resize:
            server.remote.store.resizeReplicaPage(command.page, forSession: sessionID, sizePercent: command.sizePercent,
                                                  points: command.points, merge: command.merge == true)
            if var slot = serverPageOverlays[sessionID] {
                slot.sizePercent = server.remote.session(sessionID)?.overlaySizePercent
                serverPageOverlays[sessionID] = slot
                placeOverlays()
                rebuild()
            }
        case .follow, .wrap, .expand, .search, .changes, .files:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let response = if let action = TextPageAction(command) {
                    await NativeControl.runTextAction(action, session: sessionID, host: self)
                } else {
                    ControlResponse(ok: false, error: "invalid text page command")
                }
                guard var slot = serverPageOverlays[sessionID] else { return }
                slot.appliedSeq = max(slot.appliedSeq, command.seq)
                serverPageOverlays[sessionID] = slot
                let state = server.remote.store.replicaPageState(slot.page.id, appliedSeq: command.seq)
                server.remote.answerPresentation(sessionID, .pageResult(PresentationPageResult(
                    page: command.page, seq: command.seq, ok: response.ok, text: response.result?.text, error: response.error,
                    state: state?.text, offer: slot.offer)))
            }
            return
        default:
            break
        }
        guard var slot = serverPageOverlays[sessionID] else { return }
        slot.appliedSeq = max(slot.appliedSeq, command.seq)
        serverPageOverlays[sessionID] = slot
        reportReplicaPageState(sessionID: sessionID, local: slot.page.id)
    }

    func replicaPageReleased(local: Foundation.UUID, origin: Foundation.UUID) {
        guard let (sessionID, slot) = serverPageOverlays.first(where: { $0.value.page.id == local }) else { return }
        let focused = slot.frame.hasFocus
        serverPageOverlays.removeValue(forKey: sessionID)
        closedReplicaPages.append(origin.uuidString)
        if closedReplicaPages.count > 32 { closedReplicaPages.removeFirst() }
        // the origin hears of the close before the page's channel ends, as a Mac's replica tells it: a channel that ends
        // first reads there as lost, and a loaded page lost is offered here again (#994)
        server(of: sessionID)?.remote.answerPresentation(sessionID, .pageClosed(PresentationPageChange(
            page: origin.uuidString, offer: slot.offer)))
        release(slot)
        placeOverlays()
        rebuild()
        if focused { focus() }
    }

    private func clearServerPageOverlay(_ id: Foundation.UUID, notifyOrigin _: Bool) {
        // a review this PC keeps stays over the session through a lost connection
        let keptHere = reviewPages[id] != nil && serverPageOverlays[id]?.page.replicaOf == nil
        if !keptHere, let slot = serverPageOverlays.removeValue(forKey: id) {
            release(slot)
            if slot.page.replicaOf == nil { server(of: id)?.remote.store.closeOverlay(id) }
        }
        if let session = server(of: id)?.remote.session(id) {
            server(of: id)?.remote.store.closeReplicaPages(of: session)
        }
        placeOverlays()
        rebuild()
    }

    private func removeServerOverlay(_ id: Foundation.UUID, frame: OverlayFrame, notifyOrigin: Bool) {
        guard let slot = serverOverlays[id], slot.frame === frame else { return }
        let focused = hasFocus(id)
        serverOverlays.removeValue(forKey: id)
        if let server = server(of: id) {
            server.remote.store.clearProgress(token: frame.terminal.progressToken, reason: .closed)
            if let row = server.remote.store.session(withID: id), row.overlaySurface === frame.terminal { row.overlaySurface = nil }
            server.remote.store.clearReplicaOverlay(forSession: id, notifyClosed: notifyOrigin)
            server.remote.store.clearViewerProgramOverlay(forSession: id, exitCode: slot.exitCode)
        }
        frame.destroy()
        placeOverlays()
        rebuild()
        if focused { focus() }
    }

    /// removeOverlay ends the overlay `frame` holds, if it is still the session's.
    private func removeOverlay(_ id: Foundation.UUID, frame: OverlayFrame) {
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].overlayFrame === frame else { return }
        let focused = hasFocus(id)
        locals[index].overlayFrame = nil
        localStore.closeOverlay(id)
        frame.destroy()
        placeOverlays()
        if focused { focus() }
    }

    // MARK: sidebar

    func scaled(_ value: Int32) -> Int32 { MulDiv(value, Int32(dpi), 96) }

    var terminalsShown: [NativeTerminal] { serverDeckTerminals + locals.flatMap(\.terminals) }

    /// allTerminals adds the overlays', server overlays', and the quick terminal's, which draw and size as the sessions' do.
    private var allTerminals: [NativeTerminal] {
        terminalsShown + locals.compactMap { $0.overlay?.terminal } + serverOverlays.values.map(\.terminal) + [quick?.terminal].compactMap { $0 }
    }

    /// selectedTerminal is the selected session's pane in view, under any overlay.
    private var selectedTerminal: NativeTerminal { locals.first { $0.id == selected }?.onScreen ?? serverOnScreen }

    /// visibleTerminal is what the keyboard and the terminal commands reach: a shown overlay, else the session.
    var visibleTerminal: NativeTerminal {
        if let selected, let overlay = serverOverlays[selected], running == selected, !overlay.state.hidden { return overlay.terminal }
        guard let overlay = locals.first(where: { $0.id == selected })?.overlay, !overlay.state.hidden else { return selectedTerminal }
        return overlay.terminal
    }

    /// clientRect is the client the panes are laid out in. A minimized window's client is empty, and panes laid out in
    /// it shrank every pty to one cell, so while iconic it is the client of the window as it will restore.
    var clientRect: RECT {
        var client = RECT()
        guard IsIconic(window) else {
            GetClientRect(window, &client)
            return client
        }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        guard GetWindowPlacement(window, &placement) else { return client }
        var frame = placement.rcNormalPosition
        // the client keeps the side and bottom frame (clientArea); a maximized one fills the work area
        var border = Self.frameThickness(window)
        if placement.flags & UINT(WPF_RESTORETOMAXIMIZED) != 0 {
            var monitor = MONITORINFO()
            monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
            if GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) {
                frame = monitor.rcWork
                border = 0
            }
        }
        return RECT(left: 0, top: 0, right: max(frame.right - frame.left - 2 * border, 1), bottom: max(frame.bottom - frame.top - border, 1))
    }

    func layout() {
        guard window != nil else { return }
        let client = clientRect
        let width = sidebarWidth
        let sidebarVisibility = sidebarShown ? SW_SHOW : SW_HIDE
        ShowWindow(ownSidebar?.assumingMemoryBound(to: HWND__.self), sidebarVisibility)
        let footer = Set(footerShown(Array(footerButtons.keys)))
        for (command, button) in footerButtons { ShowWindow(button, footer.contains(command) ? sidebarVisibility : SW_HIDE) }
        let notices = noticeMessages
        laidOutNotices = notices
        laidOutMark = windowMark
        noticeWindow?.state.update(notices)
        let content = contentSpan
        noticeWindow?.place(y: noticeWindow?.state.position == .bottom ? content.bottom : titleBar.contentTop, width: client.right)
        let footerTop = max(content.top, content.bottom - scaled(30))
        let panelTop = footerTop - sidebarPanelHeight(column: footerTop - content.top)
        MoveWindow(ownSidebar?.assumingMemoryBound(to: HWND__.self), 0, content.top, width, panelTop - content.top, true)
        placeSidebarPanel(RECT(left: 0, top: panelTop, right: width, bottom: footerTop))
        if ownSidebar != nil { pushOwnSidebar() }
        footerStrip = sidebarVisibility == SW_SHOW ? RECT(left: 0, top: footerTop, right: width, bottom: content.bottom) : RECT()
        layoutSidebarFooter(width: width, top: footerTop, height: content.bottom - footerTop)
        placeSessions()
        let findWidth = min(scaled(280), max(client.right - width - scaled(24), scaled(80)))
        MoveWindow(findBar, client.right - findWidth - scaled(16), content.top + scaled(8), findWidth, scaled(28), true)
        updateTips()
        invalidateTitleBar()
        if paletteMode != nil || pickPalette != nil { placePalette() }
    }

    /// noticeMessages are each server's notice: its bootstrap step while one runs, else its catalog connection's.
    private var noticeMessages: [NoticeBar.Message] {
        [NativeApp.unreadableSettingsNotice, NativeApp.liveResetNotice, NativeApp.remotesNotice, NativeApp.agentHooksNotice, NativeApp.defaultShellNotice,
         NativeUpdates.shared.notice, windowFileNotice,
         serverName.flatMap { RemoteForwards.notice(NativeControl.serverParts($0).name) }].compactMap { $0 } + servers.compactMap { server in
            // a login the user cancelled or whose host key they refused is told as that, ahead of the failure it caused
            if server.remote.logins.paused, let cancelled = server.remote.logins.cancelled {
                return NoticeBar.Message(source: server.name, text: Askpass.heldNotice(host: server.label, reason: cancelled),
                                         severity: .warning, actions: [.retry, .editRemotes, .openLog])
            }
            if let bootstrap = server.bootstrapNotice {
                guard server.attempt != nil, bootstrap.severity == .progress, !bootstrap.actions.contains(.stop) else { return bootstrap }
                return NoticeBar.Message(source: bootstrap.source, text: bootstrap.text, severity: .progress, actions: bootstrap.actions + [.stop])
            }
            let state = server.remote.mirror.state
            if server.remote.logins.paused, !state.isRefused {
                return NoticeBar.Message(source: server.name, text: RemoteCatalogMirror.pausedNotice(host: server.label), severity: .error,
                                         actions: [.retry, .openLog])
            }
            guard let text = state.windowNotice(host: server.label) else { return nil }
            let connecting = state == .connecting
            return NoticeBar.Message(source: server.name, text: text, severity: connecting ? .progress : .error,
                                     actions: connecting ? [] : [.openLog])
        }
    }

    /// windowFileNotice says what became of a local window's saved file that did not read at launch.
    private var windowFileNotice: NoticeBar.Message? {
        guard serverName == nil, let problem = LocalWindow.problems[windowID] else { return nil }
        return NoticeBar.Message(source: "window-file", text: problem.notice, severity: .error, actions: [.showFile, .openLog])
    }

    private func makeNoticeBar() {
        let bar = NoticeBarWindow(parent: window, position: settings.noticeBarPosition, dpi: dpi, tooltip: tooltip)
        bar.colors = { [unowned self] in NoticeBar.colors(chromePalette, theme: TerminalAppearance.selected, severity: $0) }
        bar.area = { [unowned self] in (titleBar.contentTop, clientRect.bottom) }
        bar.onAction = { [unowned self] in noticeAction($0, $1) }
        bar.onPosition = { [unowned self] in setNoticePosition($0) }
        bar.onDismiss = { [unowned self] in _ = dismissNotice() }
        noticeWindow = bar
    }

    /// noticeAction runs a notice's button: Retry probes its server again, Install reinstalls it, Restart WSL terminates
    /// the distribution so lingering starts its user manager and the server again before the probe, Open Log opens the log,
    /// Edit Remotes… opens remotes.conf, which holds the remote's command (#588).
    private func noticeAction(_ message: NoticeBar.Message, _ action: NoticeBar.Action) {
        log("native shell: notice action \(action.rawValue) for \(message.source)")
        switch action {
        case .openLog: openLog()
        case .editRemotes: editRemotes()
        case .openSettings: showSettings(tab: .general)
        case .showFile:
            guard let path = LocalWindow.problems[windowID]?.path else { return }
            let arguments = "/select,\"\(TerminalLink.native(path))\""
            _ = ShellExecuteW(window, Array("open".utf16) + [0], Array("explorer.exe".utf16) + [0], Array(arguments.utf16) + [0], nil, SW_SHOWNORMAL)
        case .stop: server(message.source)?.attempt?.end("stopped")
        case .keepWaiting:
            guard let server = server(message.source), let attempt = server.attempt else { return }
            server.bootstrapNotice = NoticeBar.Message(source: server.name, text: L10n.t("remote.checking", ["host": server.label]), severity: .progress)
            layout()
            armOverdue(server, attempt, giveUpAfter: nil)
        case .retry, .install:
            guard let server = server(message.source) else { return }
            if action == .retry, server.remote.logins.paused { return resumeServerLogins(server) }
            if let running = server.attempt, action == .retry {
                server.retryAfterStop = true
                running.end("restarted")
                return
            }
            prepareAndConnect(server, forceInstall: action == .install)
        case .restartDistribution:
            guard let server = server(message.source) else { return }
            server.bootstrapNotice = NoticeBar.Message(source: server.name, text: L10n.t("server.restartingDistribution", ["place": server.label]), severity: .progress)
            layout()
            let command = RemoteCommands.current.command(for: server.name).map(RemoteHost.commandLine) ?? ""
            let distribution = NativeOverlay.distribution(of: command) ?? server.name
            DispatchQueue.global().async {
                let line = "wsl.exe --terminate " + WindowsCommandLine.quoted(distribution)
                let status = (try? HiddenProcess(commandLine: line, captureErrors: false)).map { $0.closeInput(); $0.waitUntilExit(); return $0.terminationStatus }
                log(.warn, "native shell: \(line) exited \(status.map(String.init) ?? "before start")")
                DispatchQueue.main.async { MainActor.assumeIsolated { NativeApp.serverShell(server.name)?.prepareAndConnect(server, forceInstall: false) } }
            }
        }
    }

    /// noticesChanged lays the window out again when what its notice bar shows changed.
    func noticesChanged() {
        if noticeMessages != laidOutNotices { layout() }
    }

    private func catalogChanged() {
        for server in servers where server.remote.connected {
            server.bootstrapNotice = nil
        }
        // a status or info frame changes rows, not the window's layout
        let markMoved = windowMark != laidOutMark
        if rebuild() || noticeMessages != laidOutNotices || markMoved { layout() }
        if markMoved {
            titleChanged()
            invalidateTitleBar()
        }
        syncServerPanes()
        let workspaces = servers.flatMap { $0.remote.store.workspaces }
        if selectCreatedSession() { return }
        guard !locals.contains(where: { $0.id == selected }) else { return }
        // a snooze hides a server row from the choice unless its store still selects it (held until left)
        let serverHidden = servers.reduce(into: Set<Foundation.UUID>()) { hidden, server in
            let store = server.remote.store
            hidden.formUnion(store.snoozeHiddenIDs().subtracting([store.selectedSessionID].compactMap { $0 }))
        }
        let next = SessionSidebar.selection(current: selected, in: workspaces, hidden: serverHidden)
        log(.trace, "native shell: \(workspaces.lazy.flatMap(\.sessions).count) session(s), selecting \(next?.uuidString ?? "none")")
        let hidden = localStore.snoozeHiddenIDs()
        // re-selecting the row already shown is no visit: a status arriving on it stays until the user moves or types
        if let next { select(next, visits: next != selected) } else if let local = locals.last(where: { !hidden.contains($0.id) }) { select(local.id) } else { selected = nil }
    }

    /// setNeedsCatalogChanged takes a burst of a server's stream frames as one catalog change, once the current message is done.
    private func setNeedsCatalogChanged() {
        guard !catalogPosted else { return }
        catalogPosted = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            catalogPosted = false
            catalogChanged()
        }
    }

    /// setNeedsRebuild redraws the sidebar once the current message is done, so a burst of status, name and attention
    /// changes costs one pass, and none runs inside the tree's own notification.
    func setNeedsRebuild() {
        // status lives on the store session, so a change there reaches the event ring here, not through locals
        syncEvents()
        guard !rebuildPosted else { return }
        rebuildPosted = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            rebuildPosted = false
            rebuild()
        }
    }

    /// deferSidebarSync retries a sidebar pass the tree could not take yet: one that would delete the row under a click,
    /// a drag or a rename. Polled, since a click's tracking loop and a rename end inside comctl32.
    private func deferSidebarSync() {
        guard let window, !sidebarSyncDeferred else { return }
        sidebarSyncDeferred = true
        SetTimer(window, NativeShell.sidebarSyncTimer, 50, nil)
    }

    fileprivate func sidebarSyncTick() {
        guard let window else { return }
        KillTimer(window, NativeShell.sidebarSyncTimer)
        sidebarSyncDeferred = false
        if rebuild() { layout() }
    }

    /// rebuild brings the sidebar to the model: the whole tree when a row was added, removed, moved or folded, otherwise
    /// each changed row in place (SidebarReconcile). True when the tree was built again.
    @discardableResult
    func rebuild() -> Bool {
        let rebuilding = PerfCounters.now()
        defer { PerfCounters.record(.sidebarRebuild, since: rebuilding) }
        syncEvents()
        refreshIdleNotice()
        dashboardStatusChanged()
        applyBackgrounds()
        let known = Set(([localStore] + servers.map(\.remote.store)).flatMap { $0.workspaces.flatMap(\.sessions).map(\.id) })
        let gone = Set(navigationHistory.entries).subtracting(known)
        if !gone.isEmpty { navigationHistory.remove(gone) }
        // the layout is app-wide; every tree, a server's included, lists and navigates its flagged sessions by it
        let layout = settings.general.flaggedLayout
        ([localStore] + servers.map(\.remote.store)).forEach { $0.useFlaggedLayout(layout) }
        // a session moved into a folded group stays in view, as a new selection does
        revealSelection(changed: false)
        noteSidebarOpen()
        let unseen = settings.notifications.unseenCount ? serverUnseen : [:]
        let counting = settings.notifications.unseenCount
        let runtimes = Dictionary(uniqueKeysWithValues: locals.map { ($0.id, $0) })
        let store = localStore
        let local = SessionSidebar.items(localStore) { session in
            guard let run = runtimes[session.id] else { return (session.displayName, false, AgentIndicator(), nil) }
            // a session shown only as a snoozed companion's context counts no unseen, as a Mac's `countedUnseen`
            let unseen = store.countedUnseen(of: session)
            return (SessionSidebar.localTitle(run.name, exited: run.exited, attention: run.attention || unseen > 0, unseen: counting ? unseen : 0),
                    run.exited, run.indicator, SidebarInfoLine(run.info))
        }
        // a server window's title names its server, so the server's tree is the window's top level, as on a Mac
        var roots: [SidebarRoot] = local.map { SidebarRoot(item: $0, server: nil) }
        for server in servers {
            roots += SessionSidebar.items(server.remote.store, unseen: unseen).map { SidebarRoot(item: $0, server: server) }
        }
        var rows: [SidebarRow] = []
        func flatten(_ item: SessionSidebar.Item, server: Server?, depth: Int) {
            let info = settings.interface.showsInfo(flaggedView: (server?.remote.store ?? localStore).sidebarMode == .flagged)
            rows.append(SidebarRow(shape: SidebarShape(id: item.id, depth: depth, workspace: item.isWorkspace, expanded: item.expanded),
                                   content: drawn(item, info: info)))
            item.children.forEach { flatten($0, server: server, depth: depth + 1) }
        }
        roots.forEach { flatten($0.item, server: $0.server, depth: 0) }
        observeSnoozes()
        let progress = sessionProgress()
        for index in rows.indices where !rows[index].shape.workspace { rows[index].content.progress = progress[rows[index].shape.id] }
        ownSource = (roots, rows)
        let plan = SidebarReconcile.plan(from: renderedRows, to: rows)
        if plan == .rebuild { register(roots) }
        renderedRows = rows
        syncSidebarSelection()
        updateBlink(rows.contains { $0.content.blink || $0.content.progressState == 3 })
        refreshSidebarFooter()
        titleChanged()
        // the attention indicator's tone follows every status change, which reaches here
        if settings.notifications.attentionIndicator { invalidateTitleBar() }
        return plan == .rebuild
    }

    /// register numbers every row again, in display order: a session's tag counts up from 1, a workspace's down from -1.
    private func register(_ roots: [SidebarRoot]) {
        tagged = []
        items = [:]
        sidebarGroups = []
        rowTags = []
        func add(_ item: SessionSidebar.Item, server: Server?) {
            if item.isWorkspace {
                sidebarGroups.append(server.map { .server($0.group, workspace: item.id) } ?? .local(workspace: item.id))
                rowTags.append(-Int64(sidebarGroups.count))
            } else {
                tagged.append(item.id)
                items[item.id] = Int64(tagged.count)
                rowTags.append(Int64(tagged.count))
            }
            item.children.forEach { add($0, server: server) }
        }
        roots.forEach { add($0.item, server: $0.server) }
    }

    /// sessionProgress is the report each session's row shows, none while Settings ▸ Interface hides the bar. The first
    /// pass after a change arms the next, so the store's own publishing and expiry reach the sidebar.
    private func sessionProgress() -> [Foundation.UUID: ShownProgress] {
        guard !settings.interface.hidden.contains(.sessionProgress) else { return [:] }
        let stores = [localStore] + servers.map(\.remote.store)
        let read = {
            var shown: [Foundation.UUID: ShownProgress] = [:]
            for store in stores {
                for session in store.workspaces.flatMap(\.sessions) { shown[session.id] = store.shownProgress(of: session) }
            }
            return shown
        }
        // a server window connected after arming has a store the armed pass does not watch
        let watched = Set(stores.map(ObjectIdentifier.init))
        guard progressObserved != watched else { return read() }
        progressObserved = watched
        return withObservationTracking {
            read()
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                progressObserved = nil
                setNeedsRebuild()
            }
        }
    }

    /// observeSnoozes arms one watch of which local sessions a snooze hides, so a return the store's own timer sweeps, an
    /// episode or a hold redraws the sidebar, as a Mac's outline reads `snoozeHiddenIDs`.
    private func observeSnoozes() {
        guard !snoozeObserved else { return }
        snoozeObserved = true
        withObservationTracking {
            dashboardStores.forEach { _ = $0.snoozeHiddenIDs() }
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                snoozeObserved = false
                // every window's Snoozed button and Go to Snoozed… read all windows' snoozes
                NativeApp.shells.forEach { $0.setNeedsRebuild(); $0.invalidateTitleBar() }
            }
        }
    }

    /// sweepSnoozes ends the snoozes whose time passed: the store's timer stands still while the PC sleeps, and a clock
    /// change moves every return time, as a Mac sweeps at display wake and on a clock change.
    func sweepSnoozes() {
        dashboardStores.forEach { $0.sweepSnoozes() }
    }

    /// folded keeps a row the user folded or unfolded that way in its window's tree, as `workspace.collapse` and
    /// `session.collapse` do.
    func folded(_ tag: Int64, expanded: Bool) {
        guard let id = rowID(tag) else { return }
        let workspace = tag < 0
        let cmd: agtermCore.Command = switch (workspace, expanded) {
        case (true, true): .workspaceExpand
        case (true, false): .workspaceCollapse
        case (false, true): .sessionExpand
        case (false, false): .sessionCollapse
        }
        // the tree is still in its expand notification; the store's change redraws it
        DispatchQueue.main.async { [weak self] in self?.structure(cmd, target: id) }
    }

    /// dragRow is a row as the drag planner sees it, with its tree's store.
    func dragRow(_ tag: Int64) -> (store: AppStore, row: SidebarDrag.Row)? {
        if let destination = sidebarGroup(tag) {
            return rowID(destination: destination).map { (storeOf(destination), .workspace($0)) }
        }
        guard tag > 0, Int(tag) <= tagged.count else { return nil }
        let id = tagged[Int(tag) - 1]
        return (storeOf(sidebarDestination(for: id)), .session(id))
    }

    /// dropAnswer is what dropping row `source` on row `target`'s `zone` sends, and what to show for it: 1 before the
    /// row, 2 on it, 3 right after it, 4 after its whole open group.
    func dropAnswer(from source: Int64, to target: Int64, zone: Int32) -> (steps: [SidebarDrag.Step], shown: Int)? {
        guard let source = dragRow(source), let target = dragRow(target), source.store === target.store,
              let zone = SidebarDrag.Zone(rawValue: zone),
              let plan = dragged(source).map({ SidebarDrag.plan(source.store, dragging: $0, over: target.row, zone: zone) })
                  ?? SidebarDrag.plan(source.store, dragging: source.row, over: target.row, zone: zone) else { return nil }
        if case .workspace = target.row, plan.zone == .after { return (plan.steps, 4) }
        return (plan.steps, Int(plan.zone.rawValue) + 1)
    }

    /// dragged is the marked rows a drag of one of them moves, nil for a drag of one row.
    private func dragged(_ source: (store: AppStore, row: SidebarDrag.Row)) -> [Foundation.UUID]? {
        guard case .session(let id) = source.row, sidebarMarks.count > 1, sidebarMarks.contains(id) else { return nil }
        return sidebarMarks.filter { storeOf(sidebarDestination(for: $0)) === source.store }
    }

    /// markRow answers the tree's NT_TREE_MARK: Ctrl toggles a row's mark, Shift marks the rows from the selection to it,
    /// as Explorer does, and both start from the selection; `mode` 0 (Esc) clears the marks. Marks stay in one tree.
    func markRow(_ tag: Int64, mode: WPARAM) {
        guard mode != 0, tag > 0, Int(tag) <= tagged.count else { return showMarks([]) }
        let id = tagged[Int(tag) - 1]
        let store = storeOf(sidebarDestination(for: id))
        let inTree = { (row: Foundation.UUID) in self.storeOf(self.sidebarDestination(for: row)) === store }
        let anchor = selected.flatMap { inTree($0) ? $0 : nil }
        var marks = sidebarMarks.filter(inTree)
        if marks.isEmpty, let anchor { marks = [anchor] }
        if mode == 1 {
            if let at = marks.firstIndex(of: id) {
                if id != anchor { marks.remove(at: at) }
            } else {
                marks.append(id)
            }
        } else {
            // the rows shown between the two: a folded parent's companions are out of sight
            let shown = tagged.filter { row in
                guard inTree(row), let session = store.session(withID: row) else { return false }
                return session.parentID.map { store.session(withID: $0)?.isExpanded ?? false } ?? true
            }
            guard let to = shown.firstIndex(of: id) else { return }
            let from = (anchor ?? marks.first).flatMap { shown.firstIndex(of: $0) } ?? to
            marks = Array(shown[min(from, to)...max(from, to)])
        }
        showMarks(marks)
    }

    /// showMarks paints `marks` as selected and every other row but the selection as not, dropping a row no longer shown.
    func showMarks(_ marks: [Foundation.UUID]) {
        sidebarMarks = marks.count > 1 ? marks.filter { items[$0] != nil } : []
        // `tree`'s sidebarSelection (upstream 5dafc6929); the store keeps them in row order, and none reads as the selection
        for store in [localStore] + servers.map(\.remote.store) {
            store.setSidebarSelection(sidebarMarks.filter { store.session(withID: $0) != nil })
        }
        if ownSidebar != nil { pushOwnSidebar() }
    }

    /// runDrop sends a drop's commands once the mouse-up that made it has returned.
    func runDrop(_ steps: [SidebarDrag.Step]) {
        DispatchQueue.main.async { [weak self] in self?.runDrop(steps[...]) }
    }

    private func runDrop(_ steps: ArraySlice<SidebarDrag.Step>) {
        guard let step = steps.first else { return }
        structure(step.cmd, target: step.target, step.args) { [weak self] _ in self?.runDrop(steps.dropFirst()) }
    }

    /// structure runs a sidebar, menu or key action through the control API's structure path, so each one does
    /// exactly what its `agtermctl` command does, in the window that holds its target.
    /// focusTarget is what the focus items act on: the row's workspace, or the top-level sessions for a top-level session.
    private func focusTarget(_ workspace: Foundation.UUID?, session: Foundation.UUID?, destination: SidebarDestination) -> Foundation.UUID? {
        workspace ?? (session == nil ? nil : storeOf(destination).rootWorkspace?.id)
    }

    /// setFocus adds a workspace to its tree's focused set or removes it, leaving the others and the filter alone.
    private func setFocus(_ workspace: Foundation.UUID, member: Bool, done: (() -> Void)? = nil) {
        var args = ControlArgs()
        args.mode = member ? ControlWorkspaceFocusMode.add.rawValue : ControlWorkspaceFocusMode.off.rawValue
        structure(.workspaceFocus, target: workspace, args) { _ in done?() }
    }

    func structure(_ cmd: agtermCore.Command, target: Foundation.UUID?, _ args: ControlArgs = ControlArgs(),
                   done: ((Foundation.UUID?) -> Void)? = nil, settled: (() -> Void)? = nil) {
        let request = ControlRequest(cmd: cmd, target: target?.uuidString, args: args)
        // a fold or unfold asked of a revealed row shows the fold it saves, a server's row's included
        if let target, [.workspaceCollapse, .workspaceExpand, .sessionCollapse, .sessionExpand].contains(cmd) { keptFold(target) }
        if let target, forwardAttached(request, row: target, action: NativeShell.attachedActionName(cmd), settled: settled) { return }
        let origin = selected, records = userMoves > 0
        Task { @MainActor in
            let response = await NativeControl.structure(request, host: self)
            self.recordVisit(from: origin, records: records)
            log(.outcome(response.ok), "native shell: \(cmd.rawValue) \(target?.uuidString ?? "-"): \(response.ok ? "ok" : response.error ?? "failed")")
            if response.ok { done?(response.result?.id.flatMap(Foundation.UUID.init(uuidString:))) }
            settled?()
        }
    }

    /// structureInOrder runs `steps` one after another, so a server keeps the order they were asked in.
    private func structureInOrder(_ steps: [(agtermCore.Command, Foundation.UUID, ControlArgs)]) {
        guard let (cmd, target, args) = steps.first else { return }
        structure(cmd, target: target, args, settled: { [self] in structureInOrder(Array(steps.dropFirst())) })
    }

    /// recordVisit records one move from `origin` to the selection once a user's asynchronous command has settled, as a
    /// Mac's `recordingVisit` does; a selection the command made on its way records nothing itself.
    func recordVisit(from origin: Foundation.UUID?, records: Bool) {
        guard records, let now = selected, now != origin else { return }
        navigationHistory.record(to: now, from: origin)
    }

    private func syncSidebarSelection() {
        // a row gone since the marks were made drops out of them
        showMarks(sidebarMarks)
    }

    /// drawn is what `item`'s row shows: its icon, an agent's status glyph and info line, as a Mac's sidebar shows them, and
    /// its tint. `info` false leaves the info line out, as Settings ▸ Interface's Session info picks; a hidden icon takes
    /// its tint with it, as on a Mac.
    private func drawn(_ item: SessionSidebar.Item, info shown: Bool) -> SidebarDrawn {
        let glyph = settings.agentStatus.glyph(item.status)
        let icon = item.icon.flatMap { settings.interface.hidden.contains(item.isWorkspace ? .workspaceIcons : .sessionIcons) ? nil : $0 }
        let parts = item.tint.map { ($0.shows(.icon) && icon != nil ? 1 : 0) | ($0.shows(.name) ? 2 : 0) } ?? 0
        // NativeSidebar.cpp's iconFilled, iconDim, iconTwin, iconBold, iconSlash
        let style = (icon?.filled == true ? 1 : 0) | (icon?.dimmed == true ? 2 : 0) | (icon?.shape == .relayed ? 4 : 0)
            | (icon?.bold == true ? 8 : 0) | (icon?.slashed == true ? 16 : 0)
        return SidebarDrawn(title: item.title, ended: item.ended, glyph: glyph?.character, rgb: glyph?.rgb ?? 0,
                            blink: glyph != nil && item.status.blink && item.status.status != .idle, info: shown ? item.info : nil,
                            tintLight: item.tint?.color.rgb(dark: false) ?? 0, tintDark: item.tint?.color.rgb(dark: true) ?? 0,
                            tintParts: Int32(parts), icon: icon?.glyph ?? 0, iconStyle: Int32(style), tip: item.tip)
    }

    /// updateBlink runs the pulse timer only while some row's status blinks.
    private func updateBlink(_ wanted: Bool) {
        guard let window, wanted != blinking else { return }
        blinking = wanted
        if wanted {
            SetTimer(window, NativeShell.blinkTimer, NativeShell.blinkFrame, nil)
        } else {
            KillTimer(window, NativeShell.blinkTimer)
            blinkLevel = 0
            if let ownSidebar { nt_sidebar_blink(ownSidebar, 0) }
        }
    }

    /// blinkTick draws the pulse frame for the clock rather than counting ticks, so a late WM_TIMER skips ahead, never slows it.
    /// With Windows' animation effects off a pulsing glyph holds still, as a Mac's does under Reduce Motion; read per tick,
    /// so turning them back on resumes the pulse.
    fileprivate func blinkTick() {
        if let ownSidebar {
            let animated = nt_animations_enabled() != 0
            _ = nt_sidebar_progress_frame(ownSidebar, animated ? Int32(GetTickCount64() % 1400 * 1000 / 1400) : -1)
        }
        let level = nt_animations_enabled() != 0 ? StatusGlyph.pulseLevel(milliseconds: GetTickCount64()) : 0
        guard level != blinkLevel else { return }
        blinkLevel = level
        if let ownSidebar { nt_sidebar_blink(ownSidebar, level) }
    }

    func userSelected(_ tag: Int64) {
        guard ownRenaming == nil else { return }
        showMarks([])
        guard tag > 0, Int(tag) <= tagged.count else { return }
        let id = tagged[Int(tag) - 1]
        // a click is an explicit open: a parent shown only as a companion's context wakes, as on a Mac
        wakeForOpen(id)
        select(id, records: true)
        focus()
    }

    /// select shows session `id`; `records` (by default, whether a user's command is running) records the move as a visit,
    /// and `visits` false keeps the --auto-reset statuses of the rows entered and left.
    func select(_ id: Foundation.UUID, records: Bool? = nil, visits: Bool = true) {
        if dashboard != nil { closeDashboard(refocus: false) }
        if zoomed, zoomSurface(of: id) == nil {
            zoom.clear()
            layout()
        }
        let previous = selected
        selected = id
        if previous != id { PerfCounters.sessionSwitched() }
        if records ?? (userMoves > 0) { navigationHistory.record(to: id, from: previous) }
        if localStore.session(withID: id) != nil, localStore.selectedSessionID != id { _ = localStore.selectSession(id, recordsHistory: false) }
        // an --auto-reset status ends on the session entered and the one left, as a Mac's selection does
        if visits { for visited in Set([previous, id].compactMap { $0 }) { statusVisited(visited) } }
        recentSessions.removeAll { $0 == id }
        recentSessions.insert(id, at: 0)
        if let index = locals.firstIndex(where: { $0.id == id }), locals[index].attention || locals[index].unseen > 0 {
            locals[index].attention = false
            localStore.clearUnseen(id)
            setNeedsRebuild()
        }
        if serverUnseen.removeValue(forKey: id) != nil { setNeedsRebuild() }
        // banners already shown for the session say nothing new once it is in view
        if toastsReady { nt_toast_remove_group(Array(id.uuidString.utf16) + [0]) }
        syncSidebarSelection()
        refreshSidebarFooter()
        titleChanged()
        placeSessions()
        let owner = locals.contains(where: { $0.id == id }) ? nil : server(of: id)
        for other in servers where other !== owner { other.remote.store.selectedSessionID = nil }
        defer { revealSelection(changed: previous != id) }
        guard let owner, owner.remote.session(id) != nil else { return }
        owner.remote.store.selectedSessionID = id
        running = id
        syncServerPanes()
    }

    /// attachServerPrimary starts what server row `session`'s main pane attaches, when that changed since it last did.
    func attachServerPrimary(_ session: Session, hostLabel: String, in entry: ServerDeckEntry, again: Bool = false) {
        let launch = SessionSidebar.launch(for: session, hostLabel: hostLabel)
        guard again || launch != entry.launch else { return }
        entry.launch = launch
        switch launch {
        case .command(let command):
            log("native shell: attaching \(session.displayName) [\(session.id)]")
            RemoteRespawnBook.shared.attachStarted(pane: session.paneIdentity, session: session.id)
            serverAttachStarted(session.paneIdentity, entry.primary)
            entry.primary.start(command, environment: serverPaneEnvironment)
            armLaunchHud(session.id, entry.primary, name: session.displayName)
        case .notice(let text):
            entry.primary.show(notice: text)
        }
    }

    /// serverNaming records the title a server session's program reported on its replica; the server does not render
    /// the pane, so only the viewer sees it. A ConPTY executable-path title reads as none.
    func serverNaming(_ id: Foundation.UUID, _ terminal: NativeTerminal, pane: CommandContext.Pane) {
        guard let session = server(of: id)?.remote.store.session(withID: id) else { return }
        let before = session.displayName
        session.recordReportedTitle(SessionNaming.programTitle(terminal.title) ?? "", pane: pane)
        if session.displayName != before { setNeedsRebuild() }
        if id == selected, settings.interface.toolbar == .normal { titleChanged() }
    }

    // MARK: window

    fileprivate func resized() { layout() }

    fileprivate func dpiChanged(_ dpi: UInt32, suggested: RECT) {
        self.dpi = dpi
        if let window { nt_window_icons(UnsafeMutableRawPointer(window)) }
        if let ownSidebar { nt_sidebar_set_dpi(ownSidebar, dpi) }
        if let findBar { nt_find_bar_set_dpi(UnsafeMutableRawPointer(findBar), dpi) }
        if let palette { nt_palette_set_dpi(palette, dpi) }
        noticeWindow?.dpi = dpi
        // the quick terminal follows its own panel's monitor (QuickWindow.syncDPI)
        allTerminals.filter { $0 !== quick?.terminal }.forEach { $0.setDPI(dpi) }
        SetWindowPos(window, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        layout()
        syncInteractions()
    }

    fileprivate func staticColors(_ context: HDC?, _ control: HWND?) -> LRESULT {
        let palette = chromePalette
        SetTextColor(context, ChromePalette.colorref(palette.chromeText))
        SetBkColor(context, ChromePalette.colorref(palette.clientBg))
        return LRESULT(Int(bitPattern: darkBrush))
    }

    /// focus gives the keyboard to what is in view: the dashboard's grid takes it in the window itself.
    /// serverSplitAdded gives the keyboard to the split this PC asked for in server row `id` (upstream dd2cbbd95), unless
    /// something other than a terminal took it meanwhile, as a rename or Find does.
    func serverSplitAdded(_ id: Foundation.UUID) {
        guard id == running else { return }
        let focused = GetFocus()
        let inTerminal = focused == window || terminalsShown.contains { $0.window == focused }
        placeSessions()
        rebuild()
        if inTerminal { focus() }
    }

    func focus() {
        if focusAsk() { return }
        if let page = coveringPage { return page.focus() }
        SetFocus(dashboard != nil ? window : (zoomedTerminal ?? visibleTerminal).window)
    }

    static func handleSidebarShortcut(_ message: MSG) -> Bool {
        guard message.message == UINT(WM_KEYDOWN) || message.message == UINT(WM_SYSKEYDOWN) else { return false }
        // a failed page's host holds the keyboard for the page's session, whose chords it then runs
        let failedPage = nt_page_keys_are_off(UnsafeMutableRawPointer(message.hwnd)) != 0
            || nt_page_card_holds_keys(UnsafeMutableRawPointer(message.hwnd)) != 0
        if message.message == UINT(WM_KEYDOWN), message.wParam == WPARAM(VK_F6), GetKeyState(VK_CONTROL) >= 0, GetKeyState(VK_SHIFT) >= 0,
           let shell = NativeApp.shell(for: GetAncestor(message.hwnd, UINT(GA_ROOT))), shell.toggleOwnSidebarFocus() {
            return true
        }
        let owner = { (shell: NativeShell) in
            shell.ownSidebar.map { message.hwnd == $0.assumingMemoryBound(to: HWND__.self) } ?? false
        }
        let shell = failedPage ? NativeApp.shell(for: GetAncestor(message.hwnd, UINT(GA_ROOT))) : NativeApp.shells.first(where: owner)
        guard let shell, let chord = Keys.chord(virtualKey: Int32(truncatingIfNeeded: message.wParam)) else { return false }
        let repeating = message.lParam & (1 << 30) != 0
        if let command = WindowsKeymap.fixedWindowCommand(for: chord) {
            if !repeating { shell.windowCommand(command) }
            return true
        }
        switch Keys.keymap.press(chord, repeating: repeating) {
        case .command(let command): shell.windowCommand(command); return true
        case .custom(let command): shell.runCustomCommand(command, sessionless: !failedPage); return true
        case .consumed: return true
        case .pass: return false
        }
    }

    private var menuShortcuts: NativeMenu.Shortcuts { Keys.keymap.shortcuts }

    private func makeSidebarFooter() {
        for command: NativeMenu.Command in [.newWorkspace, .newSession, .toggleWorkspaceFilter, .toggleFlaggedView] {
            guard let button = CreateWindowExW(0, Array("BUTTON".utf16) + [0], Array(command.title.utf16) + [0],
                                               DWORD(WS_CHILD) | DWORD(WS_VISIBLE) | DWORD(BS_OWNERDRAW),
                                               0, 0, 0, 0, window, HMENU(bitPattern: command.rawValue), GetModuleHandleW(nil), nil) else { continue }
            footerButtons[command] = button
            nt_sidebar_button_track(UnsafeMutableRawPointer(button))
        }
    }

    /// layoutSidebarFooter places the buttons as a Mac's footer does: 24 by 22, 2 apart, 6 in from either edge.
    private func layoutSidebarFooter(width: Int32, top: Int32, height: Int32) {
        let inset = scaled(6), gap = scaled(2)
        let size = min(scaled(24), max(0, (width - 2 * inset - 3 * gap) / 4)), tall = min(scaled(22), height)
        // the shown buttons close up toward their own edge: the new ones from the left, the view toggles from the right
        let leading = footerShown([.newWorkspace, .newSession]), trailing = footerShown([.toggleWorkspaceFilter, .toggleFlaggedView])
        let places = leading.enumerated().map { ($0.element, inset + Int32($0.offset) * (size + gap)) }
            + trailing.enumerated().map { ($0.element, width - inset - size - Int32(trailing.count - 1 - $0.offset) * (size + gap)) }
        for (command, x) in places { MoveWindow(footerButtons[command], x, top + (height - tall) / 2, size, tall, true) }
        var strip = footerStrip
        InvalidateRect(window, &strip, false)
        refreshSidebarFooter()
    }

    /// footerShown are `commands` whose buttons Settings ▸ Interface leaves in the sidebar footer.
    private func footerShown(_ commands: [NativeMenu.Command]) -> [NativeMenu.Command] {
        let hidden = settings.interface.hidden
        return commands.filter { command in
            let element: InterfaceElement = switch command {
            case .newWorkspace: .newWorkspace
            case .newSession: .newSession
            case .toggleWorkspaceFilter: .focusFilter
            default: .flaggedView
            }
            return !hidden.contains(element)
        }
    }

    private func refreshSidebarFooter() {
        let state = activeStructure
        for (command, enabled) in [(NativeMenu.Command.toggleWorkspaceFilter, state.canFilter),
                                    (.toggleFlaggedView, state.canToggleFlaggedView)] {
            guard let button = footerButtons[command] else { continue }
            EnableWindow(button, enabled)
            InvalidateRect(button, nil, false)
        }
    }

    func invalidateSidebarFooter() {
        var strip = footerStrip
        InvalidateRect(window, &strip, false)
        for button in footerButtons.values { InvalidateRect(button, nil, false) }
    }

    fileprivate func paintSidebarFooterButton(_ notification: LPARAM) -> Bool {
        guard let item = UnsafePointer<DRAWITEMSTRUCT>(bitPattern: Int(notification))?.pointee,
              let command = NativeMenu.Command(rawValue: Int(item.CtlID)), footerButtons[command] == item.hwndItem else { return false }
        // a Mac's footer symbols, which the shim draws for these code points: rectangle.stack.badge.plus, plus.rectangle,
        // square.grid.2x2, flag (flag.fill when on)
        let (glyph, checked): (UInt16, Bool)
        switch command {
        case .newWorkspace: (glyph, checked) = (0xECCD, false)
        case .newSession: (glyph, checked) = (0xF164, false)
        case .toggleWorkspaceFilter: (glyph, checked) = (0xF0E2, activeStore.focusEnabled)
        case .toggleFlaggedView:
            let flagged = !activeStore.showsOrdinaryTree
            (glyph, checked) = (flagged ? 0xEB4B : 0xE7C1, flagged)
        default: return false
        }
        nt_sidebar_button_paint(Int(notification), dpi, glyph, checked ? 1 : 0)
        return true
    }

    fileprivate func sidebarFooterClicked(_ source: LPARAM) {
        guard let button = HWND(bitPattern: Int(source)), let command = footerButtons.first(where: { $0.value == button })?.key else { return }
        if command == .newSession {
            let destination = activeSidebarDestination
            let names = menuServers
            var rect = RECT()
            GetWindowRect(button, &rect)
            let entries = sidebarEntries(destination: destination, names: names)
            let pick = showMenu(entries, owner: window, at: POINT(x: rect.left, y: rect.bottom))
            runSidebarPick(pick, destination: destination, names: names)
        } else {
            focus()
            windowCommand(command)
        }
    }

    private func menuBarEntries(tab: Int) -> [NativeMenu.Entry] {
        let shortcuts = menuShortcuts
        switch tab {
        case 0:
            return NativeMenu.sessionMenu(host: windowHost, elsewhere: elsewhere, canCloseSession: canClose(selected),
                                   canRenameSession: canRename(selected), canRestartSession: canRestart(selected),
                                   canRevealSession: revealDirectory(selected) != nil,
                                   canNewRootSession: canLaunchInSidebar(rootSidebarDestination), structure: activeStructure,
                                   recent: localRecent.list, remoteRecent: localRecent.remote, canUndoClose: canUndoClose,
                                   canClearStatus: selected.flatMap(agentStatus(of:)).map { $0 != .idle } ?? false,
                                   canOpenDetached: canOpenDetached, canNewRemoteSession: canNewRemoteSession,
                                   canAttachRemote: canNewRemoteSession, canRecreateContainer: canRecreateContainer,
                                   shortcuts: shortcuts)
        case 1:
            return NativeMenu.edit(hasSelection: visibleTerminal.hasSelection, canPaste: IsClipboardFormatAvailable(UINT(CF_UNICODETEXT)),
                                   canResetLive: canResetLive)
        case 2: return NativeMenu.view(viewState, structure: activeStructure, shortcuts: shortcuts)
        case 3: return NativeMenu.navigate(viewState, sessionCount: tagged.count, shortcuts: shortcuts)
        case 4: return windowMenu
        case 5: return NativeMenu.help(canCheckForUpdates: NativeUpdates.shared.available)
        case MenuBarLayout.overflow:
            return NativeMenu.overflow(MenuBarLayout.hidden(in: titleBar.menuSpans).map { (MenuBarLayout.titles[$0], menuBarEntries(tab: $0)) })
        default: return []
        }
    }

    /// openMenuTab shows a title-bar menu tab under the label the user clicked.
    private func openMenuTab(_ index: Int) {
        let bar = titleBar
        guard let span = bar.menuSpans.first(where: { $0.index == index })?.span else { return }
        var corner = POINT(x: span.left, y: bar.contentTop)
        ClientToScreen(window, &corner)
        if index == 0 || (index == MenuBarLayout.overflow && MenuBarLayout.hidden(in: bar.menuSpans).contains(0)) {
            servers.first?.remote.refreshProfiles()
        }
        run(showMenu(menuBarEntries(tab: index), owner: window, at: corner))
    }

    /// pairingHost is the host Pair Phone pairs with: a server window's server, otherwise this PC.
    private var pairingHost: PhonePairingHost {
        guard case .server(let group, _) = activeSidebarDestination, let server = sidebarServer(group) else { return .thisPC }
        return .server(server.remote.host.name)
    }

    /// canPairPhone is Pair Phone's gate: a server window's server is connected; this PC always pairs.
    private var canPairPhone: Bool {
        guard case .server(let group, _) = activeSidebarDestination else { return true }
        return sidebarServer(group)?.remote.connected == true
    }

    /// pairPhoneToCurrentWindow pairs a phone with the host the active window shows, not with the window: a server's host
    /// through its own `agtermctl phone pair`, which confirms the phone, or this PC as Settings ▸ Phones' Add Phone does.
    private func pairPhoneToCurrentWindow() {
        guard phonePairing == nil else { return }
        let flow: any PhonePairingFlow, host: PhonePairingHost
        if case .server(let group, _) = activeSidebarDestination {
            guard let server = sidebarServer(group), server.remote.connected else { return }
            flow = server.remote.phonePairing()
            host = .server(server.remote.host.name)
        } else {
            flow = AddPhoneModel(settings: PhonesModel.live(redeemer: SettingsWindow.phoneRedeemer))
            host = .thisPC
        }
        let dialogs = PhonePairingDialogs(flow: flow, host: host, present: { [unowned self] in self.presentDismissible($0, then: $1) },
                                          copy: { [unowned self] in NativeTerminal.writeClipboard(Array($0.utf16) + [0], owner: self.window) },
                                          ended: { [weak self] in self?.phonePairing = nil })
        phonePairing = dialogs
        dialogs.start()
    }

    /// canOpenDetached is Detached Sessions…'s gate: the active server has something detached to bring back.
    private var canOpenDetached: Bool {
        guard case .server(let group, _) = activeSidebarDestination, let server = sidebarServer(group) else { return false }
        return !server.remote.mirror.detachedItems.isEmpty
    }

    private var windowEntries: [NativeMenu.Entry] {
        NativeMenu.window(host: windowHost, elsewhere: elsewhere, canCloseSession: canClose(selected), sessionCount: tagged.count,
                          canRenameSession: canRename(selected), canRestartSession: canRestart(selected),
                          canRevealSession: revealDirectory(selected) != nil, hasSelection: visibleTerminal.hasSelection,
                          canPaste: IsClipboardFormatAvailable(UINT(CF_UNICODETEXT)), view: viewState,
                          canNewRootSession: canLaunchInSidebar(rootSidebarDestination), structure: activeStructure,
                          recent: localRecent.list, remoteRecent: localRecent.remote, canUndoClose: canUndoClose,
                          canClearStatus: selected.flatMap(agentStatus(of:)).map { $0 != .idle } ?? false,
                          canOpenDetached: canOpenDetached, canNewRemoteSession: canNewRemoteSession,
                          canAttachRemote: canNewRemoteSession, canRecreateContainer: canRecreateContainer, windows: windowMenu,
                          canResetLive: canResetLive, canCheckForUpdates: NativeUpdates.shared.available, shortcuts: menuShortcuts)
    }

    /// openWindows names the Window menu's window items in `NativeApp.windowOrder`, a server window after its server.
    private var openWindows: (names: [String], current: Int?) {
        let order = NativeApp.windowOrder
        return (order.map { $0.serverName.map(NativeApp.serverLabel) ?? NativeApp.book.entry($0.windowID)?.name ?? "" }, order.firstIndex { $0 === self })
    }

    /// windowMenu is the Window menu; a server window is named after its server and kept by it, not the library.
    private var windowMenu: [NativeMenu.Entry] {
        let windows = NativeApp.book.entries.map { entry in
            NativeMenu.Window(name: entry.name, open: NativeApp.shells.contains { $0.windowID == entry.id })
        }
        let local = serverName == nil
        let open = openWindows
        return NativeMenu.windows(windows, canRename: local, canDelete: local && NativeApp.book.canRemove, tint: NativeApp.tint(windowID),
                                  exposed: NativeApp.isExposed(windowID), canExpose: canExposeWindow, canOpenRemoteWindow: canOpenRemoteWindow, canPairPhone: canPairPhone, pairingHost: pairingHost,
                                  canStepWindows: NativeApp.shells.count > 1, openWindows: open.names, currentWindow: open.current,
                                  shortcuts: menuShortcuts)
    }

    private func renameWindowFromUI() {
        guard let entry = NativeApp.book.entry(windowID) else { return }
        present(.prompt(caption: L10n.t("shell.renameWindow.caption"), label: L10n.t("shell.renameWindow.label"), initial: entry.name)) { [self] answer in
            guard answer.buttonID == "ok", let name = answer.text else { return }
            if !NativeApp.renameWindow(windowID, to: name) { MessageBeep(UINT(MB_ICONWARNING)) }
        }
    }

    /// deleteWorkspace deletes a workspace with its sessions, softly while Settings ▸ General allows undo.
    /// deleteServerWorkspace is Delete Workspace in a server's sidebar: Detach hides it here, Terminate deletes it on the
    /// server with every session in it.
    private func deleteServerWorkspace(_ workspace: Foundation.UUID, name: String, on server: Server) {
        let blocked: String? = if !server.remote.connected {
            L10n.t("dialog.terminateNeedsConnection", ["host": server.label])
        } else if !server.remote.mirror.canTerminateWorkspace {
            L10n.t("dialog.lastWorkspace", ["host": server.label])
        } else {
            nil
        }
        present(.detachOrTerminate("“\(name)”", host: server.label, terminateBlocked: blocked, undoable: false)) { [self] in
            switch $0.buttonID {
            case "detach": detachServerRow(.workspaceDetach, workspace)
            case "terminate": structure(.workspaceDelete, target: workspace)
            default: break
            }
        }
    }

    private func deleteWorkspace(_ workspace: Foundation.UUID) {
        if settings.general.undoClose, localStore.workspaces.contains(where: { $0.id == workspace }) {
            softClosed(localStore.softRemoveWorkspace(workspace))
        } else {
            structure(.workspaceDelete, target: workspace)
        }
    }

    private func deleteWindowFromUI() {
        guard let entry = NativeApp.book.entry(windowID), NativeApp.book.canRemove else { return }
        let question = L10n.t("dialog.deleteWindow", ["name": entry.name])
        present(.confirm(question)) { [self] in if $0.buttonID == "ok" { _ = NativeApp.deleteWindow(windowID) } }
    }

    /// newServerSessionInFront starts a session on this window's server, else on the first connected server window.
    private func newServerSessionInFront() {
        if let server = currentServer {
            newServerSession(on: server)
            return
        }
        guard let owner = NativeApp.shells.first(where: { $0.currentServer != nil }) else { return }
        NativeApp.raise(owner)
        owner.newServerSession(on: owner.currentServer)
    }

    /// serverSessionPicked starts a session on `name`'s server in its window, opening that window first when needed.
    private func serverSessionPicked(_ name: String) {
        guard let owner = NativeApp.serverShell(name), let server = owner.server(name) else {
            NativeApp.openServerWindow(name)
            return
        }
        if owner !== self { NativeApp.raise(owner) }
        owner.newServerSession(on: server)
    }

    /// ownSidebarMenu shows the drawn sidebar's menu for the entry under a right click, or under the keyboard's entry.
    fileprivate func ownSidebarMenu(_ lParam: LPARAM) {
        guard let view = ownSidebar, let layout = ownLayout, let hwnd = HWND(bitPattern: Int(bitPattern: view)) else { return }
        let scale = Double(GetDpiForWindow(hwnd)) / 96, offset = nt_sidebar_offset(view)
        var point: POINT
        let index: Int?
        if NativeShell.fromKeyboard(lParam) {
            index = ownCaretIndex
            let name = index.map { layout.entries[$0].name }
            point = POINT(x: Int32((name?.x ?? 0) * scale), y: Int32(((name?.maxY ?? 0) - offset) * scale))
            ClientToScreen(hwnd, &point)
        } else {
            point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))
            var local = point
            ScreenToClient(hwnd, &local)
            index = layout.index(atY: Double(local.y) / scale + offset)
        }
        sidebarMenu(index.flatMap { ownTag(layout.entries[$0].id) } ?? 0, at: point, keepsKeyboard: NativeShell.fromKeyboard(lParam))
    }

    /// sidebarMenu shows the menu for row `tag`; one the keyboard opened and Escape closed leaves the keyboard where it was.
    private func sidebarMenu(_ tag: Int64, at point: POINT, keepsKeyboard: Bool = false) {
        let session = tag > 0 && tag <= Int64(tagged.count) ? tagged[Int(tag) - 1] : nil
        let destination = sidebarGroup(tag) ?? session.map(sidebarDestination(for:)) ?? rootSidebarDestination
        let names = menuServers
        let batch = session.map { batchTargets(clicked: $0, in: storeOf(destination)) } ?? []
        let entries = sidebarEntries(destination: destination, names: names, session: session, batch: batch)
        let section = structureMenu(session: session, destination: destination, batch: batch)
        let pick = showMenu(entries + [.separator] + section.entries, owner: window, at: point)
        if pick == nil, keepsKeyboard { return }
        if batch.count > 1, runBatchPick(pick, batch: batch, destination: destination, targets: section.targets) { return }
        runSidebarPick(pick, destination: destination, names: names, session: session, targets: section.targets, parents: section.parents)
    }

    /// batchTargets is what a session row's menu acts on: the marked rows in sidebar order when the clicked row is one of
    /// several marked in its tree, otherwise the clicked row alone, as a Mac's right-click inside its selection keeps it.
    private func batchTargets(clicked id: Foundation.UUID, in store: AppStore) -> [Foundation.UUID] {
        guard sidebarMarks.count > 1, sidebarMarks.contains(id) else { return [id] }
        let marked = Set(sidebarMarks.filter { store.session(withID: $0) != nil })
        let ordered = store.displayWorkspaces.flatMap(\.sessions).map(\.id).filter(marked.contains)
        return ordered.count > 1 ? ordered : [id]
    }

    /// runBatchPick runs a pick of a menu opened on several marked sessions for each of them, through the paths one row's
    /// pick takes; it answers false for a pick it leaves to `runSidebarPick` (New Session, the view toggles).
    private func runBatchPick(_ pick: NativeMenu.Pick?, batch: [Foundation.UUID], destination: SidebarDestination, targets: [Workspace]) -> Bool {
        let store = storeOf(destination)
        focus()
        userMoves += 1
        defer { userMoves -= 1 }
        switch pick {
        case .command(.toggleFlag)?:
            var args = ControlArgs()
            args.mode = batch.allSatisfy { store.session(withID: $0)?.flagged == true } ? "off" : "on"
            batch.forEach { structure(.sessionFlag, target: $0, args) }
        case .command(let command)? where command.snoozePreset != nil:
            guard let seconds = command.snoozePreset.flatMap(SessionSnooze.preset) else { return true }
            var args = ControlArgs()
            args.until = Date().addingTimeInterval(seconds).timeIntervalSince1970
            batch.forEach { structure(.sessionSnooze, target: $0, args) }
        case .moveToWorkspace(let index)? where targets.indices.contains(index):
            var args = ControlArgs()
            args.workspace = targets[index].id.uuidString
            // a companion whose parent is marked too goes with it, as in a Mac's drag
            let moving = batch.filter { store.session(withID: $0)?.parentID.map { !batch.contains($0) } ?? true }
            structureInOrder(moving.map { (store.session(withID: $0)?.parentID != nil ? .sessionCompanionPromote : .sessionMove, $0, args) })
        case .tint(let choice)?:
            if case .parts(let parts) = choice { tintPlacement = parts }
            batch.forEach { tint(choice, session: $0, workspace: nil, in: store, startingOn: tintPlacement) }
        case .command(.clearStatus)?: batch.forEach { clearStatus($0) }
        case .command(.markForAttention)?:
            // the idle ones only, as a Mac's Mark for Attention marks its idle targets
            for id in batch where agentStatus(of: id) == .idle {
                _ = setStatus(id, ControlSessionStatusUpdate(status: .completed, blink: nil, autoReset: false, sound: nil, ifIdle: true))
            }
        case .command(.closeSession)?: closeBatch(batch)
        default: return false
        }
        return true
    }

    /// closeBatch closes several marked sessions after one question, as a Mac's Close N Sessions asks once.
    private func closeBatch(_ ids: [Foundation.UUID]) {
        let closable = ids.filter(canClose)
        guard !closable.isEmpty else { return }
        let onServer = closable.filter { serverSession($0) != nil }
        guard onServer.isEmpty else { return closeServerBatch(onServer) }
        // the marks go with the close, so a cancelled question leaves them for another try
        let close = { [self] in
            showMarks([])
            closable.forEach(closeLocal)
        }
        let running = closable.contains { id in locals.first { $0.id == id }.map { !$0.exited } ?? false }
        guard settings.general.confirmCloseSession, running else { return close() }
        present(.confirm(NativeMenu.closeSessionsQuestion(count: closable.count))) { if $0.buttonID == "ok" { close() } }
    }

    /// closeServerBatch is closeServerSession for several server sessions: one Detach or Terminate question for those
    /// still running, and those with nothing running go at once. Marks are all on one sidebar, so on one server.
    private func closeServerBatch(_ ids: [Foundation.UUID]) {
        guard let server = server(of: ids[0]) else { return }
        let terminate: (Foundation.UUID) -> Void = { [self] id in Task { @MainActor in _ = await perform(.closeSession(id, undoable: true), on: id) } }
        let connected = server.remote.connected
        let idle = connected ? ids.filter { server.remote.mirror.closeScope(session: $0)?.live == false } : []
        let live = ids.filter { !idle.contains($0) }
        guard !live.isEmpty else {
            showMarks([])
            return idle.forEach(terminate)
        }
        let blocked = connected ? nil : L10n.t("dialog.terminateNeedsConnection", ["host": server.label])
        present(.detachOrTerminate("\(ids.count) sessions", host: server.label, terminateBlocked: blocked, undoable: true)) { [self] in
            switch $0.buttonID {
            case "detach":
                showMarks([])
                idle.forEach(terminate)
                live.forEach { detachServerRow(.sessionDetach, $0) }
            case "terminate":
                showMarks([])
                ids.forEach(terminate)
            default: break
            }
        }
    }

    private func sidebarEntries(destination: SidebarDestination, names: [String], session: Foundation.UUID? = nil,
                                batch: [Foundation.UUID] = []) -> [NativeMenu.Entry] {
        let statuses = (batch.count > 1 ? batch : session.map { [$0] } ?? []).compactMap(agentStatus(of:))
        let destinationName: String?
        switch destination {
        case .local: destinationName = nil
        case .server(let id, let target):
            destinationName = sidebarServer(id).map { server in
                if target != nil, let workspace = sidebarWorkspace(on: server, target: target) {
                    return "\(server.label) / \(workspace.name)"
                }
                return server.label
            }
        }
        return NativeMenu.sidebar(profiles: profiles, defaultProfile: defaultProfile, destination: destinationName, canLaunch: canLaunchInSidebar(destination),
                                         canRename: session.map { canRename($0) }, canRestart: canRestart(session),
                                         canClose: canClose(session), canReveal: revealDirectory(session) != nil,
                                         canOpenDirectory: canOpenDirectory(destination),
                                         canMarkForAttention: statuses.contains(.idle), canClearStatus: statuses.contains { $0 != .idle },
                                         canRetryConnection: session.flatMap(canRetryConnection), count: max(1, batch.count), shortcuts: menuShortcuts)
    }

    private func runSidebarPick(_ pick: NativeMenu.Pick?, destination: SidebarDestination, names: [String],
                                session: Foundation.UUID? = nil, targets: [Workspace] = [], parents: [Foundation.UUID] = []) {
        focus()
        userMoves += 1
        defer { userMoves -= 1 }
        switch pick {
        case .sidebarSession?: launchInSidebar(destination)
        case .profile(let index)? where profiles.indices.contains(index) && destination.isLocal:
            newSession(profiles[index], in: structureWorkspace(destination) ?? localStore.rootWorkspace?.id)
        case .moveToWorkspace(let index)? where targets.indices.contains(index):
            var args = ControlArgs()
            args.workspace = targets[index].id.uuidString
            let companion = session.flatMap { storeOf(destination).session(withID: $0)?.parentID } != nil
            structure(companion ? .sessionCompanionPromote : .sessionMove, target: session, args)
        case .moveUnder(let index)? where parents.indices.contains(index):
            var args = ControlArgs()
            args.parent = parents[index].uuidString
            structure(.sessionCompanionMove, target: session, args)
        case .command(let command)? where command.isStructure: runStructure(command, session: session, destination: destination)
        case .command(.renameSession)?: startRename(session)
        case .command(.copyName)?:
            // a row gone since the right-click, or a blank name, leaves the clipboard as it was, as on a Mac
            if let id = session ?? structureWorkspace(destination), let name = name(of: id), !name.isEmpty {
                NativeTerminal.writeClipboard(Array(name.utf16) + [0], owner: window)
            }
        case .command(.restartSession)?: restartFromUI(session)
        case .command(.revealSession)?: if let session { _ = revealSession(session) }
        case .command(.retryConnection)?: if let session { retryConnection(session) }
        case .command(.clearStatus)?: clearStatus(session)
        case .command(.markForAttention)?:
            // a completed status without autoReset, so visiting the session keeps it, as on a Mac
            if let session { _ = setStatus(session, ControlSessionStatusUpdate(status: .completed, blink: nil, autoReset: false, sound: nil, ifIdle: true)) }
        case .tint(let choice)?:
            if case .parts(let parts) = choice { tintPlacement = parts }
            tint(choice, session: session, workspace: session == nil ? structureWorkspace(destination) : nil, in: storeOf(destination),
                 startingOn: tintPlacement)
        case .command(.closeSession)?: closeFromUI(session)
        case nil: break
        default: run(pick)
        }
    }

    /// run does what a menu or palette picked. The terminal takes focus first, so Find, Rename and the palettes keep
    /// the focus they move to their own field.
    private func run(_ pick: NativeMenu.Pick?) {
        log("native shell: menu picked \(pick.map { "\($0)" } ?? "nothing")")
        focus()
        userMoves += 1
        defer { userMoves -= 1 }
        switch pick {
        case .command(.editHostProfiles)?: editHostProfiles()
        case .command(let command)?: windowCommand(command)
        case .profile(let index)?: newHostSession(profile: index)
        case .defaultProfile(let index)?: setHostDefault(index)
        case .localProfile(let index)? where profiles.indices.contains(index): newSession(profiles[index])
        case .startServer(let index)? where menuServers.indices.contains(index): startServer(menuServers[index])
        case .serverSession(let index)? where menuServers.indices.contains(index): serverSessionPicked(menuServers[index])
        case .openWindow(let index)? where NativeApp.book.entries.indices.contains(index): NativeApp.openWindow(NativeApp.book.entries[index].id)
        case .goToWindow(let index)?:
            let order = NativeApp.windowOrder
            if order.indices.contains(index) { NativeApp.raise(order[index]) }
        case .tint(let choice)?: tint(choice, session: selected, workspace: nil, in: activeStore, startingOn: [.icon])
        // through the same setter as `window.tint`, so the menu, the palette and the socket cannot disagree
        case .windowTint(let choice)?:
            let id = windowID
            Task { @MainActor in
                let response = await NativeApp.setWindowTint(id, choice.applied(to: NativeApp.tint(id), startingOn: SidebarTint.windowPlacement))
                log(.outcome(response.ok), "native shell: window tint: \(response.ok ? "ok" : response.error ?? "failed")")
                if !response.ok { self.present(.notice("The window could not be tinted: \(response.error ?? "")")) }
            }
        case .recent(let index)?: reopenRecent(index)
        case .recentRemote(let index)?:
            let remote = localRecent.remote
            if remote.indices.contains(index) { openAttachedRecent(remote[index].id) }
        default: break
        }
    }

    /// tint applies a Tint pick to a session or workspace row through `session.tint`/`workspace.tint`, so a server's
    /// row is tinted where its catalog keeps it.
    private func tint(_ choice: TintChoice, session: Foundation.UUID?, workspace: Foundation.UUID?, in store: AppStore,
                      startingOn placement: Set<TintPart>) {
        let current: SidebarTint?
        if let session {
            current = store.session(withID: session)?.tint
        } else if let workspace {
            current = store.workspaces.first { $0.id == workspace }?.tint
        } else {
            return
        }
        var args = ControlArgs()
        if let tint = choice.applied(to: current, startingOn: placement) {
            args.mode = "set"
            args.tint = tint.color.rawValue
            args.tintOn = tint.parts.map(\.rawValue)
        } else {
            args.mode = "clear"
        }
        structure(session == nil ? .workspaceTint : .sessionTint, target: session ?? workspace, args)
    }

    // MARK: palettes

    /// openHeadings lists a markdown page's headings in the palette, `current` highlighted.
    func openHeadings(_ titles: [String], current: Int, go: @escaping (Int) -> Void, done: @escaping () -> Void) {
        guard let palette, !titles.isEmpty else { return }
        if paletteMode != nil || pickPalette != nil { closePalette(refocus: false) }
        headingsPalette = (titles, go, done)
        paletteMode = .headings
        paletteRows = rows(for: .headings)
        let cue = Array(Palette.Mode.headings.cue.utf16) + [0]
        let (left, top, width) = paletteFrame
        nt_palette_open(palette, cue, left, top, width)
        paletteQueryChanged(keeping: min(max(current, 0), titles.count - 1))
    }

    private func openPalette(_ mode: Palette.Mode) {
        guard let palette else { return }
        paletteMode = mode
        paletteRows = rows(for: mode)
        let cue = Array(mode.cue.utf16) + [0]
        let (left, top, width) = paletteFrame
        nt_palette_open(palette, cue, left, top, width)
        paletteQueryChanged()
        log("native shell: \(mode) palette, \(paletteRows.count) row(s)")
    }

    private func rows(for mode: Palette.Mode) -> [Palette.Row] {
        switch mode {
        case .sessions:
            let counting = settings.notifications.unseenCount
            let hidden = localStore.snoozeHiddenIDs()
            let localRows = locals.filter { !hidden.contains($0.id) }.map { local in
                let workspace = localStore.workspace(forSession: local.id)
                return Palette.Local(id: local.id, name: local.name, exited: local.exited, attention: local.attention || local.unseen > 0,
                                     unseen: counting ? local.unseen : 0, workspace: workspace?.isRoot == false ? workspace?.name ?? "" : "",
                                     parent: localStore.session(withID: local.id)?.parentID)
            }
            return Palette.sessionRows(locals: localRows, servers: servers.map { (label: $0.label, workspaces: $0.remote.store.workspaces) },
                                       unseen: counting ? serverUnseen : [:])
        case .flagEditor:
            return Palette.flagRows([(nil, localStore, !localStore.marksBlocked)]
                + servers.map { ($0.label, $0.remote.store, $0.remote.connected && !$0.remote.store.marksBlocked) })
        case .focusEditor:
            return Palette.focusRows([(nil, localStore, true)] + servers.map { ($0.label, $0.remote.store, $0.remote.connected) })
        case .commands:
            return Palette.commandRows(windowEntries + NativeMenu.windowTints(NativeApp.tint(windowID))
                                       + NativeMenu.sessionTints(enabled: selected != nil && !activeStore.marksBlocked)
                                       + NativeMenu.logLevel(LogState.level) + NativeMenu.diagnostics())
                + Palette.customCommandRows(Keys.keymap.keymap.commands, badge: L10n.t("customCommand.badge"), enabled: selected != nil)
        case .customCommands:
            return Palette.customCommandRows(Keys.keymap.keymap.commands, enabled: selected != nil)
        case .headings:
            return (headingsPalette?.titles ?? []).enumerated().map { Palette.Row(title: $1, target: .heading($0)) }
        case .attention:
            let localRows = locals.map { local in
                let workspace = localStore.workspace(forSession: local.id)
                let subtitle = workspace?.isRoot == false ? workspace?.name ?? "" : ""
                return (local.id, local.name, subtitle, local.indicator.status, local.stored.statusChangedAt)
            }
            let serverRows = servers.flatMap { server in
                server.remote.store.workspaces.flatMap { workspace in
                    let subtitle = workspace.isRoot ? server.label : "\(server.label) · \(workspace.name)"
                    return workspace.sessions.map { session in
                        (session.id, session.displayName, subtitle, session.agentIndicator.status, session.statusChangedAt)
                    }
                }
            }
            return Palette.attentionRows(localRows + serverRows)
        }
    }

    /// paletteFrame centres the palette over the terminal, under the title bar.
    var paletteFrame: (Int32, Int32, Int32) {
        let area = max(clientRect.right - sidebarWidth, 1)
        let width = max(min(scaled(Int32((640 * paletteScale).rounded())), area - scaled(32)), min(area, scaled(240)))
        return (sidebarWidth + (area - width) / 2, contentSpan.top + scaled(8), width)
    }

    private func placePalette() {
        guard let palette else { return }
        let (left, top, width) = paletteFrame
        nt_palette_place(palette, left, top, width)
    }

    fileprivate func paletteQueryChanged(keeping highlight: Int = 0) {
        guard let palette, paletteMode != nil || pickPalette != nil else { return }
        if pickPalette == nil, let mode = paletteMode { paletteRows = rows(for: mode) }
        var text = [UInt16](repeating: 0, count: 512)
        let length = nt_palette_query(palette, &text, Int32(text.count))
        let query = String(decoding: text.prefix(Int(max(length, 0))), as: UTF16.self)
        var selection = Int32(highlight)
        if let pick = pickPalette {
            paletteShown = Palette.pickRows(pick, query: query)
            if query == pickSeedQuery { selection = Int32(Palette.pickSeed(pick, rows: paletteShown)) } else { pickSeedQuery = nil }
        } else {
            paletteShown = Palette.filter(paletteRows, query: query)
        }
        let lines = paletteShown.map { (Array($0.title.utf16) + [0], Array($0.subtitle.utf16) + [0], Array($0.detail.utf16) + [0], $0.enabled) }
        withPaletteRows(lines) { nt_palette_set_rows(palette, $0, Int32(lines.count), selection) }
    }

    /// withPaletteRows lends the shim pointers into `lines`, valid for the call only.
    func withPaletteRows(_ lines: [([UInt16], [UInt16], [UInt16], Bool)], _ body: (UnsafePointer<nt_palette_row>?) -> Void) {
        var rows: [nt_palette_row] = []
        func lend(_ index: Int) {
            guard index < lines.count else { return rows.withUnsafeBufferPointer { body($0.baseAddress) } }
            lines[index].0.withUnsafeBufferPointer { title in
                lines[index].1.withUnsafeBufferPointer { subtitle in
                    lines[index].2.withUnsafeBufferPointer { detail in
                        rows.append(nt_palette_row(title: title.baseAddress, subtitle: subtitle.baseAddress, detail: detail.baseAddress,
                                                   enabled: lines[index].3 ? 1 : 0))
                        lend(index + 1)
                    }
                }
            }
        }
        lend(0)
    }

    /// paletteRun runs the highlighted row if it can still act: a row is checked again against the window as it is
    /// now, and an inert one leaves the palette open, as on a Mac.
    fileprivate func paletteRun(_ index: Int) {
        guard paletteShown.indices.contains(index) else { return }
        let row = paletteShown[index]
        if pickPalette != nil {
            resolvePick(row.target)
            return
        }
        guard let mode = paletteMode else { return }
        if case .heading(let index) = row.target {
            let go = headingsPalette?.go
            closePalette(refocus: false)
            go?(index)
            return
        }
        guard let live = rows(for: mode).first(where: { $0.target == row.target }), live.enabled else {
            log(.warn, "native shell: palette row \(row.title) cannot run now")
            return
        }
        if case .flag(let id) = row.target {
            var args = ControlArgs()
            args.mode = "toggle"
            structure(.sessionFlag, target: id, args) { [weak self] _ in
                if self?.paletteMode == .flagEditor { self?.paletteQueryChanged(keeping: index) }
            }
            return
        }
        if case .focus(let id) = row.target {
            let member = ([localStore] + servers.map(\.remote.store)).contains { $0.focusedWorkspaceIDs.contains(id) }
            setFocus(id, member: !member) { [weak self] in
                if self?.paletteMode == .focusEditor { self?.paletteQueryChanged(keeping: index) }
            }
            return
        }
        closePalette(refocus: false)
        switch row.target {
        case .flag, .focus: break
        case .session(let id):
            let indicator = mode == .attention ? agentIndicator(of: id) : nil
            select(id, records: true)
            revealStatusPane(id, indicator)
            focus()
        case .pick(let pick):
            run(pick)
        case .customCommand(let name):
            if let command = Keys.keymap.command(named: name) { runCustomCommand(command) }
        case .pickChoice, .pickCustom, .heading:
            break
        }
    }

    /// revealStatusPane shows and focuses the pane that set a blocked or completed status, as attention does on a Mac;
    /// an active session keeps its current pane.
    func revealStatusPane(_ id: Foundation.UUID, _ indicator: AgentIndicator?) {
        guard let indicator, indicator.status.needsAttention else { return }
        switch indicator.statusPane {
        case .right:
            if let session = local(id), session.splitTerminal != nil {
                if session.scratchShown { setScratch(id, shown: false, command: nil) }
                localStore.setSplitVisibility(id, shown: true)
                session.stored.splitFocused = true
                panesChanged(id)
            }
        case .scratch: if local(id)?.scratch != nil { setScratch(id, shown: true, command: nil) }
        case .left, nil:
            if local(id)?.scratchShown == true { setScratch(id, shown: false, command: nil) }
            focusPaneKey(split: false)
        }
    }

    /// stepAttention selects the previous or next session needing attention in sidebar order, revealing its status pane.
    private func stepAttention(forward: Bool) {
        noteUserActivity()
        if settings.agentStatus.acrossWindows, NativeApp.shells.count > 1 {
            _ = stepAttentionAcrossWindows(forward: forward)
            return
        }
        guard let next = SessionSidebar.attentionNeighbor(of: selected, in: tagged, forward: forward,
                                                          stops: { settings.agentStatus.stops(agentStatus(of: $0)) }) else { return }
        let indicator = agentIndicator(of: next)
        select(next)
        revealStatusPane(next, indicator)
        focus()
    }

    func closePalette(refocus: Bool, why: String = "closed") {
        guard paletteMode != nil || pickPalette != nil else { return }
        let cancelled = pickPalette.map { pick in pickController.pending?.id == pick.id } == true
        let headingsDone = paletteMode == .headings ? headingsPalette?.done : nil
        headingsPalette = nil
        if cancelled { log("native shell: palette cancels pick \(pickPalette?.id ?? ""): \(why)") }
        pickPalette = nil
        paletteMode = nil
        paletteRows = []
        paletteShown = []
        if let palette { nt_palette_close(palette) }
        if cancelled {
            pickController.cancel()
            syncInteractions()
        }
        if refocus {
            if let headingsDone { headingsDone() } else { focus() }
        }
    }

    // MARK: title bar

    var titleBar: TitleBar { titleBar(of: window) }

    /// customWindowName is the name the user gave this local window, as a Mac's title bar shows it, or a server window's
    /// server, which names the host its sessions run on.
    var customWindowName: String? {
        if let serverName { return NativeApp.serverLabel(serverName) }
        guard let name = NativeApp.book.entry(windowID)?.name, !WindowInfo.isAutoName(name) else { return nil }
        return name
    }

    private var windowMark: WindowMark? {
        WindowMark(tint: NativeApp.tint(windowID), name: settings.interface.hidden.contains(.windowName) ? nil : customWindowName)
    }

    /// titleBar(of:) reads the window it is given: the frame messages arrive while CreateWindowExW has not returned.
    private func titleBar(of window: HWND?) -> TitleBar {
        var client = RECT()
        GetClientRect(window, &client)
        return TitleBar(width: client.right, sidebarWidth: sidebarWidth, dpi: dpi, hidden: fullscreen, mode: settings.interface.toolbar,
                        attention: settings.notifications.attentionIndicator, elements: settings.interface.hidden,
                        update: NativeUpdates.shared.showsButton, windowMark: windowMark, dashboard: dashboard != nil)
    }

    /// windowMarkChanged lays the bar out again after a rename or a tint, which move the sidebar toggle with the mark.
    func windowMarkChanged() {
        titleChanged()
        layout()
    }

    func invalidateTitleBar() {
        guard let window else { return }
        var rect = RECT(left: 0, top: 0, right: titleBar.width, bottom: titleBar.contentTop)
        InvalidateRect(window, &rect, false)
    }

    /// titleChanged shows the selected session's name and agent context in the title bar and on the taskbar.
    func titleChanged() {
        let context = selected.flatMap { id in locals.first { $0.id == id }.map(\.context) ?? serverSession(id)?.effectiveContext }
        let name = selected.flatMap(name(of:))
        // the taskbar and Alt+Tab show no mark, so they lead with the window's own name
        let title = [customWindowName, TitleBar.caption(name: name, context: context)].compactMap { $0 }.joined(separator: " \u{2014} ")
        let row = selected.flatMap(paneRow)
        let painted = TitleBar.caption(name: name, context: context, workspace: row.flatMap { $0.store.workspace(forSession: $0.row.id)?.name },
                                       host: row?.row.remoteHost, detail: selected.flatMap { local($0)?.stored ?? serverSession($0) }?.subtitleDetail,
                                       hidden: settings.interface.hidden, mode: settings.interface.toolbar)
        guard let window, title != shownTitle || painted != paintedTitle else { return }
        if title != shownTitle { SetWindowTextW(window, Array(title.utf16) + [0]) }
        shownTitle = title
        paintedTitle = painted
        invalidateTitleBar()
    }

    func updateTips() {
        let bar = titleBar
        let icon = bar.appIcon
        let systemMenuTip = Array(L10n.t("titleBar.systemMenu").utf16) + [0]
        systemMenuTip.withUnsafeBufferPointer { tip in
            nt_tooltip_set(tooltip, UnsafeMutableRawPointer(window), 100, icon.left, 0, icon.right, bar.height, tip.baseAddress)
        }
        for button in TitleBar.Button.allCases where !button.isCaption {
            let span = bar.span(of: button)
            let text = button == .dashboard && bar.dashboard ? L10n.t("shell.exitDashboard") : button.tip(Keys.keymap.shortcuts) ?? ""
            let tip = Array((bar.shows(button) ? text : "").utf16) + [0]
            nt_tooltip_set(tooltip, UnsafeMutableRawPointer(window), UInt(button.rawValue + 1), span.left, 0, span.right, bar.height, tip)
        }
        for (command, button) in footerButtons {
            let chord = menuShortcuts[command] ?? command.shortcut
            let tip = chord.isEmpty ? command.title : "\(command.title) (\(chord))"
            nt_tooltip_for_control(tooltip, UnsafeMutableRawPointer(window), UnsafeMutableRawPointer(button), Array(tip.utf16) + [0])
        }
    }

    /// frameThickness is the resize band Windows gives a sizable frame, the part it hangs off the monitor when maximized.
    fileprivate static func frameThickness(_ window: HWND?) -> Int32 {
        let dpi = GetDpiForWindow(window)
        return GetSystemMetricsForDpi(SM_CYFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi)
    }

    /// clientArea answers WM_NCCALCSIZE: the client takes the caption and keeps the side and bottom frame Windows resizes
    /// from; maximized, its top comes down by the frame that hangs above the monitor.
    fileprivate static func clientArea(_ window: HWND?, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
        guard wParam != 0, let params = UnsafeMutablePointer<NCCALCSIZE_PARAMS>(bitPattern: Int(lParam)) else {
            return DefWindowProcW(window, UINT(WM_NCCALCSIZE), wParam, lParam)
        }
        let top = params.pointee.rgrc.0.top
        let result = DefWindowProcW(window, UINT(WM_NCCALCSIZE), wParam, lParam)
        // full screen drops the frame, so a maximized window's top no longer hangs above the monitor
        let framed = GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(WS_THICKFRAME) != 0
        params.pointee.rgrc.0.top = top + (framed && IsZoomed(window) ? frameThickness(window) : 0)
        return result
    }

    /// hitTest answers WM_NCHITTEST: Windows' own frame at the sides and bottom, then the title bar's top edge, caption
    /// buttons and drag area; its action buttons and everything below are client.
    fileprivate func hitTest(_ window: HWND?, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
        let frame = DefWindowProcW(window, UINT(WM_NCHITTEST), wParam, lParam)
        guard frame == hitClient else { return frame }
        var point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))
        ScreenToClient(window, &point)
        switch titleBar(of: window).hit(x: point.x, y: point.y, topBorder: IsZoomed(window) ? 0 : Self.frameThickness(window)) {
        case .top: return hitTop
        case .caption: return hitCaption
        case .button(let button): return button.hitCode ?? hitClient
        case .appIcon, .menuTab: return hitClient
        case .outside: return hitClient
        }
    }

    /// clientButton is the action button under a client point; caption buttons are the frame's, never the client's.
    private func clientButton(_ lParam: LPARAM) -> TitleBar.Button? {
        let x = Int32(Int16(truncatingIfNeeded: lParam)), y = Int32(Int16(truncatingIfNeeded: lParam >> 16))
        guard case .button(let button) = titleBar.hit(x: x, y: y, topBorder: 0), !button.isCaption, enabled(button) else { return nil }
        return button
    }

    /// hover lights `button`; Windows reports leaving the client and the frame separately, so each clears only its own.
    fileprivate func hover(_ button: TitleBar.Button?, frame: Bool) {
        var track = TRACKMOUSEEVENT(cbSize: DWORD(MemoryLayout<TRACKMOUSEEVENT>.size), dwFlags: frame ? trackLeaveFrame : trackLeave,
                                    hwndTrack: window, dwHoverTime: 0)
        TrackMouseEvent(&track)
        guard button != hovered else { return }
        hovered = button
        invalidateTitleBar()
    }

    fileprivate func left(frame: Bool) {
        guard let hovered, hovered.isCaption == frame else { return }
        if pressed == hovered && frame { pressed = nil }
        self.hovered = nil
        invalidateTitleBar()
    }

    private func titlePoint(_ lParam: LPARAM) -> (x: Int32, y: Int32) {
        (Int32(Int16(truncatingIfNeeded: lParam)), Int32(Int16(truncatingIfNeeded: lParam >> 16)))
    }

    private func menuTab(at x: Int32, y: Int32) -> Int? { titleBar.menuTab(x: x, y: y) }

    private func refreshMenuBarHighlight(x: Int32, y: Int32) {
        let tab = menuTab(at: x, y: y)
        guard tab != menuBarHighlight else { return }
        menuBarHighlight = tab
        invalidateTitleBar()
    }

    private func refreshAppIconHighlight(x: Int32, y: Int32) {
        let lit = titleBar.hit(x: x, y: y, topBorder: 0) == .appIcon || pressedAppIcon
        guard lit != appIconHighlight else { return }
        appIconHighlight = lit
        invalidateTitleBar()
    }

    private func systemMenu(atClient x: Int32, y: Int32) {
        var point = POINT(x: x, y: y)
        ClientToScreen(window, &point)
        let lParam = LPARAM(Int(UInt16(truncatingIfNeeded: point.y)) << 16 | Int(UInt16(truncatingIfNeeded: point.x)))
        systemMenu(lParam)
    }

    fileprivate func mouseMoved(_ lParam: LPARAM) {
        if dragDivider(lParam) { return }
        let (x, y) = titlePoint(lParam)
        refreshMenuBarHighlight(x: x, y: y)
        refreshAppIconHighlight(x: x, y: y)
        hover(clientButton(lParam), frame: false)
    }

    fileprivate func mouseDown(_ lParam: LPARAM, double: Bool = false) {
        if bodyMouseDown(lParam, double: double) { return }
        let (x, y) = titlePoint(lParam)
        if y < titleBar.height, titleBar.hit(x: x, y: y, topBorder: 0) == .appIcon {
            pressedAppIcon = true
            appIconHighlight = true
            SetCapture(window)
            invalidateTitleBar()
            return
        }
        if let tab = menuTab(at: x, y: y) {
            pressedMenuTab = tab
            menuBarHighlight = tab
            SetCapture(window)
            invalidateTitleBar()
            return
        }
        guard let button = clientButton(lParam) else { return }
        pressed = button
        SetCapture(window)
        invalidateTitleBar()
    }

    fileprivate func mouseUp(_ lParam: LPARAM) {
        if endDividerDrag(lParam) { return }
        if pressedAppIcon {
            pressedAppIcon = false
            ReleaseCapture()
            let (x, y) = titlePoint(lParam)
            if titleBar.hit(x: x, y: y, topBorder: 0) == .appIcon { systemMenu(atClient: x, y: y) }
            appIconHighlight = titleBar.hit(x: x, y: y, topBorder: 0) == .appIcon
            invalidateTitleBar()
            return
        }
        if let tab = pressedMenuTab {
            pressedMenuTab = nil
            ReleaseCapture()
            let (x, y) = titlePoint(lParam)
            if menuTab(at: x, y: y) == tab { openMenuTab(tab) }
            invalidateTitleBar()
            return
        }
        guard let button = pressed, !button.isCaption else { return }
        pressed = nil
        ReleaseCapture()
        invalidateTitleBar()
        if clientButton(lParam) == button { PostMessageW(window, Self.titleActionMessage, WPARAM(button.rawValue), 0) }
    }

    /// frameDown takes a caption button's press so DefWindowProc does not run its own, which draws the classic buttons.
    fileprivate func frameDown(_ wParam: WPARAM) -> Bool {
        guard let button = TitleBar.Button(hitCode: LRESULT(truncatingIfNeeded: wParam)) else { return false }
        pressed = button
        invalidateTitleBar()
        return true
    }

    fileprivate func frameUp(_ wParam: WPARAM) -> Bool {
        guard let button = pressed, button.isCaption else { return false }
        pressed = nil
        invalidateTitleBar()
        if TitleBar.Button(hitCode: LRESULT(truncatingIfNeeded: wParam)) == button {
            PostMessageW(window, Self.titleActionMessage, WPARAM(button.rawValue), 0)
        }
        return true
    }

    /// titleActionMessage carries a released button's action out of the mouse message, as the Win-key hook posts its
    /// command: a new session or a menu then runs with no button message or capture in flight.
    fileprivate static let titleActionMessage = UINT(WM_APP + 23)
    /// cameToFrontMessage runs cameToFront once the activation that posted it is over (WM_NCACTIVATE)
    fileprivate static let cameToFrontMessage = UINT(WM_APP + 24)

    fileprivate func act(_ button: TitleBar.Button) {
        switch button {
        case .minimize: ShowWindow(window, SW_MINIMIZE)
        case .maximize: ShowWindow(window, IsZoomed(window) ? SW_RESTORE : SW_MAXIMIZE)
        case .close: PostMessageW(window, UINT(WM_CLOSE), 0, 0)
        case .split: if enabled(button) { splitKey(nil) }
        case .sidebar, .quick, .dashboard, .scratch, .overlays, .zoom, .attention, .update, .back, .forward, .settings:
            if enabled(button), let command = button.command { windowCommand(command) }
        case .customCommands: if enabled(button) { showCustomCommands(under: button) }
        case .recent: if enabled(button) { showRecentSessions(under: button) }
        case .snoozed: if enabled(button) { showSnoozed() }
        }
    }

    fileprivate func activated(_ active: Bool) {
        // a Ctrl release while another window has the keyboard never arrives, so the switch ends without a pick
        if !active { cancelSessionSwitch() }
        windowActive = active
        invalidateTitleBar()
    }

    /// fromKeyboard is whether a WM_CONTEXTMENU came from the keyboard, whose point is (-1, -1).
    fileprivate static func fromKeyboard(_ lParam: LPARAM) -> Bool {
        Int16(truncatingIfNeeded: lParam) == -1 && Int16(truncatingIfNeeded: lParam >> 16) == -1
    }

    /// systemMenu shows the window menu at a WM_CONTEXTMENU's point: DefWindowProc finds no caption in a frame that has
    /// none, so the app icon shows it itself, with what the window's state allows enabled.
    fileprivate func systemMenu(_ lParam: LPARAM) {
        guard let menu = GetSystemMenu(window, false) else { return }
        let zoomed = IsZoomed(window)
        for (item, enabled) in [(SC_RESTORE, zoomed), (SC_MOVE, !zoomed), (SC_SIZE, !zoomed), (SC_MINIMIZE, true), (SC_MAXIMIZE, !zoomed),
                                (SC_CLOSE, true)] {
            EnableMenuItem(menu, UINT(item), UINT(MF_BYCOMMAND) | UINT(enabled ? MF_ENABLED : MF_GRAYED))
        }
        let picked = nt_track_menu(UnsafeMutableRawPointer(menu), UnsafeMutableRawPointer(window), Int32(Int16(truncatingIfNeeded: lParam)),
                                   Int32(Int16(truncatingIfNeeded: lParam >> 16)))
        if picked != 0 { PostMessageW(window, UINT(WM_SYSCOMMAND), WPARAM(picked), 0) }
    }

    /// windowContextMenu shows the caption's menu for this window at a WM_CONTEXTMENU's point.
    fileprivate func windowContextMenu(_ lParam: LPARAM) {
        let local = serverName == nil
        servers.first?.remote.refreshProfiles()
        let entries = NativeMenu.windowContext(host: windowHost, canRename: local, canDelete: local && NativeApp.book.canRemove, tint: NativeApp.tint(windowID),
                                               exposed: NativeApp.isExposed(windowID), canExpose: canExposeWindow, shortcuts: menuShortcuts)
        run(showMenu(entries, owner: window, at: POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))))
    }

    /// inCaption is whether a WM_CONTEXTMENU's screen point is on the title bar's drag area, which shows this window's menu.
    fileprivate func inCaption(_ lParam: LPARAM) -> Bool {
        hitTest(window, 0, lParam) == hitCaption
    }

    /// onTitleButton is whether a WM_CONTEXTMENU's screen point is on one of the title bar's buttons, which have none.
    fileprivate func onTitleButton(_ lParam: LPARAM) -> Bool {
        var point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))
        ScreenToClient(window, &point)
        if case .button = titleBar.hit(x: point.x, y: point.y, topBorder: 0) { return true }
        return false
    }

    fileprivate func onAppIcon(_ lParam: LPARAM) -> Bool {
        var point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))
        ScreenToClient(window, &point)
        return titleBar.hit(x: point.x, y: point.y, topBorder: 0) == .appIcon
    }

    fileprivate func paint() {
        let bar = titleBar
        let maximized = IsZoomed(window)
        let buttons = TitleBar.Button.allCases.filter(bar.shows).map { button in
            let span = bar.span(of: button)
            let lit = hovered == button && (pressed == nil || pressed == button)
            let state: Int32 = !enabled(button) ? 3 : lit ? (pressed == button ? 2 : 1) : buttonIsActive(button) ? 4 : 0
            // the open dashboard's button exits it
            let glyph: UInt16 = button == .dashboard && bar.dashboard ? 0xE711 : button.glyph(maximized: maximized)
            return nt_title_button(left: span.left, right: span.right, glyph: glyph,
                                   kind: button == .close ? 2 : button.isCaption ? 1 : 0, state: state,
                                   color: button == .attention && anyBlocked ? blockedColor : button == .update ? accentColor : UInt32.max)
        }
        let spans = bar.menuSpans
        var labels = spans.map { Array(MenuBarLayout.title($0.index).utf16) + [0] }
        var tabs = spans.enumerated().map { offset, entry in
            nt_menu_tab(left: entry.span.left, right: entry.span.right, label: nil,
                        lit: menuBarHighlight == entry.index || pressedMenuTab == entry.index ? 1 : 0)
        }
        let tabCount = Int32(spans.count)
        withMenuTabLabels(&labels, tabs: &tabs) { tabPtr in
            buttons.withUnsafeBufferPointer { buttons in
                let title = Array((bar.dashboard ? NativeDashboard.title(windowName: customWindowName) : paintedTitle).utf16) + [0]
                title.withUnsafeBufferPointer { title in
                    let iconLit = appIconHighlight || pressedAppIcon
                    let mark = bar.dashboard || bar.mode == .hidden ? nil : windowMark
                    let markSpan = bar.markSpan(mark)
                    let hwnd = UnsafeMutableRawPointer(window), paintDpi = dpi, active: Int32 = windowActive ? 1 : 0, strip = footerStrip
                    func paint(label: UnsafePointer<UInt16>?, dashboard: UnsafePointer<nt_dashboard>?) {
                        let (light, dark) = mark?.tint.map { ($0.color.rgb(dark: false), $0.color.rgb(dark: true)) } ?? (0, 0)
                        nt_title_bar_paint(hwnd, paintDpi, bar.height, bar.contentTop, bar.appIcon.right,
                                           iconLit ? 1 : 0, title.baseAddress, bar.title.left, bar.title.right, buttons.baseAddress,
                                           Int32(buttons.count), active, tabPtr, tabCount, markSpan.left, markSpan.right,
                                           light, dark, mark?.paintParts ?? 0, label, strip.right, strip.top, strip.bottom, dashboard)
                    }
                    withDashboardPaint { dashboard in
                        if let name = mark?.name {
                            Array(name.utf16 + [0]).withUnsafeBufferPointer { paint(label: $0.baseAddress, dashboard: dashboard) }
                        } else {
                            paint(label: nil, dashboard: dashboard)
                        }
                    }
                }
            }
        }
    }

    /// withMenuTabLabels lends label pointers into `labels` for the paint call only.
    private func withMenuTabLabels(_ labels: inout [[UInt16]], tabs: inout [nt_menu_tab], _ body: (UnsafePointer<nt_menu_tab>?) -> Void) {
        func lend(_ index: Int) {
            guard index < labels.count else { return tabs.withUnsafeBufferPointer { body($0.baseAddress) } }
            labels[index].withUnsafeBufferPointer { label in
                tabs[index].label = label.baseAddress
                lend(index + 1)
            }
        }
        lend(0)
    }
}

private let hitClient: LRESULT = 1
private let hitCaption: LRESULT = 2
private let hitTop: LRESULT = 12
private let trackLeave = DWORD(0x2)        // TME_LEAVE
private let trackLeaveFrame = DWORD(0x12)  // TME_LEAVE | TME_NONCLIENT
private let messageNCMouseMove = UINT(0x00A0)
private let messageNCLeftDown = UINT(0x00A1)
private let messageNCLeftUp = UINT(0x00A2)
private let messageNCMouseLeave = UINT(0x02A2)
private let messageMouseLeave = UINT(0x02A3)

private extension TitleBar.Button {
    /// hitCode is what WM_NCHITTEST answers for a caption button (HTMINBUTTON, HTMAXBUTTON, HTCLOSE).
    var hitCode: LRESULT? {
        switch self {
        case .minimize: 8
        case .maximize: 9
        case .close: 20
        default: nil
        }
    }

    init?(hitCode: LRESULT) {
        guard let button = Self.allCases.first(where: { $0.hitCode == hitCode }) else { return nil }
        self = button
    }

    func glyph(maximized: Bool) -> UInt16 {
        switch self {
        case .sidebar: 0xE90C  // DockLeft, a Mac's sidebar.left
        case .scratch: 0xE737
        case .overlays: 0xE8A7
        case .quick: 0xE756
        case .split: 0xE8A0
        case .dashboard: 0xE8A9
        case .zoom: 0xE740
        case .attention: 0xEA8F
        case .update: 0xE896
        case .customCommands: 0xE712
        case .settings: 0xE713
        case .recent: 0xE81C
        case .snoozed: 0xE708
        case .back: 0xE72B
        case .forward: 0xE72A
        case .minimize: 0xE921
        case .maximize: maximized ? 0xE923 : 0xE922
        case .close: 0xE8BB
        }
    }
}

private let shellWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        guard let shell = NativeApp.shell(for: window) else { return DefWindowProcW(window, message, wParam, lParam) }
        switch message {
        case UINT(WM_SIZE):
            shell.resized()
            return 0
        case UINT(WM_SETFOCUS):
            shell.focus()
            return 0
        case UINT(WM_KEYDOWN), UINT(WM_SYSKEYDOWN):
            if shell.dashboardKey(Int32(truncatingIfNeeded: wParam), repeating: lParam & (1 << 30) != 0) { return 0 }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_SETCURSOR):
            if lParam & 0xFFFF == LPARAM(HTCLIENT), let starting = Startup.cursor() {
                SetCursor(starting)
                return 1
            }
            if lParam & 0xFFFF == LPARAM(HTCLIENT), shell.dividerCursor() { return 1 }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_LBUTTONDBLCLK):
            shell.mouseDown(lParam, double: true)
            return 0
        case UINT(NT_SIDEBAR_CLICK):
            if let point = UnsafePointer<NtSidebarPoint>(bitPattern: Int(lParam)) { shell.ownSidebarClick(point.pointee) }
            return 0
        case UINT(NT_SIDEBAR_KEY):
            shell.ownSidebarKey(Int32(truncatingIfNeeded: wParam))
            return 0
        case UINT(NT_SIDEBAR_DRAG):
            guard let query = UnsafeMutablePointer<NtSidebarDrag>(bitPattern: Int(lParam)) else { return 0 }
            return shell.ownSidebarDrag(&query.pointee)
        case UINT(NT_SIDEBAR_EDITED):
            shell.ownRenamed(keep: wParam == 1, text: UnsafePointer<UInt16>(bitPattern: Int(lParam)))
            return 0
        case UINT(WM_CONTEXTMENU) where shell.ownSidebar != nil && UInt(bitPattern: Int(bitPattern: shell.ownSidebar)) == wParam:
            shell.ownSidebarMenu(lParam)
            return 0
        case UINT(NT_SIDEBAR_CHAR):
            shell.ownSidebarCharacter(UInt16(truncatingIfNeeded: wParam))
            return 0
        case UINT(WM_NOTIFY):
            return 0
        case UINT(WM_NCCALCSIZE):
            return NativeShell.clientArea(window, wParam, lParam)
        case UINT(WM_NCHITTEST):
            return shell.hitTest(window, wParam, lParam)
        case UINT(WM_PAINT):
            shell.paint()
            return 0
        case UINT(WM_ERASEBKGND):
            return 1
        case UINT(WM_NCACTIVATE):
            // Windows may send nothing else when the window comes forward: activated at launch while the desktop or
            // another app kept the front, it counts as the active window already, so a click or Alt+Tab that brings it
            // forward sends no WM_ACTIVATE and no WM_SETFOCUS, only this (focus logs on win11 and Azure). The rest of
            // the activation, a click's WM_MOUSEACTIVATE included, is sent before a posted message is read.
            if wParam != 0 { PostMessageW(window, NativeShell.cameToFrontMessage, 0, 0) }
            return DefWindowProcW(window, message, wParam, lParam)
        case NativeShell.cameToFrontMessage:
            shell.cameToFront()
            return 0
        case UINT(WM_ACTIVATE):
            shell.activated(wParam & 0xFFFF != WPARAM(WA_INACTIVE))
            if wParam & 0xFFFF != WPARAM(WA_INACTIVE) { NativeApp.activated(shell) }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_MOUSEMOVE):
            shell.mouseMoved(lParam)
            return 0
        case UINT(WM_LBUTTONDOWN):
            shell.mouseDown(lParam)
            return 0
        case UINT(WM_LBUTTONUP):
            shell.mouseUp(lParam)
            return 0
        case messageMouseLeave:
            shell.left(frame: false)
            return 0
        case messageNCMouseMove:
            shell.hover(TitleBar.Button(hitCode: LRESULT(truncatingIfNeeded: wParam)), frame: true)
            return DefWindowProcW(window, message, wParam, lParam)
        case messageNCMouseLeave:
            shell.left(frame: true)
            return DefWindowProcW(window, message, wParam, lParam)
        case messageNCLeftDown:
            return shell.frameDown(wParam) ? 0 : DefWindowProcW(window, message, wParam, lParam)
        case messageNCLeftUp:
            return shell.frameUp(wParam) ? 0 : DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_COMMAND):
            let notification = wParam >> 16 & 0xFFFF
            if notification == WPARAM(EN_CHANGE) { shell.findChanged() }
            if notification == WPARAM(BN_CLICKED), lParam != 0 { shell.sidebarFooterClicked(lParam) }
            return 0
        case UINT(WM_DRAWITEM) where shell.paintSidebarFooterButton(lParam):
            return 1
        case NativeShell.titleActionMessage:
            if let button = TitleBar.Button(rawValue: Int(wParam)) { shell.act(button) }
            return 0
        case UINT(NT_DIVIDER_HIT):
            return shell.onSidebarDivider(screen: lParam) || shell.onSidebarPanelEdge(screen: lParam) ? 1 : 0
        case UINT(NT_PAGE_STATE):
            PageOverlayFrame.drainAll()
            shell.placeOverlays()
            shell.sidebarPanelStateChanged()
            return 0
        case UINT(NT_PALETTE_QUERY):
            shell.paletteQueryChanged()
            return 0
        case UINT(NT_PALETTE_RUN):
            shell.paletteRun(Int(Int32(truncatingIfNeeded: wParam)))
            return 0
        case UINT(NT_PALETTE_CLOSE):
            shell.closePalette(refocus: wParam == 0, why: wParam == 0 ? "Esc" : "focus moved to \(NativeShell.focusedClass())")
            return 0
        case UINT(NT_FIND_NEXT):
            shell.findNext(newer: wParam != 0)
            return 0
        case UINT(NT_FIND_CLOSE):
            shell.closeFindBar()
            return 0
        case UINT(WM_CTLCOLOREDIT):
            return shell.editColors(HDC(bitPattern: UInt(wParam)))
        // DefWindowProc answers a caption's right click with the system menu itself and sends no WM_CONTEXTMENU
        case UINT(WM_NCRBUTTONDOWN) where wParam == WPARAM(hitCaption):
            return 0
        case UINT(WM_NCRBUTTONUP) where wParam == WPARAM(hitCaption):
            shell.windowContextMenu(lParam)
            return 0
        case UINT(WM_CONTEXTMENU) where !NativeShell.fromKeyboard(lParam) && shell.onAppIcon(lParam):
            shell.systemMenu(lParam)
            return 0
        case UINT(WM_CONTEXTMENU) where !NativeShell.fromKeyboard(lParam) && shell.inCaption(lParam):
            shell.windowContextMenu(lParam)
            return 0
        case UINT(WM_CONTEXTMENU) where !NativeShell.fromKeyboard(lParam) && shell.onTitleButton(lParam):
            return 0
        case UINT(WM_CTLCOLORSTATIC):
            return shell.staticColors(HDC(bitPattern: UInt(wParam)), HWND(bitPattern: Int(lParam)))
        case UINT(WM_DPICHANGED):
            if let suggested = UnsafePointer<RECT>(bitPattern: UInt(lParam)) {
                shell.dpiChanged(UInt32(wParam >> 16 & 0xFFFF), suggested: suggested.pointee)
            }
            return 0
        case UINT(WM_CLOSE):
            NativeApp.closeWindow(shell)
            return 0
        case UINT(WM_POWERBROADCAST) where wParam == WPARAM(PBT_APMRESUMEAUTOMATIC):
            shell.sweepSnoozes()
            return 1
        case UINT(WM_POWERBROADCAST) where PCDisplay.powerBroadcast(wParam, lParam):
            return 1
        case UINT(WM_TIMECHANGE):
            shell.sweepSnoozes()
            return 0
        case UINT(WM_SETTINGCHANGE):
            switch UnsafePointer<UInt16>(bitPattern: Int(lParam)).map({ String(decodingCString: $0, as: UTF16.self) }) {
            case "ImmersiveColorSet": shell.systemAppearanceChanged()
            case "Environment": SavedEnvironment.changed()
            default: break
            }
            if wParam == WPARAM(SPI_SETHIGHCONTRAST) { shell.applyChrome() }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_SYSCOLORCHANGE):
            // High Contrast's colors
            shell.applyChrome()
            return 0
        case WinKeyHook.commandMessage:
            if let command = NativeMenu.Command(rawValue: Int(wParam)) { shell.windowCommand(command) }
            return 0
        case UINT(WM_TIMER) where wParam == NativeShell.blinkTimer:
            shell.blinkTick()
            return 0
        case UINT(WM_TIMER) where wParam == NativeShell.dashboardPulseTimer:
            shell.dashboardPulseTick()
            return 0
        case UINT(WM_TIMER) where wParam == NativeShell.dashboardClickTimer:
            shell.dashboardClickTick()
            return 0
        case UINT(WM_TIMER) where wParam == NativeShell.sidebarSyncTimer:
            shell.sidebarSyncTick()
            return 0
        case UINT(WM_TIMER) where wParam == NativeShell.autoFollowTimer:
            shell.tickAutoFollow()
            return 0
        case UINT(WM_TIMER) where wParam == NativeShell.reconnectTimer:
            shell.tickServerReconnects()
            return 0
        case UINT(WM_ENDSESSION) where wParam != 0:
            // Windows ends the app without waiting, so the reviews are asked to save and nothing waits for them
            ReviewClosing(windows: [shell.windowID]).saveNow()
            return 0
        case UINT(WM_DESTROY):
            // what ssh asks in this window moves on before its dialog goes, which would read as Cancel (#588)
            if let name = shell.serverName { AskpassService.shared.leave(name) }
            shell.appDialogs.dismissAll()
            shell.closing()
            NativeApp.closed(shell)
            return 0
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}

// MARK: control

extension NativeShell: NativeControlHost {
    var agentHooks: AgentHookEngine? { NativeApp.agentHooks }

    /// runAction refuses what the command palette would not run: anything under an app dialog, and a menu item that
    /// is disabled now. It runs on the next turn, so a dialog the command opens never holds the reply.
    func runAction(_ command: NativeMenu.Command, named name: String) -> String? {
        guard appDialogs.isEmpty, IsWindowEnabled(window) else { return "modal dialog is open" }
        func find(in entries: [NativeMenu.Entry]) -> NativeMenu.Entry? {
            for entry in entries {
                if entry.pick == .command(command) { return entry }
                if let found = find(in: entry.children) { return found }
            }
            return nil
        }
        if let found = find(in: windowEntries), !found.enabled { return "action disabled: \(name)" }
        DispatchQueue.main.async { [weak self] in
            MainQueue.modal { MainActor.assumeIsolated { self?.windowCommand(command) } }
        }
        return nil
    }

    func holdCompanionFollow(_ host: String) { NativeCompanionFollower.shared.hold(host) }

    func releaseCompanionFollow(_ host: String) { NativeCompanionFollower.shared.release(host) }

    var zmxContext: NativeZmx.Context {
        var context = NativeZmx.Context(store: localStore, client: zmxClient, decision: zmx.decision, configured: settings.general.restoreMode,
                          setConfigured: { mode in
                              guard NativeApp.recoverSettings() else { return false }
                              NativeApp.settings.general.restoreMode = mode
                              do {
                                  try NativeApp.settings.save(to: NativeApp.settingsURL)
                                  return true
                              } catch {
                                  log(.error, "native shell: saving \(NativeApp.settingsURL.path) failed: \(error)")
                                  return false
                              }
                          },
                          resetLive: { [unowned self] in resetLiveFromControl() }, liveReset: NativeApp.liveResetReadback,
                          outdatedBefore: NativeApp.outdatedBefore, capture: { [unowned self] in captureForegroundCommands() })
        context.walk = { NativeApp.zmxClaims }
        context.windows = { NativeApp.remoteWindowProjections }
        return context
    }

    var localSessions: [NativeControl.Local] {
        locals.map {
            var local = NativeControl.Local(id: $0.id, name: $0.name, commandLine: $0.commandLine, exited: $0.exited, attention: $0.attention,
                                            unseen: $0.unseen, cwd: $0.directory ?? "", title: $0.programTitle)
            local.backedByZmx = $0.allPanesBackedByZmx
            local.indicator = $0.indicator
            local.statusChangedAt = $0.stored.statusChangedAt
            local.activePanes = $0.activePanes
            local.context = $0.context
            local.info = $0.info
            local.foreground = foregroundSamples[$0.id]?.main
            local.splitForeground = foregroundSamples[$0.id]?.split
            local.splitRealized = $0.splitTerminal != nil
            return local
        }
    }

    /// clearStatus is Session ▸ Clear Status and a row's Clear Status: `agtermctl session status idle` by hand, as on a Mac.
    private func clearStatus(_ id: Foundation.UUID?) {
        guard let id, let store = hudStore(id) else { return }
        store.clearStatus(id)
        setNeedsRebuild()
    }

    func setStatus(_ id: Foundation.UUID, _ update: ControlSessionStatusUpdate) -> Bool {
        guard let store = hudStore(id), let session = store.session(withID: id) else { return false }
        let wasBlocked = session.agentIndicator.status == .blocked
        let indicator = AgentIndicator(status: update.status, blink: update.blink ?? false, autoReset: update.autoReset ?? false,
                                       color: update.color, shape: update.shape, statusPane: update.pane)
        guard store.applyControlStatus(indicator, forSession: id, ifIdle: update.ifIdle) != .skipped else { return false }
        if store.snoozeHoldsDelivery(session) {
            log("status: session \(id) is snoozed; no sound")
        } else if let sound = StatusSound.played(update, wasBlocked: wasBlocked, blockedDefault: settings.blockedStatusSound) {
            StatusSoundPlayer.shared.play(sound, source: "session.status")
        }
        setNeedsRebuild()
        return true
    }

    func setContext(_ id: Foundation.UUID, _ context: String?) {
        _ = hudStore(id)?.setContext(context, forSession: id)
        setNeedsRebuild()
    }

    var progressBarsOn: Bool { TerminalAppearance.config.progressStyle }

    func setInfo(_ id: Foundation.UUID, _ info: SessionInfo?) {
        _ = hudStore(id)?.setInfo(info, forSession: id)
        setNeedsRebuild()
        let revision = (infoRevisions[id] ?? 0) + 1
        infoRevisions[id] = revision
        if let seconds = info?.hideAfter, seconds > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                MainActor.assumeIsolated { self?.expireInfo(id, revision) }
            }
        }
    }

    fileprivate func statusVisited(_ id: Foundation.UUID) {
        guard let store = hudStore(id), store.session(withID: id)?.agentIndicator.autoReset == true else { return }
        store.clearStatus(id, reason: .select)
        setNeedsRebuild()
    }

    /// expireInfo takes down a `--hide-after` info line, unless a later write replaced it.
    private func expireInfo(_ id: Foundation.UUID, _ revision: Int) {
        guard infoRevisions[id] == revision else { return }
        _ = hudStore(id)?.setInfo(nil, forSession: id)
        setNeedsRebuild()
    }

    func markSeen(_ id: Foundation.UUID) {
        if let index = locals.firstIndex(where: { $0.id == id }), locals[index].attention || locals[index].unseen > 0 {
            locals[index].attention = false
            localStore.clearUnseen(id)
            setNeedsRebuild()
        } else if serverUnseen.removeValue(forKey: id) != nil {
            setNeedsRebuild()
        }
    }

    var selectedSession: Foundation.UUID? { selected }

    var serverWorkspaces: [ControlWorkspaceNode] {
        servers.filter { $0.remote.connected }.flatMap { $0.remote.store.controlTree(paneForeground: { _ in nil }).workspaces }
    }

    var hostlessSessionIDs: [Foundation.UUID] {
        servers.filter { !$0.remote.connected }.flatMap { $0.remote.store.workspaces.flatMap(\.sessions).map(\.id) }
    }

    func isServerSession(_ id: Foundation.UUID) -> Bool { serverSession(id) != nil }

    func isConnectedServerSession(_ id: Foundation.UUID) -> Bool { serverConnected(id) }

    func serverPageOverlay(for id: Foundation.UUID) -> (page: HtmlOverlay, hidden: Bool)? {
        guard let slot = serverPageOverlays[id] else { return nil }
        return (slot.page, slot.hidden)
    }

    func serverOverlayState(for id: Foundation.UUID) -> (overlay: NativeOverlay?, exitCode: Int?)? {
        guard serverSession(id) != nil else { return nil }
        if let page = serverPageOverlays[id] {
            var overlay = NativeOverlay(sizePercent: page.sizePercent, wait: false)
            overlay.hidden = page.hidden
            return (overlay, nil)
        }
        if let slot = serverOverlays[id] { return (slot.state, slot.exitCode) }
        guard let session = server(of: id)?.remote.session(id), session.overlayActive else { return (nil, nil) }
        var overlay = NativeOverlay(sizePercent: session.overlaySizePercent, wait: session.overlayWait)
        overlay.hidden = session.overlayHidden
        return (overlay, session.overlayExitCode)
    }

    var newSession: NativeStructure.NewSession? {
        let fallback = profiles.indices.contains(defaultProfile) ? profiles[defaultProfile] : nil
        return NativeStructure.NewSession(cwd: newSessionDirectory, profiles: profiles, defaultProfile: fallback) { [weak self] workspace, selected in
            self?.newSessionIndex(workspace, selected)
        }
    }

    /// remoteStore is a started server's tree, connected or not: as on a Mac, its catalog actions refuse while it is not.
    func remoteStore(_ window: Foundation.UUID) -> AppStore? {
        servers.first { NativeControl.remoteWindowID($0.name) == window }?.remote.store
    }

    func remoteMirror(_ window: Foundation.UUID) -> RemoteCatalogMirror? {
        servers.first { NativeControl.remoteWindowID($0.name) == window }?.remote.mirror
    }

    func structureChanged(_ store: AppStore, selectionMoved: Bool) {
        guard store === localStore else {
            rebuild()
            if selectionMoved, let id = store.selectedSessionID, id != selected {
                select(id)
            } else if selectionMoved, store.selectedSessionID == nil, let id = selected, store.session(withID: id) != nil {
                catalogChanged()
                // with no session left to show, the idle terminal and its notice take the running one's place
                if selected == nil, running == id {
                    running = nil
                    rebuild()
                    placeSessions()
                }
                titleChanged()
            }
            return
        }
        localsChanged(selectionMoved: selectionMoved)
    }

    func performRemote(_ operation: RemoteOperation, window: Foundation.UUID, select: Bool) async -> ControlResponse {
        guard let server = servers.first(where: { NativeControl.remoteWindowID($0.name) == window }) else {
            return ControlResponse(ok: false, error: "remote window is not connected")
        }
        let response = await server.remote.perform(operation)
        log(.outcome(response.ok), "native shell: \(operation) on \(server.label): \(response.ok ? "ok" : response.error ?? "failed")")
        if select, response.ok, let created = response.result?.id.flatMap(Foundation.UUID.init(uuidString:)) {
            pendingCreatedSession = (server.group, created, false)
            selectCreatedSession()
        }
        return response
    }

    var navigationOrder: [Foundation.UUID] { tagged }

    var shownSessionIDs: Set<Foundation.UUID> { SessionSidebar.shownSessionIDs((ownSource?.roots ?? []).map(\.item)) }

    /// closeSession closes a local session as `session.close` does on a Mac: a hard close unless `undoable` and Settings ▸
    /// General allows undo, answering every id it closed and the entries `recent.open` and `session.undo` take.
    func closeSession(_ id: Foundation.UUID, undoable: Bool) async -> ControlResponse {
        if let index = locals.firstIndex(where: { $0.id == id }) {
            if let overlay = locals[index].overlay, !overlay.state.hidden {
                removeOverlay(id, frame: overlay.frame)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
            let closing = localStore.closingGroup([id])
            let group = closing.count > 1 ? closing.count : nil
            if undoable, settings.general.undoClose {
                guard localStore.softCloseSession(id) else { return ControlResponse(ok: false, error: "could not close session") }
                softClosed(true)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, affected: group, undoable: true,
                                                                       closed: closing.map(\.uuidString),
                                                                       recentID: localStore.pendingRecentID(ofClosedSession: id)?.uuidString,
                                                                       undoID: localStore.pendingCloseID(ofSession: id)?.uuidString))
            }
            let recent = localStore.closeSession(id)
            localsChanged(selectionMoved: false)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, affected: group, undoable: undoable ? false : nil,
                                                                   closed: closing.filter { localStore.session(withID: $0) == nil }.map(\.uuidString),
                                                                   recentID: recent?.uuidString))
        }
        return await perform(.closeSession(id, undoable: true), on: id)
    }

    func closeSessions(_ ids: [Foundation.UUID], undoable: Bool) async -> ControlResponse {
        let local = ids.filter { id in locals.contains { $0.id == id } }
        var closed: [String] = []
        var undoID: Foundation.UUID?
        var failures: [String] = []
        if !local.isEmpty {
            // a batch soft-closes whenever Settings allows undo, under one grouped record, as macOS `closeSessions` does
            let closing = localStore.closingGroup(local)
            let soft = settings.general.undoClose
            let ended: [Foundation.UUID]
            if soft {
                ended = localStore.softCloseSessions(local) ? closing : []
                if !ended.isEmpty { softClosed(true) }
            } else {
                for id in localStore.closeRoots(local) where localStore.session(withID: id) != nil { localStore.closeSession(id) }
                localsChanged(selectionMoved: false)
                ended = closing.filter { localStore.session(withID: $0) == nil }
            }
            closed += ended.map(\.uuidString)
            if soft { undoID = ended.first.flatMap(localStore.pendingCloseID(ofSession:)) }
        }
        for id in ids where !local.contains(id) {
            let response = await perform(.closeSession(id, undoable: true), on: id)
            if response.ok { closed += response.result?.closed ?? [id.uuidString] } else { failures.append(response.error ?? "close failed") }
        }
        return ControlResponse(ok: failures.isEmpty,
                               result: ControlResult(affected: closed.count, undoable: undoable ? undoID != nil : nil, closed: closed,
                                                     undoID: undoable ? undoID?.uuidString : nil),
                               error: failures.isEmpty ? nil : failures.joined(separator: "; "))
    }

    func renameSession(_ id: Foundation.UUID, to name: String) async -> ControlResponse {
        if localStore.session(withID: id)?.remotePresentation != nil {
            if let reason = await renameAttached(id, to: name) { return ControlResponse(ok: false, error: reason) }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
        if let index = locals.firstIndex(where: { $0.id == id }) {
            locals[index].customName = SessionNaming.customName(name)
            localStore.renameSession(id, to: name)
            rebuild()
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
        return await perform(.renameSession(id, name: name), on: id)
    }

    func restartSession(_ id: Foundation.UUID, pane: ZmxPaneRole, command: String?) async -> ControlResponse {
        if let index = locals.firstIndex(where: { $0.id == id }) { return await restartLocalPane(index, pane: pane, command: command) }
        let reply = await perform(.restart(id, pane: pane, command: command), on: id)
        // a catalog row's pane carries the server's own pane id, so the receipt names it as here
        if reply.ok, let pane = reply.result?.restart.flatMap({ UUID(uuidString: $0.paneID) }) { leadRestartedPane(pane, session: id) }
        return reply
    }

    /// restartLocalPane is `session.restart` on a local pane: the new shell runs `command`, or the program the pane
    /// runs now, with the checks macOS `restartSessionPane` makes before anything is ended. An ended primary pane
    /// without a command starts its program again, as Session ▸ Restart does.
    private func restartLocalPane(_ index: Int, pane: ZmxPaneRole, command: String?) async -> ControlResponse {
        let session = locals[index], stored = session.stored
        func refused(_ reason: String) -> ControlResponse { ControlResponse(ok: false, error: "\(reason); nothing was started") }
        let right = pane == .right
        guard let terminal = right ? session.splitTerminal : session.terminal,
              let identity = right ? stored.splitPaneIdentity : stored.paneIdentity else { return refused("the session has no \(pane.rawValue) pane") }
        guard stored.remoteHost == nil else { return refused("an attached pane restarts on its origin") }
        let daemon = terminal.backedByZmx ? ZmxSupport.localDaemonName(for: identity) : nil
        let ended = !right && session.exited
        let oldPid: UInt32? = ended ? nil : daemon.flatMap(zmxLeader) ?? terminal.shellProcessID
        let run: PaneRun?
        var replayed: [String]?
        if let command {
            run = .line(command)
        } else if ended {
            run = nil
        } else {
            guard let shell = oldPid else { return refused("the pane's shell is not running") }
            guard let argv = ForegroundCommand.command(shell: shell, in: ForegroundCommand.snapshot()).flatMap(WindowsRestore.capture) else {
                return refused("the pane's shell runs no program to replay")
            }
            guard WindowsRestore.shouldRestore(argv, denylist: Self.restoreDenylist) else {
                return refused("\(WindowsRestore.name(argv[0])) is in restore-denylist.conf")
            }
            run = .replay(argv)
            replayed = argv
        }
        // a shell that cannot take a line would silently start plain
        if let run, ShellIntegration.commandLine(session.commandLine, run: run) == ShellIntegration.commandLine(session.commandLine) {
            return refused("this session's shell cannot run a line; only PowerShell, Git Bash and cmd can")
        }
        // a running daemon would take the attach back to the same program
        if let daemon, !ended {
            switch zmxClient.killConfirmed(name: daemon) {
            case .killed: break
            case .staleSocket: return refused("\(daemon) did not confirm the kill")
            case .failed(let reason): return refused("could not end the pane's shell: \(reason)")
            }
        }
        if right {
            startPane(terminal, commandLine: session.commandLine, directory: existingFolder(stored.splitCwd ?? session.directory),
                      environment: sessionEnvironment(session.id, pane: .right), paneIdentity: stored.splitPaneIdentity, run: run)
        } else {
            locals[index].exited = false
            launch(locals[index], run: run)
        }
        rebuild()
        var newPid = terminal.shellProcessID
        if let daemon {
            // the new daemon's shell, bounded as macOS waits for the new leader: 5 s by the clock, since a sleep under a
            // question can take far longer than asked (#588)
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while clock.now < deadline, newPid == nil || newPid == oldPid {
                try? await Task.sleep(nanoseconds: 100_000_000)
                newPid = zmxLeader(daemon)
            }
        }
        let receipt = newPid.map { ControlRestartReceipt(paneID: identity.uuidString, oldPid: oldPid.map { Int32(bitPattern: $0) },
                                                          newPid: Int32(bitPattern: $0), replayedArgv: replayed) }
        return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString, pane: pane.rawValue, restart: receipt))
    }

    /// zmxLeader is a local daemon's shell, nil while `zmx list` does not show one.
    private func zmxLeader(_ daemon: String) -> UInt32? {
        zmxClient.listSessions()?.first { $0.name == daemon }?.leaderPID.map { UInt32(bitPattern: $0) }
    }

    func wakeForOpen(_ id: Foundation.UUID) {
        _ = dashboardStores.first { $0.session(withID: id) != nil }?.wakeForOpen(id)
    }

    /// followSession selects `id` unless a snooze hides it or its parent, as a Mac's `AppStore.followSession` does.
    func followSession(_ id: Foundation.UUID) {
        guard let store = dashboardStores.first(where: { $0.session(withID: id) != nil }), let session = store.session(withID: id),
              !store.snoozeHiddenIDs().contains(id), !store.hasSnoozedParent(session) else { return }
        select(id, records: false)
    }

    func selectSession(_ id: Foundation.UUID, reveals: Bool) {
        // --no-reveal: pushOwnSidebar keeps the sidebar's scroll where it is for this selection; selecting the session
        // already in view changes nothing, so the flag is not left waiting for a later selection of it
        ownNoReveal = reveals || id == selected ? nil : id
        if !reveals, id != selected { revealHeld = id }
        // a revealing select of the session already selected under --no-reveal opens its groups now
        let reopen = reveals && id == selected && revealHeld == id
        if reveals { revealHeld = nil }
        select(id, records: false)
        if reopen { revealSelection(changed: true) }
    }

    /// terminal is the terminal showing `id`'s pane: a local session's own, or the server session's, in view or not.
    private func terminal(of id: Foundation.UUID, pane: NativePane?) -> NativeTerminal? {
        if let session = locals.first(where: { $0.id == id }) { return pane.map { session.pane($0) } ?? session.onScreen }
        if let pane { return serverPane(pane, of: id) }
        return serverOnScreen(of: id)
    }

    /// type defaults to the primary pane, as the control contract and agterm-linux do; only `session text` reads the pane in view.
    func type(_ text: String, into id: Foundation.UUID, pane: NativePane?) -> Bool { terminal(of: id, pane: pane ?? .primary)?.type(text) ?? false }

    func inputRefusal(of id: Foundation.UUID, pane: NativePane?) -> String? {
        terminal(of: id, pane: pane ?? .primary).flatMap(disconnectedRefusal)
    }

    func screen(of id: Foundation.UUID, pane: NativePane?) -> (lines: [String], rows: Int)? { terminal(of: id, pane: pane)?.screen }

    func selection(of id: Foundation.UUID) -> String? {
        guard let main = terminal(of: id, pane: .primary), main.realized else { return nil }
        return main.selection ?? ""
    }

    func selectAll(_ id: Foundation.UUID) -> Bool { terminal(of: id, pane: .primary)?.selectAll() ?? false }

    func paste(into id: Foundation.UUID, pane: NativePane?) async -> NativeControl.PasteOutcome {
        guard let outcome = terminal(of: id, pane: pane ?? .primary)?.pasteClipboard() else { return .noPane }
        return await outcome.reason.map(NativeControl.PasteOutcome.refused) ?? .pasted
    }

    func pasteText(_ text: String, into id: Foundation.UUID, pane: NativePane?) -> Bool {
        terminal(of: id, pane: pane ?? .primary)?.pasteText(text) ?? false
    }

    /// search sets the find bar's query, whose change notification runs the search, only when it differs: an unchanged
    /// query keeps its match, as on a Mac.
    func search(_ id: Foundation.UUID, text: String?, step: NativeControl.SearchStep?) -> NativeControl.SearchState? {
        let shown = visibleTerminal
        guard shown.realized else { return nil }
        showFindBar()
        if let text, text != findText {
            SetWindowTextW(findBar, Array(text.utf16) + [0])
            if text.isEmpty { shown.clearSearch() }
        }
        if let step { search(backward: step == .older, restart: false) }
        return shown.searchState(findText)
    }

    func closeSearch() { closeFindBar() }

    func cursorColumn(_ target: TerminalZoomTarget) -> Int? {
        guard case let .session(id, surface) = target else { return nil }
        return zoomTerminal(id, surface)?.cursorColumn
    }

    var quickCursorColumn: Int? { quick?.terminal?.cursorColumn }

    func setQuick(shown: Bool) {
        if shown { showQuick(pinned: true) } else { quick?.hide() }
    }

    func typeQuick(_ text: String) -> Bool { quick?.terminal?.type(text) ?? false }

    var quickScreen: (lines: [String], rows: Int)? { quick?.terminal?.screen }

    func notify(_ id: Foundation.UUID, title: String, body: String) -> String? {
        deliver(id, title: title, body: body, source: .control)
    }

    var fontPoints: Float { terminalPoints }

    var keymap: ControlKeymap { Keys.keymap.control }

    var appearance: Appearance { settings.appearance }

    var themeCatalog: ThemeCatalog { TerminalAppearance.themes.catalog }

    var systemIsDark: Bool { TerminalAppearance.isDark }

    func setAppearance(_ appearance: Appearance) {
        settings.appearance = appearance
        saveSettings()
        applyAppearance(.init(appearance: appearance, points: shown.points, notifications: settings.notifications, general: settings.general))
    }

    func reloadKeymap() -> Int { Keys.reload(owner: window, quiet: true) }

    func customCommand(named name: String) -> CustomCommand? { Keys.keymap.command(named: name) }

    func startCustomCommand(_ command: CustomCommand, session id: Foundation.UUID, pane: NativePane?) -> String? {
        runCustomCommand(command, session: id, pane: pane)
    }

    func reloadGhosttyConfig() -> Int { reloadConfig(quiet: true) }

    var linkOpenMode: LinkOpenMode { settings.general.effectiveLinkOpenMode }

    var pageZoom: Double { PageOverlayFrame.zoom }

    func setLinkOpenMode(_ mode: LinkOpenMode) {
        settings.general.linkOpenMode = mode == .browser ? nil : mode.rawValue
        saveSettings()
    }

    var webPagesShared: Bool { settings.general.webPagesShared ?? false }

    func setWebPagesShared(_ shared: Bool) {
        settings.general.webPagesShared = shared ? true : nil
        saveSettings()
    }

    /// clearBrowser empties the saved profile persistent pages share, refusing while one is open, as a Mac's
    /// clearPersistentStore. A profile no page ever created has nothing to remove.
    func clearBrowser() async -> String? {
        if browserClearing { return BrowserClearError.clearing }
        let open = PageOverlayFrame.savedStorePages
        if open > 0 { return BrowserClearError.pagesOpen(open) }
        let folder = stateDirectory.appendingPathComponent("WebView2")
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        browserClearing = true
        defer { browserClearing = false }
        var wide = Array(folder.path.utf16)
        wide.append(0)
        let result: Int32 = await withCheckedContinuation { continuation in
            let context = Unmanaged.passRetained(BrowserClearWaiter(continuation)).toOpaque()
            wide.withUnsafeBufferPointer { path in
                nt_browser_clear(path.baseAddress, { context, result in
                    Unmanaged<BrowserClearWaiter>.fromOpaque(context!).takeRetainedValue().continuation.resume(returning: result)
                }, context)
            }
        }
        log(.outcome(result >= 0), "native shell: browser.clear on \(folder.path), result \(String(UInt32(bitPattern: result), radix: 16))")
        return result == 0 ? nil : "WebView2 could not clear the saved data (0x\(String(UInt32(bitPattern: result), radix: 16)))"
    }

    private final class BrowserClearWaiter {
        let continuation: CheckedContinuation<Int32, Never>
        init(_ continuation: CheckedContinuation<Int32, Never>) { self.continuation = continuation }
    }

    var serverUpdates: ServerUpdatePolicy { settings.general.serverUpdatePolicy }

    func setServerUpdates(_ policy: ServerUpdatePolicy) {
        settings.general.serverUpdates = policy == .ask ? nil : policy
        saveSettings()
    }

    var updateStatus: ControlUpdateStatus? { NativeUpdates.shared.status }
    func checkForUpdates() async -> ControlResponse { await NativeUpdates.shared.checkFromControl() }
    var sidebarDensity: SidebarDensity { settings.interface.density }
    var dialogStyle: DialogStyle { settings.interface.dialog }

    /// setDialogStyle is Settings ▸ Interface ▸ Dialog style; a dialog already up keeps the style it was shown in.
    func setDialogStyle(_ style: DialogStyle) {
        settings.interface.dialog = style
        saveSettings()
    }

    var appIcon: AppIconColor { settings.interface.icon(installed: NativeApp.installedIcon) }

    var language: String? { settings.general.language }

    /// setLanguage is Settings ▸ Language: windows opened from now on show it, and this window's drawn texts follow.
    func setLanguage(_ tag: String?) {
        guard tag != settings.general.language else { return }
        settings.general.language = tag
        saveSettings()
        useLocale(tag)
        settingsApplied()
        NativeApp.settingsChanged(from: self)
    }

    var localeManifest: LocaleManifest { L10n.manifest }

    var activeLocale: String { L10n.current.tag }

    /// setAppIcon is Settings ▸ Interface ▸ App icon; every window shows it at once, while shortcuts keep the installer's.
    func setAppIcon(_ color: AppIconColor) {
        settings.interface.setIcon(color, installed: NativeApp.installedIcon)
        saveSettings()
        nt_set_app_icon(color.group)
    }

    /// setSidebarDensity is the Settings picker's choice for every window, as macOS's `sidebar.density` is app-wide.
    func setSidebarDensity(_ density: SidebarDensity) {
        settings.interface.density = density
        saveSettings()
        NativeApp.shells.forEach { $0.applySidebarDensity() }
    }

    func setFontPoints(_ points: Float) { setFontSize(points) }

    /// remoteServers are a server window's own server, and in a local window every remote, started in its window or not.
    var remoteServers: [NativeControl.RemoteServer] {
        (serverName.map { [$0] } ?? NativeApp.serverKeys).map { name in
            let started = startedServer(name)
            let origin = NativeControl.serverParts(name).origin != nil
            return NativeControl.RemoteServer(name: name, started: started != nil, state: started?.state,
                                              label: origin ? NativeApp.serverLabel(name) : nil,
                                              forward: RemoteForwards.readback(NativeControl.serverParts(name).name),
                                              paused: started?.remote.logins.paused == true)
        }
    }

    var remoteNames: [String] { NativeApp.remoteNames }

    func startRemoteServer(_ name: String, timeout: Double?) -> String? {
        NativeApp.openServerWindow(name, asking: false, timeout: timeout)
    }

    func settledServerWindow(_ key: String) -> String? {
        let bindings = NativeApp.catalogBindings
        if let other = bindings.settled(key, connecting: true) { return other }
        // a window that closed, or never had a connection to wait for, has nothing more to settle
        guard let server = NativeApp.serverShell(key)?.server(key) else { return key }
        let state = server.remote.store.catalogState
        return bindings.settled(key, connecting: state == nil || state == .connecting)
    }

    func startOriginWindow(_ key: String, originName: String) -> String? {
        NativeApp.nameOrigin(key, originName)
        return NativeApp.openServerWindow(key, asking: false)
    }

    func remoteOrigin(_ name: String, requested: String?, timeout: Double?) async -> Result<ControlWindowNode?, NativeControl.Refusal> {
        await NativeApp.remoteOrigin(name, requested: requested, timeout: timeout)
    }

    /// serverState is a server window's catalog stream.
    var serverState: RemoteCatalogMirror.State? { servers.first?.state }
    var serverLoginsPaused: Bool { servers.first?.remote.logins.paused == true }
    var serverStore: AppStore? { servers.first?.remote.store }
    var serverRemote: RemoteWindow? { servers.first?.remote }

    /// holds is whether `target` resolves to one of this window's sessions or workspaces.
    func holds(_ target: String) -> Bool {
        let stores = [localStore] + servers.map(\.remote.store)
        let ids = stores.flatMap { store in store.workspaces.map(\.id) + store.workspaces.flatMap(\.sessions).map(\.id) }
        if case .resolved = ControlResolve.resolve(target, candidates: ids, active: nil) { return true }
        return false
    }

    func newRemoteSession(_ name: String, _ create: RemoteSessionCreate) async -> ControlResponse {
        guard let server = server(name), server.remote.connected else { return ControlResponse(ok: false, error: "no connection to \(name)") }
        guard create.originWindow == nil else { return ControlResponse(ok: false, error: "an agterm-server has no window to name") }
        let store = server.remote.store
        // with no name the session lands where the server's sidebar is, as a Mac's lands in its current workspace
        let current = store.currentWorkspaceID.flatMap { id in store.workspaces.first { $0.id == id && !$0.isRoot } }
        let arguments = create.arguments(origin: .server, workspaceName: create.workspaceName ?? current?.name)
        let host = server.remote.host
        let reply = await Task.detached { () -> Result<ControlResponse, Error> in
            Result {
                let ran = try host.run(RemoteSession.controlCommand(host: host.name, arguments: arguments))
                guard let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(ran.stdout.utf8)) else {
                    throw RemoteHost.Failure.command("agtermctl session new", ran.status, ran.stderr)
                }
                return response
            }
        }.value
        switch reply {
        case .failure(let error):
            return ControlResponse(ok: false, error: "\(name): \(error)")
        case .success(let response):
            // --no-select leaves the row where it lands without taking the selection (umputun/agterm#1231)
            if response.ok, create.select, let created = response.result?.id.flatMap(Foundation.UUID.init(uuidString:)) {
                pendingCreatedSession = (server.group, created, false)
                selectCreatedSession()
            }
            return response
        }
    }

    func openOverlay(_ id: Foundation.UUID, _ open: NativeOverlay.Open) {
        if serverSession(id) != nil {
            openServerCtlOverlay(id, open)
            return
        }
        guard let index = locals.firstIndex(where: { $0.id == id }),
              localStore.openOverlay(id, command: open.command, cwd: open.cwd, wait: open.wait, sizePercent: open.sizePercent) else { return }
        if selected != id { select(id) }
        let frame = OverlayFrame(parent: window, points: terminalPoints, dpi: dpi)
        let terminal = frame.terminal
        terminal.onWindowCommand = { [unowned self] in windowCommand($0) }
        terminal.onWindowSteps = { [unowned self] in windowSteps($0, $1) }
        wirePaste(terminal)
        terminal.onFontSize = { [unowned self] in setFontSize($0) }
        // weak: the frame owns the terminal that holds these
        terminal.onExit = { [unowned self, weak frame] code in
            if let frame { overlayExited(id, frame: frame, code: code) }
        }
        if open.wait {
            terminal.onCloseKey = { [unowned self, weak frame] in
                if let frame { removeOverlay(id, frame: frame) }
            }
        }
        terminal.onProgress = { [unowned self, weak terminal] in if let terminal { localProgress(id, terminal, $0) } }
        terminal.background = open.background
        locals[index].overlayFrame = frame
        locals[index].stored.overlaySurface = terminal
        // placed first, so the program starts at the panel's grid
        placeOverlays()
        let session = locals[index]
        let launch = NativeOverlay.launch(open.command, sessionCommandLine: session.commandLine, cwd: open.cwd, directory: session.directory)
        log("native shell: overlay over \(session.name) [\(id)]: \(launch.commandLine)")
        terminal.start(launch.commandLine, directory: launch.directory.flatMap { Self.isFolder($0) ? $0 : nil } ?? Self.home,
                       environment: sessionEnvironment(id, pane: nil))
        // as on a Mac, a new overlay over the selected session takes the keyboard, wherever focus was in the window
        if GetForegroundWindow() == window { focus() }
    }

    private func refreshPageOverlayState(at index: Int) {
        // a page that failed before it reached the web view keeps that failure over the frame's own load reports
        guard let slot = locals[index].pageOverlay, !slot.page.loadFailurePinned else { return }
        var page = slot.page
        let state = slot.frame.loadState()
        page.loadState = state
        page.loadError = slot.frame.loadError()
        if state == .loaded {
            let history = slot.frame.history
            page.current = HtmlPageLocation.pageInfo(page, shown: slot.frame.address(), title: slot.frame.documentTitle(),
                                                     canGoBack: history.back, canGoForward: history.forward)
        }
        locals[index].stored.htmlOverlay = page
    }

    private func refreshPageOverlayState(_ session: LocalSession) {
        guard let index = locals.firstIndex(where: { $0.id == session.id }) else { return }
        refreshPageOverlayState(at: index)
    }

    func openPageOverlay(_ id: Foundation.UUID, _ overlay: HtmlOverlay, sizePercent: Int?) {
        if serverSession(id) != nil {
            openServerPageOverlay(id, overlay, sizePercent: sizePercent)
            return
        }
        var page = overlay
        page.loadState = .loading
        guard let index = locals.firstIndex(where: { $0.id == id }),
              localStore.openHtmlOverlay(id, pane: nil, overlay: page, sizePercent: sizePercent) == nil else { return }
        if selected != id { select(id) }
        let frame = viewerPageFrame(id, page: page, store: localStore)
        locals[index].textPage = loadViewerPage(id, page: page, frame: frame, store: localStore)
        locals[index].pageFrame = frame
        placeOverlays()
        rebuild()
        focus()
        log("native shell: page overlay over \(locals[index].name) [\(id)]")
    }

    /// openServerPageOverlay shows a page this machine's caller opened over a server session from this machine's files,
    /// as a Mac shows one over a remote window's row; the server never sees it. The slot is the replica pages' one, with
    /// no `replicaOf`.
    /// showStoredPage draws the page the store already holds for page row `id`: one it created, restored or reopened.
    private func showStoredPage(_ id: Foundation.UUID) {
        if localStore.session(withID: id)?.remoteHost != nil { return showAttachedPage(id) }
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].pageFrame == nil,
              let page = locals[index].stored.htmlOverlay else { return }
        let frame = viewerPageFrame(id, page: page, store: localStore)
        locals[index].textPage = loadViewerPage(id, page: page, frame: frame, store: localStore)
        locals[index].pageFrame = frame
        placeOverlays()
    }

    private func openServerPageOverlay(_ id: Foundation.UUID, _ overlay: HtmlOverlay, sizePercent: Int?) {
        guard serverConnected(id), serverOverlays[id] == nil, serverPageOverlays[id] == nil, let server = server(of: id) else { return }
        var page = overlay
        page.loadState = .loading
        guard server.remote.store.openHtmlOverlay(id, pane: nil, overlay: page, sizePercent: sizePercent) == nil else { return }
        let frame = viewerPageFrame(id, page: page, store: server.remote.store)
        serverPageOverlays[id] = ServerPageOverlay(page: page, sizePercent: sizePercent, hidden: false, frame: frame, channel: nil,
                                                   offer: nil)
        serverPageOverlays[id]?.textPage = loadViewerPage(id, page: page, frame: frame, store: server.remote.store)
        placeOverlays()
        rebuild()
        if selected == id { focus() }
        log("native shell: page overlay over server session [\(id)]")
    }

    /// pageStartScript is a file page's bridge, with `--accept-files`' drop and paste handling for an accepting one, and
    /// `members`, page calls and events, beside `agterm.request`.
    static func pageStartScript(javascript: Bool, acceptsFiles: Bool, members: WindowsHtmlBridgeScripts.Members = .none) -> String {
        WindowsHtmlBridgeScripts.pageScript(javascript: javascript, members: members) + (acceptsFiles ? "\n" + WindowsPageFiles.script : "")
    }

    /// pageCalls answers page `pageID`'s calls and records its events in the session of `store` holding it now, as a
    /// Mac's `HtmlPageCalls` does for a local page (upstream #1483, #1493).
    private func pageCalls(_ pageID: Foundation.UUID, frame: PageOverlayFrame, store: AppStore) -> PageCalls {
        let instance = Foundation.UUID()
        return PageCalls(run: { [weak frame] script in
            Task { @MainActor in _ = await frame?.web?.execute(script) }
        }, shown: { [weak store] in
            guard let slot = store?.htmlOverlaySlot(pageID), let page = AppStore.htmlOverlay(in: slot) else { return nil }
            return (page.loadState, page.loadError)
        }, emit: { [weak store] event in
            guard let store, let slot = store.htmlOverlaySlot(pageID) else { return false }
            store.emitPageEvent(event, from: pageID, instance: instance, in: slot)
            return true
        })
    }

    /// pageMethods is what page `page` in this window offers now, once its document loaded.
    func pageMethods(_ page: Foundation.UUID) -> [String]? {
        pageFrame(of: page)?.calls?.offered
    }

    /// callPage runs a page call in whichever window holds the page, as a Mac's `ControlServer.callPage` does.
    func callPage(_ call: PageCall) async -> PageCallOutcome {
        for shell in NativeApp.shells {
            if let calls = shell.pageFrame(of: call.pageID)?.calls { return await calls.call(call) }
        }
        let stores = NativeApp.shells.filter { $0.serverName == nil }.map(\.localStore)
        for store in stores {
            guard let slot = store.htmlOverlaySlot(call.pageID), let page = AppStore.htmlOverlay(in: slot) else { continue }
            if page.supportsPageCallsAndEvents { return .failure(.notReady, OverlayCallError.waitingForView) }
        }
        if stores.contains(where: { $0.presentedPageSlot(call.pageID) != nil }) {
            return .failure(.noService, OverlayCallError.remote)
        }
        return .failure(.noService, OverlayCallError.noService)
    }

    /// pageFrame is the frame showing page `page` over a session of this window, a local one or one this PC opened over a
    /// server session from its own files.
    private func pageFrame(of page: Foundation.UUID) -> PageOverlayFrame? {
        if let local = locals.first(where: { $0.stored.htmlOverlay?.id == page }) { return local.pageFrame }
        return serverPageOverlays.values.first { $0.page.id == page }?.frame
    }

    /// pageFileDrop hands session `id`'s accepting page in `frame` its files' paths, copied to `origin` when its bridge
    /// runs there; a refusal shows over the row, or as a notice while the page holds the slot, as on a Mac.
    private func pageFileDrop(_ id: Foundation.UUID, frame: PageOverlayFrame, origin: String?, relayWindow: Foundation.UUID? = nil) -> PageFileDrop {
        PageFileDrop(origin: origin, relayWindow: relayWindow, owner: window, deliver: { [weak frame] script in
            Task { @MainActor in _ = await frame?.web?.execute(script) }
        }, refuse: { [weak self] reason in
            guard let self else { return }
            NativeRemoteAttachHud.paste(host: self, session: id) { [weak self] in self?.present(.notice($0)) }.fail(reason)
        })
    }

    func viewerPageFrame(_ id: Foundation.UUID, page: HtmlOverlay, store: AppStore) -> PageOverlayFrame {
        let frame = PageOverlayFrame(parent: window, dataFolder: stateDirectory.appendingPathComponent("WebView2"), page: page,
                                     sharedProfile: webPagesShared, tooltip: tooltip) { [weak self] in
            self?.closeOverlay(id)
        }
        frame.applyTheme(pageTheme(id, store: store))
        frame.onHide = { [weak self] in self?.setOverlayHidden(id, true) }
        frame.onNavigate = { [weak self] in self?.pageButton(id, $0) }
        let pageID = page.id
        frame.page.onEscape = { [weak self, weak store] in self?.pageEscape(store?.escapeAction(pageID), page: pageID, session: id) }
        frame.page.onReload = { [weak self] in self?.windowCommand(.reloadPage) }
        frame.web?.onFailureReload = { [weak self] in _ = self?.reloadPage(id, current: true) }
        frame.text?.onFailureReload = { [weak self] in _ = self?.reloadPage(id, current: true) }
        frame.page.onFind = { [weak self] in self?.windowCommand(.find) }
        frame.page.onChord = { [weak self] in self?.pageChord($0) }
        frame.web?.onCtrlTab = { [weak self] in self?.pageCtrlTab(reverse: $0) }
        frame.web?.lendCtrlTab(page.ctrlTab && page.javascript)
        return frame
    }

    /// pageChord runs Reopen Closed Item for its own chord pressed in a page outside its fields (`PageShortcutKeys`), as
    /// a Mac's menu chord does over a page (upstream ce6ef84e8); a page keeps every other chord.
    func pageChord(_ chord: Chord) {
        if Keys.keymap.isPrimary(chord, for: .undoClose) { windowCommand(.undoClose) }
    }

    /// pageEscape does what an Esc page `page` left unhandled does to it (`AppStore.escapeAction`); an open palette keeps
    /// the key, as a page that took the focus back under it must not close or hide.
    private func pageEscape(_ action: PageEscape?, page: Foundation.UUID, session: Foundation.UUID) {
        let palette = paletteMode != nil || pickPalette != nil
        log("native shell: unhandled Esc on page \(page) of session \(session), action: \(action?.rawValue ?? "none")\(palette ? ", palette open" : "")")
        guard !palette else { return }
        switch action {
        case .close: closeOverlay(session)
        case .hide: setOverlayHidden(session, true)
        case nil: break
        }
    }

    /// loadViewerPage loads a page from this machine's files into `frame`; a text page answers its controller.
    private func loadViewerPage(_ id: Foundation.UUID, page: HtmlOverlay, frame: PageOverlayFrame, store: AppStore) -> (any TextPageDriver)? {
        switch page.source {
        case .file(let path, let grant):
            let accepts = page.acceptFiles && page.javascript
            let calls = page.supportsPageCallsAndEvents ? pageCalls(page.id, frame: frame, store: store) : nil
            frame.calls = calls
            frame.web?.setStartScript(Self.pageStartScript(javascript: page.javascript, acceptsFiles: accepts,
                                                           members: calls == nil ? .none : .calls))
            if accepts { frame.web?.fileDrop = pageFileDrop(id, frame: frame, origin: nil) }
            frame.web?.onMessage = { [weak self, weak frame] json in
                guard let frame else { return }
                if let message = PageCallScripts.message(fromJSON: json) {
                    guard let script = frame.calls?.receive(message) else { return }
                    Task { @MainActor in _ = await frame.web?.execute(script) }
                    return
                }
                self?.localPageBridgeRequest(id, frame: frame, file: path, grant: grant, json: json)
            }
            loadPageSource(frame, page, store: store)
        case .text(let path, let line):
            if let native = frame.text {
                let text = NativeTextController(page: native, store: store, sessionID: id, pageID: page.id, path: path, line: line,
                                                channel: nil)
                text.onChange = { [weak self] in self?.placeOverlays() }
                text.onScreen = { [weak self] in self?.pageOnScreen(id) ?? false }
                text.load()
                return text
            }
            guard let web = frame.web else { return nil }
            let text = TextPageController(page: web, store: store, sessionID: id, pageID: page.id, path: path, line: line,
                                          assets: pageAssets, channel: nil)
            web.textPage = text
            text.onChange = { [weak self] in self?.placeOverlays() }
            text.onScreen = { [weak self] in self?.pageOnScreen(id) ?? false }
            text.load()
            return text
        case .markdown(let path):
            if let native = frame.text {
                let text = NativeMarkdownController(page: native, store: store, sessionID: id, pageID: page.id, path: path, channel: nil)
                text.onChange = { [weak self] in self?.placeOverlays() }
                text.openHeadings = { [weak self] in self?.openHeadings($0, current: $1, go: $2, done: $3) }
                text.load()
                return text
            }
            guard let web = frame.web else { return nil }
            let assets = pageAssets
            let text = TextPageController(page: web, store: store, sessionID: id, pageID: page.id, path: path, line: nil,
                                          assets: assets, channel: nil) {
                await Task.detached(priority: .userInitiated) {
                    FilePageContent.readMarkdown(path: path).flatMap {
                        FilePageContent.markdown($0, folder: URL(fileURLWithPath: path).deletingLastPathComponent().path, assets: assets)
                    }
                }.value
            }
            web.textPage = text
            text.onChange = { [weak self] in self?.placeOverlays() }
            text.load()
            return text
        default:
            loadPageSource(frame, page, store: store)
        }
        return nil
    }

    /// localPageFile reads what a local HTML file page asks for, when its grant admits it.
    nonisolated static func localPageFile(_ address: String, page: Foundation.UUID, source: HtmlSource) async -> (mime: String, data: Data)? {
        guard let requested = HtmlPageAddress.path(of: address, page: page),
              let file = HtmlPageAddress.localFile(WirePath.local(windows: requested), source: source),
              let data = FileManager.default.contents(atPath: file) else { return nil }
        return (NativeOrigin.pageMimeType(file), data)
    }

    /// loadPageSource loads a page's source from this machine's files into `frame`, again on a Reload of the source; a
    /// text page has its controller instead.
    func loadPageSource(_ frame: PageOverlayFrame, _ page: HtmlOverlay, store: AppStore) {
        switch page.source {
        case .file(let path, _):
            let source = page.source, pageID = page.id
            frame.web?.load(page: pageID, path: path, local: true, scripts: page.javascript) { address in await Self.localPageFile(address, page: pageID, source: source) }
        case .url(let address):
            // a site runs its own scripts only with --js, as on a Mac (#865); with them, --esc hears of an Esc they left
            // unhandled, as a viewer does, and without them WebView2 reads Esc itself
            let escapeKeys = page.escapeAction != nil && page.javascript
            frame.web?.configure(scripts: escapeKeys ? PageEscapeKeys.script : nil, pageScripts: page.javascript, blockNetwork: false)
            frame.web?.load(url: address)
        case .image(let path):
            frame.web?.configure(scripts: PageEscapeKeys.script, pageScripts: true, blockNetwork: false)
            frame.web?.load(file: path)
        case .document(let path):
            loadFilePage(frame, store: store, pageID: page.id) {
                FilePageContent.readDocument(path: path).flatMap { FilePageContent.document($0, path: path) }
            }
        case .pdf(let path):
            loadPdfPage(frame, store: store, pageID: page.id, path: path)
        case .text, .markdown, .replica, .files, .unreadable, .review: break
        }
    }

    /// loadPdfPage shows the file's checked bytes with page scripts off: WebView2's PDF viewer runs a PDF's own
    /// JavaScript unless they are (#405), where macOS's WebKit PDF view runs none.
    private func loadPdfPage(_ frame: PageOverlayFrame, store: AppStore, pageID: Foundation.UUID, path: String) {
        Task { @MainActor [weak self] in
            let read = await Task.detached(priority: .userInitiated) { PdfPage.read(path: path) }.value
            guard self != nil else { return }
            switch read {
            case .failure(let failure):
                store.failHtmlOverlay(pageID, error: failure.description)
                self?.placeOverlays()
            case .success(let data):
                do {
                    let file = try Self.writeTempPageData(data, path: path)
                    frame.web?.configure(scripts: nil, pageScripts: false, blockNetwork: true)
                    frame.web?.load(file: file)
                } catch {
                    store.failHtmlOverlay(pageID, error: PdfPage.Failure.unreadable(path).description)
                    self?.placeOverlays()
                }
            }
        }
    }

    /// localPageBridgeRequest runs a local file page's request through the control socket's own entry point, with what
    /// the page left out filled from where it sits (`HtmlBridge`), and settles the page's promise with the response.
    private func localPageBridgeRequest(_ sessionID: Foundation.UUID, frame: PageOverlayFrame, file: String, grant: String?,
                                        json: String) {
        guard let message = WindowsHtmlBridgeScripts.request(fromMessage: json) else { return }
        let page = HtmlBridgePage(window: windowID.uuidString, session: sessionID, pane: nil)
        Task { @MainActor in
            let script: String
            if !WindowsHtmlBridgeScripts.servesLocalFile(source: frame.address()?.absoluteString ?? "", file: file, grant: grant) {
                script = WindowsHtmlBridgeScripts.failureScript(id: message.id, error: "navigation left the page's files")
            } else {
                switch HtmlBridge.request(from: message.request, page: page) {
                case .failure(let refusal):
                    script = WindowsHtmlBridgeScripts.failureScript(id: message.id, error: refusal.message)
                case .success(let request):
                    script = WindowsHtmlBridgeScripts.replyScript(id: message.id, response: await NativeApp.handle(request))
                }
            }
            _ = await frame.web?.execute(script)
        }
    }

    /// loadFilePage builds a generated page off the main thread and shows it, or fails the page with the reason.
    private func loadFilePage(_ frame: PageOverlayFrame, store: AppStore, pageID: Foundation.UUID,
                              build: @escaping @Sendable () -> Result<FilePageContent, PageFailure>) {
        Task { @MainActor [weak self] in
            let built = await Task.detached(priority: .userInitiated) { build() }.value
            guard self != nil else { return }
            switch built {
            case .failure(let failure):
                store.failHtmlOverlay(pageID, error: failure.description)
                self?.placeOverlays()
            case .success(let content):
                frame.web?.configure(scripts: content.scripts, pageScripts: content.pageScripts, blockNetwork: content.blockNetwork)
                frame.web?.load(document: content.html)
            }
        }
    }

    /// coveringPage is the shown page over the session in view, which owns the keyboard as a Mac's covering page does.
    /// pageReloadTarget is the session whose page reload_page reloads: the selected one while its page covers it and no
    /// palette is open, as a Mac's ⌘R acts only on the page in front.
    var pageReloadTarget: Foundation.UUID? {
        guard coveringPage != nil, paletteMode == nil, pickPalette == nil else { return nil }
        return selected
    }

    /// coverTakesSearch is upstream's: a shown page over the selected session owns Ctrl+F, so the terminal behind it never
    /// opens its find bar; a text or markdown page opens its own Find, unless an ask holds the keys over it.
    private func coverTakesSearch() -> Bool {
        guard let frame = coveringPage, let selected else { return false }
        let store = localStore.session(withID: selected) != nil ? localStore : server(of: selected)?.remote.store
        if let page = store?.session(withID: selected)?.reloadablePage, [.text, .markdown].contains(page.source.kind) {
            frame.page.focusSearch()
        }
        return true
    }

    private var coveringPage: PageOverlayFrame? {
        guard dashboard == nil, let selected else { return nil }
        if let slot = serverPageOverlays[selected] { return slot.hidden ? nil : slot.frame }
        return locals.first { $0.id == selected }?.pageOverlay.flatMap { $0.hidden ? nil : $0.frame }
    }

    /// pageOnScreen is whether session `id`'s page is the one in view, which a log page follows only while it is.
    private func pageOnScreen(_ id: Foundation.UUID) -> Bool {
        guard selected == id, dashboard == nil else { return false }
        if let slot = serverPageOverlays[id] { return !slot.hidden }
        return locals.first { $0.id == id }.map { !$0.stored.overlayHidden } ?? false
    }

    private func removePageOverlay(_ id: Foundation.UUID, frame: PageOverlayFrame) {
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].pageFrame === frame else { return }
        let focused = frame.hasFocus || hasFocus(id)
        locals[index].textPage?.stop()
        locals[index].textPage = nil
        locals[index].pageFrame = nil
        localStore.closeOverlay(id)
        frame.destroy()
        placeOverlays()
        rebuild()
        if focused { focus() }
    }

    private func removeServerViewerPage(_ id: Foundation.UUID, frame: PageOverlayFrame) {
        guard let slot = serverPageOverlays[id], slot.frame === frame else { return }
        let focused = frame.hasFocus || hasFocus(id)
        serverPageOverlays.removeValue(forKey: id)
        server(of: id)?.remote.store.closeOverlay(id)
        release(slot)
        placeOverlays()
        rebuild()
        if focused { focus() }
    }

    private func openServerCtlOverlay(_ id: Foundation.UUID, _ open: NativeOverlay.Open) {
        guard serverConnected(id), serverOverlays[id] == nil, serverPageOverlays[id] == nil,
              let server = server(of: id), let session = server.remote.session(id) else { return }
        let launch = SessionSidebar.launch(for: session, hostLabel: server.label)
        guard case .command(let sessionCommand) = launch else { return }
        let started = NativeOverlay.launch(open.command, sessionCommandLine: sessionCommand, cwd: open.cwd, directory: session.effectiveCwd)
        server.remote.store.markViewerProgramOverlay(forSession: id, command: open.command, sizePercent: open.sizePercent, wait: open.wait)
        openServerReplicaOverlay(id, job: "ctl", command: started.commandLine, wait: open.wait, sizePercent: open.sizePercent, background: open.background)
        rebuild()
        log("native shell: ctl overlay over server session [\(id)]: \(started.commandLine)")
    }

    func textPageStore(_ id: Foundation.UUID) -> AppStore? {
        if serverPageOverlays[id] != nil { return server(of: id)?.remote.store }
        return locals.contains { $0.id == id } ? localStore : nil
    }

    private func textPage(of id: Foundation.UUID) -> (any TextPageDriver)? {
        serverPageOverlays[id]?.textPage ?? locals.first { $0.id == id }?.textPage
    }
    /// textSteps is the loaded text page a control step on page `id`'s session goes to.
    private func textSteps(of id: Foundation.UUID) -> (any TextPageSteps)? {
        (serverPageOverlays[id]?.frame ?? locals.first { $0.id == id }?.pageOverlay?.frame)?.page.textSteps
    }
    func textPageStep(_ id: Foundation.UUID, forward: Bool, changes: Bool) async -> TextPageStep? {
        guard let steps = textSteps(of: id) else { return nil }
        return changes ? await steps.stepChange(forward: forward) : await steps.step(forward: forward)
    }
    func textPageGo(_ id: Foundation.UUID, file: String) async -> TextPageStep? {
        await textSteps(of: id)?.goFile(file)
    }
    func textPageHideSearch(_ id: Foundation.UUID) {
        textSteps(of: id)?.hideSearch()
    }
    func textPageChanged(_ id: Foundation.UUID) {
        textPage(of: id)?.apply()
        if let slot = serverPageOverlays[id], slot.page.replicaOf != nil { reportReplicaPageState(sessionID: id, local: slot.page.id) }
        placeOverlays()
    }

    func closeOverlay(_ id: Foundation.UUID) {
        if let slot = serverOverlays[id] {
            removeServerOverlay(id, frame: slot.frame, notifyOrigin: serverOverlayOriginNotify(id))
            return
        }
        if let review = reviewBridge(id) {
            // a review page closes as its review ends, here or on its server, which asks first when it holds anything
            review.cancel()
            return
        }
        if let slot = serverPageOverlays[id] {
            if let origin = slot.page.replicaOf?.uuidString {
                server(of: id)?.remote.store.closeReplicaPage(origin, forSession: id)
            } else {
                removeServerViewerPage(id, frame: slot.frame)
            }
            return
        }
        if let page = locals.first(where: { $0.id == id })?.pageOverlay {
            // closing a page row's page is closing the row, through the session close and its undo, as a Mac's strip X does
            if local(id)?.stored.content == .page {
                closeLocal(id)
            } else {
                removePageOverlay(id, frame: page.frame)
            }
            return
        }
        guard let frame = locals.first(where: { $0.id == id })?.overlay?.frame else { return }
        removeOverlay(id, frame: frame)
    }

    func resizeOverlay(_ id: Foundation.UUID, sizePercent: Int?) {
        if var slot = serverOverlays[id] {
            slot.state.sizePercent = sizePercent
            serverOverlays[id] = slot
            server(of: id)?.remote.session(id)?.overlaySizePercent = sizePercent
            placeOverlays()
            rebuild()
            return
        }
        if var slot = serverPageOverlays[id] {
            slot.sizePercent = sizePercent
            serverPageOverlays[id] = slot
            if let origin = slot.page.replicaOf?.uuidString {
                server(of: id)?.remote.store.resizeReplicaPage(origin, forSession: id, sizePercent: sizePercent)
            } else {
                server(of: id)?.remote.store.resizeOverlay(id, sizePercent: sizePercent)
            }
            placeOverlays()
            rebuild()
            return
        }
        guard let session = local(id), session.overlay != nil || session.pageOverlay != nil else { return }
        localStore.resizeOverlay(id, sizePercent: sizePercent)
        placeOverlays()
        rebuild()
    }

    func setOverlayHidden(_ id: Foundation.UUID, _ hidden: Bool) {
        if var slot = serverOverlays[id] {
            let focused = hasFocus(id)
            slot.state.hidden = hidden
            serverOverlays[id] = slot
            server(of: id)?.remote.session(id)?.overlayHidden = hidden
            placeOverlays()
            if focused { focus() }
            rebuild()
            return
        }
        if var slot = serverPageOverlays[id] {
            let focused = hasFocus(id)
            if let origin = slot.page.replicaOf?.uuidString {
                server(of: id)?.remote.store.setReplicaPageHidden(origin, forSession: id, hidden: hidden)
            } else {
                server(of: id)?.remote.store.setOverlaysHidden(id, pane: nil, hidden: hidden)
            }
            slot.hidden = hidden
            serverPageOverlays[id] = slot
            placeOverlays()
            rebuild()
            if focused { focus() }
            return
        }
        guard let session = local(id), session.overlay != nil || session.pageOverlay != nil else { return }
        let focused = hasFocus(id)
        localStore.setOverlaysHidden(id, pane: nil, hidden: hidden)
        placeOverlays()
        rebuild()
        if focused { focus() }
    }

    func overlayScreen(of id: Foundation.UUID) -> (lines: [String], rows: Int)? {
        serverOverlays[id]?.terminal.screen ?? locals.first { $0.id == id }?.overlay?.terminal.screen
    }

    func overlaySelection(of id: Foundation.UUID) -> String? {
        serverOverlays[id]?.terminal.selection ?? locals.first { $0.id == id }?.overlay?.terminal.selection
    }
}

/// withWideStrings lends `strings`, each NUL-terminated, to `body` as one array of pointers, valid for the call only.
func withWideStrings<Result>(_ strings: [[UInt16]], _ body: (UnsafePointer<UnsafePointer<UInt16>?>) -> Result) -> Result {
    var pointers: [UnsafePointer<UInt16>?] = []
    func lend(_ index: Int) -> Result {
        guard index < strings.count else { return pointers.withUnsafeBufferPointer { body($0.baseAddress!) } }
        return strings[index].withUnsafeBufferPointer { buffer in
            pointers.append(buffer.baseAddress)
            return lend(index + 1)
        }
    }
    return lend(0)
}
