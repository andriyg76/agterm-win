import Foundation
import agtermCore

/// NativeControlHost is what a native window gives agtermctl: its local sessions, the agterm-server catalog's
/// workspaces, and the effects behind each command. Every session id is either a local session's or a server one's.
@MainActor
public protocol NativeControlHost: AnyObject {
    /// windowID is the window's library id, the one `--window` and its events name.
    var windowID: UUID { get }
    /// localStore is the local window's tree; localSessions are what runs in its sessions, by id.
    var localStore: AppStore { get }
    var localSessions: [NativeControl.Local] { get }
    /// refreshForeground brings the panes' foreground sample `localSessions` reports up to date before a `tree` read.
    func refreshForeground() async
    var selectedSession: UUID? { get }
    /// serverWorkspaces is the catalog's tree, empty while no server is connected.
    var serverWorkspaces: [ControlWorkspaceNode] { get }
    func isServerSession(_ id: UUID) -> Bool
    /// isConnectedServerSession is whether `id` names a catalog row on a connected agterm-server.
    func isConnectedServerSession(_ id: UUID) -> Bool
    /// serverOverlayState is the overlay on a catalog session, when `id` names one.
    func serverOverlayState(for id: UUID) -> (overlay: NativeOverlay?, exitCode: Int?)?
    /// serverPageOverlay is the page the shell draws over a catalog session, nil for a program overlay or none.
    func serverPageOverlay(for id: UUID) -> (page: HtmlOverlay, hidden: Bool)?
    /// events is the `events.read` history.
    var events: NativeEvents { get }
    /// hooks is the app's `hooks.conf` and the scheduler running it.
    var hooks: NativeHooks { get }
    /// agentHooks serves `agent.hook`, nil where nothing does.
    var agentHooks: AgentHookEngine? { get }
    /// newSession is what a local `session.new` starts without options.
    var newSession: NativeStructure.NewSession? { get }
    /// zmxContext is what `restore.mode` and the local `zmx` commands act on.
    var zmxContext: NativeZmx.Context { get }
    /// remoteStore is the mirror of the started server behind remote window `window`, connected or not.
    func remoteStore(_ window: UUID) -> AppStore?
    /// remoteMirror is the catalog mirror behind remote window `window`, which keeps what it detached.
    func remoteMirror(_ window: UUID) -> RemoteCatalogMirror?
    /// reconnectRemoteWindow lifts remote window `window`'s hold on new logins after an SSH agent refusal and connects
    /// what waits for one; nil once done, else why not.
    func reconnectRemoteWindow(_ window: UUID) -> String?
    /// reconnectSession launches row `id`'s stream to its origin now when it has no link; nil while it runs, else why not.
    func reconnectSession(_ id: UUID) -> String?
    /// runAction runs `command` as the command palette would, after the reply; nil once accepted, else why not.
    func runAction(_ command: NativeMenu.Command, named name: String) -> String?
    /// structureChanged follows a command that changed `store`: terminals start or end for the sessions that came or
    /// went, the sidebar is drawn again, and with `selectionMoved` the store's selection is shown.
    func structureChanged(_ store: AppStore, selectionMoved: Bool)
    /// performRemote sends `operation` to remote window `window`'s server, selecting a created row when `select`.
    func performRemote(_ operation: RemoteOperation, window: UUID, select: Bool) async -> ControlResponse
    /// navigationOrder is the session rows the sidebar shows, in order, which `session.go` steps through.
    var navigationOrder: [UUID] { get }
    /// shownSessionIDs is the session rows of `navigationOrder` the sidebar draws open, which the visible steps stop on.
    var shownSessionIDs: Set<UUID> { get }
    /// navigationHistory is the window's Back/Forward history over every session its sidebar shows, local or a server's.
    var navigationHistory: NavigationHistory { get set }
    /// agentStatus is a session's status glyph: a local session's own, a server row's from its catalog.
    func agentStatus(of id: UUID) -> AgentStatus?
    /// closeSession closes a session; `undoable` keeps a local one's terminals for the grace period when Settings ▸
    /// General allows undo, answering the `undoID` `session.undo` takes.
    func closeSession(_ id: UUID, undoable: Bool) async -> ControlResponse
    /// closeSessions closes `ids`, resolved and distinct, as one batch: local ones in one close, under one undo record
    /// while Settings allows undo (as macOS `closeSessions` does), a server's one by one.
    func closeSessions(_ ids: [UUID], undoable: Bool) async -> ControlResponse
    /// localRecent is the local window's Recent Closed list.
    var localRecent: LocalRecent { get }
    /// reopenAttached shows an attached row's closed session again from its origin, as a Mac's `reopenAttached` does.
    func reopenAttached(_ id: UUID) async -> ControlResponse
    /// attachedOriginSupports is whether attached row `id`'s origin takes frame `kind`, nil while its stream is not up.
    func attachedOriginSupports(_ id: UUID, kind: String) -> Bool?
    /// leadRestartedPane takes the lead of pane `identity` of row `id` with a fresh claiming attach, once its origin
    /// confirmed restarting it: the old attachment's role says nothing about the new shell. Only a pane the row lays out.
    func leadRestartedPane(_ identity: UUID, session id: UUID)
    /// holdCompanionFollow keeps `host`'s attached rows from following its new companions until the matching release.
    func holdCompanionFollow(_ host: String)
    func releaseCompanionFollow(_ host: String)
    func renameSession(_ id: UUID, to name: String) async -> ControlResponse
    /// restartSession replaces `pane`'s shell with one running `command`, or replaying the pane's foreground program when
    /// nil, as macOS `restartSessionPane` does; an ended local pane without a command starts its program again.
    func restartSession(_ id: UUID, pane: ZmxPaneRole, command: String?) async -> ControlResponse
    /// revealSession shows a local session's focused-pane folder in Explorer; false when it has no existing one here.
    func revealSession(_ id: UUID) -> Bool
    /// selectSession selects `id`; `reveals` false is `session select --no-reveal`, which leaves the sidebar where it is
    /// rather than scrolling the row into view (a folded workspace or parent stays folded either way here).
    func selectSession(_ id: UUID, reveals: Bool)
    /// followSession is a `--follow`'s select, which leaves a session a snooze hides where it is.
    func followSession(_ id: UUID)
    /// wakeForOpen ends the snooze an explicit open of `id` ends, in whichever store lists it.
    func wakeForOpen(_ id: UUID)
    /// type sends `text` to the session's program in `pane`, the one on screen when nil; false when that pane has no
    /// terminal running here.
    func type(_ text: String, into id: UUID, pane: NativePane?) -> Bool
    /// screen is the pane's lines, oldest first, and how many of the last ones are on screen; nil when the pane has no
    /// terminal here.
    func screen(of id: UUID, pane: NativePane?) -> (lines: [String], rows: Int)?
    /// selection is the main pane's selected text, empty without one; nil when that pane has no terminal here.
    func selection(of id: UUID) -> String?
    /// selectAll selects the main pane's whole buffer; false when it has no terminal here.
    func selectAll(_ id: UUID) -> Bool
    /// paste pastes the clipboard into `pane`, the main one when nil, as Ctrl+V does, waiting on a copy of its files or
    /// image to the host the pane's program runs on.
    func paste(into id: UUID, pane: NativePane?) async -> NativeControl.PasteOutcome
    /// pasteText pastes `text` as `session.paste.text` does, leaving the clipboard alone; false as `paste`.
    func pasteText(_ text: String, into id: UUID, pane: NativePane?) -> Bool
    /// search runs the find bar on selected session `id`: a non-nil `text` replaces the query and selects its newest
    /// match, `step` moves to the next older or newer one; nil when its terminal is not here.
    func search(_ id: UUID, text: String?, step: NativeControl.SearchStep?) -> NativeControl.SearchState?
    func closeSearch()
    /// cursorColumn is the zero-based cursor column of `target`'s terminal, nil when it has none here.
    func cursorColumn(_ target: TerminalZoomTarget) -> Int?
    /// quickCursorColumn is the quick terminal's, nil before it was ever shown.
    var quickCursorColumn: Int? { get }
    /// notify shows a `notify` for the session and returns why no banner was shown, nil when one was.
    func notify(_ id: UUID, title: String, body: String) -> String?
    /// setStatus applies a `session.status` write to a local or server session; false for an `ifIdle` skip.
    func setStatus(_ id: UUID, _ update: ControlSessionStatusUpdate) -> Bool
    /// setContext and setInfo set or, with nil, clear the title-bar context and the sidebar info line.
    func setContext(_ id: UUID, _ context: String?)
    func setInfo(_ id: UUID, _ info: SessionInfo?)
    /// markSeen clears the session's unseen badge without selecting it.
    func markSeen(_ id: UUID)
    /// progressBarsOn is ghostty.conf's `progress-style`: off, `session.progress` is refused as a Mac refuses it.
    var progressBarsOn: Bool { get }
    var fontPoints: Float { get }
    func setFontPoints(_ points: Float)
    var keymap: ControlKeymap { get }
    /// reloadKeymap reads keymap.conf again and returns how many problems it found.
    func reloadKeymap() -> Int
    /// customCommand is keymap.conf's command named `name`.
    func customCommand(named name: String) -> CustomCommand?
    /// startCustomCommand runs `command` against session `id`, in `pane` (`keymap.run.pane`'s `--pane-id`) or, when nil,
    /// the pane in view; it answers why it did not start.
    func startCustomCommand(_ command: CustomCommand, session id: UUID, pane: NativePane?) -> String?
    /// reloadGhosttyConfig reads ghostty.conf again, redraws the terminals and returns how many problems it found.
    func reloadGhosttyConfig() -> Int
    /// linkOpenMode is where a Ctrl+clicked web link opens, Settings ▸ General ▸ Open links in.
    var linkOpenMode: LinkOpenMode { get }
    /// webPagesShared is Settings ▸ System ▸ Web pages opened by agents and scripts: every --url and --html page opens on
    /// the saved store.
    var webPagesShared: Bool { get }
    func setWebPagesShared(_ shared: Bool)
    /// takeLead takes the lead of `pane` of session `id` from another client of its zmx daemon (`session.lead`); it
    /// answers the refusal, nil when the pane leads or is taking the lead.
    func takeLead(_ id: UUID, pane: StatusPane) -> String?
    /// leadCovered is whether that pane, the focused one when nil, is covered because another client leads it.
    func leadCovered(_ id: UUID, pane: StatusPane?) -> Bool
    /// browserClearing is true while `browser.clear` empties the saved profile.
    var browserClearing: Bool { get }
    /// clearBrowser empties the saved profile persistent pages share; it answers why it could not, nil when it did.
    func clearBrowser() async -> String?
    func setLinkOpenMode(_ mode: LinkOpenMode)
    /// serverUpdates is Settings ▸ General ▸ A remote's agterm-server differs (#333).
    var serverUpdates: ServerUpdatePolicy { get }
    func setServerUpdates(_ policy: ServerUpdatePolicy)
    /// sidebarDensity is Settings ▸ Appearance ▸ Sidebar density, every window's.
    var sidebarDensity: SidebarDensity { get }
    func setSidebarDensity(_ density: SidebarDensity)
    /// dialogStyle is Settings ▸ Interface ▸ Dialog style, every window's.
    var dialogStyle: DialogStyle { get }
    func setDialogStyle(_ style: DialogStyle)
    /// appIcon is Settings ▸ Interface ▸ App icon, every window's.
    var appIcon: AppIconColor { get }
    func setAppIcon(_ color: AppIconColor)
    /// language is Settings ▸ Language's tag, nil to follow Windows; windows opened after a change show it.
    var language: String? { get }
    func setLanguage(_ tag: String?)
    /// localeManifest is the bundled languages; activeLocale is the one new windows show.
    var localeManifest: LocaleManifest { get }
    var activeLocale: String { get }
    /// updateStatus is the update schedule `version` reports, nil for a build with no install channel.
    var updateStatus: ControlUpdateStatus? { get }
    func checkForUpdates() async -> ControlResponse
    var appearance: Appearance { get }
    var themeCatalog: ThemeCatalog { get }
    var systemIsDark: Bool { get }
    /// setAppearance saves `appearance` and draws every terminal with it.
    func setAppearance(_ appearance: Appearance)
    /// remoteServers are the `remotes.conf` remotes, each with whether its server is started and its stream's state.
    var remoteServers: [NativeControl.RemoteServer] { get }
    /// remoteNames are every remote's name, whichever window answers: a server window's remoteServers hold only its own
    /// server, while `window.remote.open` is app-wide, as on macOS (#390).
    var remoteNames: [String] { get }
    /// startRemoteServer starts `name`'s server without asking about launch, or probes a started one that is not
    /// connected again; nil once started, else why not. A `timeout` ends its probe after that many seconds without asking.
    func startRemoteServer(_ name: String, timeout: Double?) -> String?
    /// settledServerWindow is the server window that shows `key`'s server once that is known: another window's key when
    /// `key` is another name for its server, `key` once its window no longer connects, nil while it does.
    func settledServerWindow(_ key: String) -> String?
    /// remoteOrigin asks `name` which window it serves: nil for agterm-server (or a host that does not answer, which the
    /// server path then probes and installs), a Mac's or agterm-linux's window chosen through `RemoteOriginWindow.choose`,
    /// else why none.
    func remoteOrigin(_ name: String, requested: String?, timeout: Double?) async -> Result<ControlWindowNode?, NativeControl.Refusal>
    /// startOriginWindow opens the window mirroring a Live sessions host's window, `key` from `serverKey`.
    func startOriginWindow(_ key: String, originName: String) -> String?
    /// newRemoteSession creates `create` on `name`'s connected server and selects it once the catalog brings it.
    func newRemoteSession(_ name: String, _ create: RemoteSessionCreate) async -> ControlResponse
    /// newOriginSession creates `create` in `origin`, a Live sessions host's window, and attaches it into this window's
    /// current workspace, as agterm-linux's `createRemoteSession` does.
    func newOriginSession(_ name: String, _ create: RemoteSessionCreate, origin: ControlWindowNode) async -> ControlResponse
    /// remoteTree is `zmx tree HOST`: the sessions `name` offers to attach.
    func remoteTree(_ name: String) async -> ControlResponse
    /// attachRemote attaches `session` of `name` as a row of the local window, with its companions when `group` (#380).
    func attachRemote(_ name: String, session: String, group: Bool, workspace: ControlAttachWorkspace?) async -> ControlResponse
    /// runAttached sends `action` to the origin of a row attached from it, through that host's `agtermctl` (#380).
    func runAttached(_ action: AttachedForward, origin: AttachedOrigin, attaching: Bool) async -> AttachedOutcome
    /// openOverlay starts a program overlay over a local session whose slot NativeControl found empty.
    func openOverlay(_ id: UUID, _ open: NativeOverlay.Open)
    /// openRemoteOverlay hands a local session's program overlay to the Mac leading its pane; nil when no Mac does,
    /// and the overlay opens here.
    func openRemoteOverlay(_ id: UUID, _ open: NativeOverlay.Open) -> ControlResponse?
    /// openRemotePage hands a local session's page to the Mac leading its pane; nil when the page opens here.
    func openRemotePage(_ id: UUID, _ overlay: HtmlOverlay, sizePercent: Int?, color: String?, follow: Bool) -> ControlResponse?
    /// openPageOverlay shows a local HTML or URL page in the session-wide overlay slot.
    func openPageOverlay(_ id: UUID, _ overlay: HtmlOverlay, sizePercent: Int?)
    /// closeOverlay ends a local session's overlay and its program, which then leaves no exit code.
    func closeOverlay(_ id: UUID)
    /// textPageStore is the store holding session `id`'s page: the local window's, or a server's whose page this
    /// viewer shows.
    func textPageStore(_ id: UUID) -> AppStore?
    /// textPageStep moves session `id`'s text page search, or its diff's change cursor; nil before the page is ready.
    func textPageStep(_ id: UUID, forward: Bool, changes: Bool) async -> TextPageStep?
    /// textPageGo shows a diff page's file `file`, a number or a path; nil when the page has no such file.
    func textPageGo(_ id: UUID, file: String) async -> TextPageStep?
    /// textPageHideSearch hides session `id`'s text page Find for a control close.
    func textPageHideSearch(_ id: UUID)
    /// textPageChanged has session `id`'s page catch up with its model, and a server page report it to its origin.
    func textPageChanged(_ id: UUID)
    func resizeOverlay(_ id: UUID, sizePercent: Int?)
    func setOverlayHidden(_ id: UUID, _ hidden: Bool)
    /// navigatePage runs `navigation` on session `id`'s page, as its strip's buttons do; the refusal, nil once done.
    func navigatePage(_ id: UUID, _ navigation: HtmlNavigation) -> String?
    /// reloadPage reloads session `id`'s page: the page shown with `current`, else its source; the refusal, nil once started.
    func reloadPage(_ id: UUID, current: Bool) -> String?
    /// insertText types `text` into the focused field of the page or ask `target` names, while this window is in front
    /// and that field is what the user is looking at; the refusal otherwise (`InsertRefusal`).
    func insertText(_ target: InsertTarget, text: String) async -> ControlResponse
    /// readPage reads the document session `id`'s page shows, `session.overlay.page`; nil when it has no web view yet.
    func readPage(_ id: UUID, visibleText: Bool) async -> OverlayPageRead.Outcome?
    /// overlayScreen and overlaySelection read the overlay's terminal, as `screen(of:)` reads the session's.
    func overlayScreen(of id: UUID) -> (lines: [String], rows: Int)?
    func overlaySelection(of id: UUID) -> String?
    /// panesChanged shows a local session's panes as its store session now has them, starting a split's shell it lacks.
    func panesChanged(_ id: UUID)
    /// closeSplit ends a local session's split pane and whatever it runs.
    func closeSplit(_ id: UUID)
    /// closePrimaryPane ends a local split session's primary pane, the split taking its place.
    func closePrimaryPane(_ id: UUID)
    /// inputRefusal is why a session's pane takes no typed or pasted input, nil when it does.
    func inputRefusal(of id: UUID, pane: NativePane?) -> String?
    /// hostlessSessionIDs are the rows of a server window whose host does not answer: still in its sidebar, out of
    /// `serverWorkspaces`, so input sent to one is refused as not connected rather than as an unknown session.
    var hostlessSessionIDs: [UUID] { get }
    /// swapPanes exchanges a split session's two terminals, focus following its terminal.
    func swapPanes(_ id: UUID)
    /// setScratch shows or hides a local session's scratch, starting its shell, or `command`, when it has none; a
    /// `command` replaces a running scratch.
    func setScratch(_ id: UUID, shown: Bool, command: String?)
    var quickShown: Bool { get }
    /// setQuick shows the quick terminal pinned, as `quick show` does on a Mac, or hides it.
    func setQuick(shown: Bool)
    /// typeQuick and quickScreen reach the quick terminal; false and nil before it was ever shown.
    func typeQuick(_ text: String) -> Bool
    var quickScreen: (lines: [String], rows: Int)? { get }
    var dashboard: NativeControl.Dashboard? { get }
    /// dashboardStores are the trees whose terminal sessions the dashboard grids: the local window's, or a server
    /// window's catalogs; dashboardSessions are their sessions with a terminal here, and dashboardHasSplit whether one's
    /// split has its own terminal to be a cell.
    var dashboardStores: [AppStore] { get }
    var dashboardSessions: [UUID] { get }
    func dashboardHasSplit(_ id: UUID) -> Bool
    /// recentSessions are the window's sessions, most recently selected first.
    var recentSessions: [UUID] { get }
    /// sidebarWidthPoints is the stored divider position echoed by `sidebar.width`.
    var sidebarWidthPoints: Double { get }
    var sidebarVisible: Bool { get }
    func setSidebarVisible(_ visible: Bool)
    /// fullscreen is the window covering its monitor with no frame or title bar; leaving it restores the bounds and
    /// maximized state it had.
    var fullscreen: Bool { get }
    func setFullscreen(_ on: Bool)
    func setSidebarWidth(points: Double)
    /// sidebarPanelChanged draws the window's sidebar panel as `panelStore` now holds it.
    func sidebarPanelChanged()
    /// reloadSidebarPanel loads the window's panel page from its file again, once its store took the reload.
    func reloadSidebarPanel()
    /// panelStore holds the window's sidebar panel: the local store, or a server window's server store.
    var panelStore: AppStore? { get }
    /// panelHosts are every open window's host, server windows and this one included, which
    /// `sidebar.panel.open --all-windows` reaches.
    var panelHosts: [NativeControlHost] { get }
    /// panelHost is the open server window `window` names, whose panel a `--window` command acts on.
    func panelHost(_ window: UUID) -> NativeControlHost?
    /// flaggedLayout is Settings ▸ General's flagged view layout, app-wide as on a Mac.
    var flaggedLayout: FlaggedViewLayout { get }
    /// pageZoom is the zoom every page shows at, read back as `htmlOverlays[].zoom`.
    var pageZoom: Double { get }
    /// pageMethods is what page `page` of this window offers to `session.overlay.call` now, sorted, nil for none.
    func pageMethods(_ page: UUID) -> [String]?
    /// callPage runs a method a page of any window registered, found by its id alone (upstream #1483).
    func callPage(_ call: PageCall) async -> PageCallOutcome
    func setFlaggedLayout(_ layout: FlaggedViewLayout)
    func openDashboard(_ members: [DashboardMember], fontMode: DashboardFontMode)
    func closeDashboard()
    /// zoom is the window's terminal zoom; zoomChanged lays the window out for its target, or clears a target that
    /// no longer exists.
    var zoom: TerminalZoomController { get }
    func zoomChanged()
    /// activeZoomTarget is the surface a bare zoom fills the window with; zoomAvailable is whether `target` exists.
    var activeZoomTarget: TerminalZoomTarget? { get }
    func zoomAvailable(_ target: TerminalZoomTarget) -> Bool
    /// pickController is the window modal slot, shared by picks and GUI asks.
    var pickController: PickController { get }
    /// interactionSession is the store session `id` names, a local one or a server catalog row, which holds its terminal ask.
    func interactionSession(_ id: UUID) -> Session?
    /// guiTargetShown is whether session `id` is on screen for a GUI ask: selected, with no dashboard over it.
    func guiTargetShown(_ id: UUID) -> Bool
    /// interactionsChanged shows the pick and asks as their slots now hold them, raising the window with `follow`.
    func interactionsChanged(follow: Bool)
    /// hudStore is the store holding session `id`: the local window's, or its connected server's.
    func hudStore(_ id: UUID) -> AppStore?
    /// hudChanged draws session `id`'s HUD as its slot now holds it, restarting its `hideAfter` timer with `rearm`.
    func hudChanged(_ id: UUID, rearm: Bool)
    /// hasScratch is whether session `id` has a scratch terminal, shown or hidden.
    func hasScratch(_ id: UUID) -> Bool
    /// backgroundChanged redraws session `id`'s panes with the backgrounds its store now holds.
    func backgroundChanged(_ id: UUID)
    /// reviews routes the reviews this PC keeps, open or closed.
    var reviews: HostReviews { get }
    /// reviewStore holds this window's sessions for a review: a local window's own store, a server window's copy of its
    /// server's sessions.
    var reviewStore: AppStore { get }
    /// reviewChanged shows session `session`'s review pages and status as its store now holds them; `opened` plays the
    /// blocked sound for a review that just blocked it.
    func reviewChanged(_ session: UUID?, opened: Bool)
    /// remoteReviews are the reviews a window here showed that a server keeps.
    var remoteReviews: Set<UUID> { get }
    /// runRemoteReview runs `request` about review `id` on the server that keeps it.
    func runRemoteReview(_ request: ControlRequest, id: UUID) async -> ControlResponse
}

/// NativeControl answers the control requests the native window serves, in agtermCore's wire shapes so agtermctl's
/// output is the same as on a Mac; the rest are refused by name.
@MainActor
public enum NativeControl {
    /// PasteOutcome is how `session.paste` ended: no such pane here, pasted, or refused with the reason a Mac replies.
    public enum PasteOutcome: Equatable, Sendable {
        case noPane, pasted
        case refused(String)
    }

    public struct Local: Equatable, Sendable {
        public let id: UUID
        public let name: String
        public let commandLine: String
        public let exited: Bool
        public let attention: Bool
        public let unseen: Int
        public let cwd: String
        public let title: String?
        /// backedByZmx is whether every pane runs under a Live sessions daemon, as a Mac session node reports it.
        public var backedByZmx = false
        /// indicator, statusChangedAt and activePanes are the store session's agent status, as the tree reports it.
        public var indicator = AgentIndicator()
        public var statusChangedAt: Date?
        public var activePanes: [String] = []
        /// context is the title-bar context (`session.context`), info the sidebar info line (`session.info`).
        public var context: String?
        public var info: SessionInfo?
        /// foreground and splitForeground are what each pane ran at the last foreground sample (`ForegroundSampler`).
        public var foreground: CommandRestore.PaneForeground?
        public var splitForeground: CommandRestore.PaneForeground?
        /// splitRealized is whether the right pane's terminal exists, which `splitFontSize` reports.
        public var splitRealized = false

        public init(id: UUID, name: String, commandLine: String, exited: Bool, attention: Bool, unseen: Int = 0, cwd: String = "",
                    title: String? = nil) {
            self.id = id
            self.name = name
            self.commandLine = commandLine
            self.exited = exited
            self.attention = attention
            self.unseen = unseen
            self.cwd = cwd
            self.title = title
        }
    }

    /// Dashboard is the open dashboard as `tree` reads it back.
    public struct Dashboard: Equatable, Sendable {
        public var members: [DashboardMember]
        public var highlighted: DashboardMember?
        public var fontMode: DashboardFontMode
        public var fontSize: Double?

        public init(members: [DashboardMember], highlighted: DashboardMember?, fontMode: DashboardFontMode, fontSize: Double?) {
            self.members = members
            self.highlighted = highlighted
            self.fontMode = fontMode
            self.fontSize = fontSize
        }
    }

    /// RemoteServer is one `remotes.conf` remote, which `window.list` reports as a remote window.
    public struct RemoteServer: Equatable {
        /// name is the window's `serverKey`.
        public let name: String
        public let started: Bool
        /// state is the started server's catalog stream, nil before it is started.
        public let state: RemoteCatalogMirror.State?
        /// label is a Live sessions host's window as shown, nil to show the name.
        public let label: String?
        /// forward is the remote's tunnel process, nil when it has none.
        public let forward: ControlRemoteForward?
        /// paused is set while the window starts no new login after the SSH agent refused one.
        public let paused: Bool

        public init(name: String, started: Bool, state: RemoteCatalogMirror.State?, label: String? = nil,
                    forward: ControlRemoteForward? = nil, paused: Bool = false) {
            self.name = name
            self.started = started
            self.state = state
            self.label = label
            self.forward = forward
            self.paused = paused
        }
    }

    public static func handle(_ request: ControlRequest, host: NativeControlHost, version: String) async -> ControlResponse {
        // the requests it makes route themselves, a server or attached session's status included
        if request.cmd == .agentHook {
            guard let engine = host.agentHooks else { return failure("agent.hook is not served here") }
            return await engine.handle(request) { await handle($0, host: host, version: version) }
        }
        if let remote = await remoteZmx(request, host: host) { return remote }
        if let attached = await attachedForward(request, host: host) { return attached }
        let page = PageSessionRefusal.refusal(request) { target, _ in
            guard case .success(let id) = resolve(target, host: host) else { return false }
            return host.hudStore(id)?.session(withID: id)?.content == .page
        }
        if let page { return page }
        if let refusal = coveredRefusal(request, host: host) { return failure(refusal) }
        if NativeStructure.commands.contains(request.cmd) {
            var request = request
            // Settings' shared web page profile opens a --url page row as --persistent, as session.overlay.open does
            if [.sessionPage, .sessionCompanionPage].contains(request.cmd) {
                if request.args?.url != nil, host.webPagesShared { request.args?.persistent = true }
                // a page row on the saved store gets none while it is cleared, as session.overlay.open refuses
                let saved = request.args?.url != nil ? request.args?.persistent == true : request.args?.html != nil && host.webPagesShared
                if saved, host.browserClearing { return failure(BrowserClearError.clearing) }
            }
            return await structure(request, host: host)
        }
        if NativeZmx.commands.contains(request.cmd) { return await NativeZmx.dispatch(request, context: host.zmxContext) }
        if sidebarPanelCommands.contains(request.cmd) { return sidebarPanel(request, host: host) }
        switch request.cmd {
        case .actionRun:
            return runAction(request, host: host)
        case .sessionLead:
            return takeLead(request, host: host)
        case .tree:
            switch window(request.args?.window, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(nil):
                await host.refreshForeground()
                return ControlResponse(ok: true, result: ControlResult(tree: tree(host)))
            case .success(let remote?):
                guard let store = host.remoteStore(remote) else { return failure("remote window is not connected") }
                // the density, dialog style, app icon and server updates are the app's, so a server window's tree reports them as the local one does;
                // its dashboard is its own when it answers for itself
                let dashboard = remote == host.windowID ? host.dashboard : nil
                var tree = store.controlTree(paneForeground: { _ in nil },
                                             dashboardMembers: { dashboard?.members.map(\.controlRef) },
                                             dashboardHighlighted: { dashboard?.highlighted?.controlRef },
                                             dashboardFontSize: { dashboard?.fontSize },
                                             dashboardFontMode: { dashboard.map { NativeDashboard.fontModeName($0.fontMode) } },
                                             flaggedLayout: host.flaggedLayout, htmlZoom: host.pageZoom,
                                             sidebarDensity: host.sidebarDensity,
                                             dialogStyle: host.dialogStyle,
                                             appIcon: host.appIcon,
                                             serverUpdates: host.serverUpdates,
                                             viewerZoom: host.pageZoom,
                                             pageMethods: { host.panelHost(remote)?.pageMethods($0) })
                // the panel is this PC's own, so its paths go out in wire form as the local window's do
                tree.sidebarPanel = tree.sidebarPanel.map(wirePanel)
                // and the language is the app's, as the icon is
                tree.language = host.language ?? "system"
                return ControlResponse(ok: true, result: ControlResult(tree: tree))
            }
        case .version:
            var result = ControlResult(app: AppIdentity(version: version), updates: host.updateStatus)
            result.profiles = host.newSession?.controlProfiles
            result.kind = ControlResult.hostKind
            return ControlResponse(ok: true, result: result)
        case .updateCheck:
            if request.target != nil || request.args?.window != nil { return failure("update.check takes no target or --window") }
            return await host.checkForUpdates()
        case .remoteList:
            return await listRemotes(request)
        case _ where NativeStructure.interactionCommands.contains(request.cmd):
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, interactions: host)).dispatch(request)
                ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        case .sessionBackground:
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, huds: host)).dispatch(request)
                ?? failure("session.background is not supported on Windows")
        case _ where NativeStructure.reviewCommands.contains(request.cmd):
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, reviews: host)).dispatch(request)
                ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        case _ where NativeStructure.hudCommands.contains(request.cmd):
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, huds: host)).dispatch(request)
                ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        case .msgSend, .msgRead, .msgAck:
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, messages: host)).dispatch(request)
                ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        case .eventsRead:
            // the dispatcher parses the cursor, kinds and limit and refuses them as on a Mac
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, events: host.events)).dispatch(request)
                ?? failure("events.read is not supported on Windows")
        case _ where NativeStructure.detachCommands.contains(request.cmd):
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, detach: host)).dispatch(request)
                ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        case .hooksReload, .hooksList:
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, hooks: host.hooks)).dispatch(request)
                ?? failure("\(request.cmd.rawValue) is not supported on Windows")
        case .sessionNew:
            return await structure(request, host: host)
        case .sessionCloseChecked:
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, checkedClose: host)).dispatch(request)
                ?? failure("session.close.checked is not supported on Windows")
        case .sessionClose, .sessionTerminate:
            let undoable = request.args?.undoable == true
            guard let targets = request.args?.targets else {
                return await withSession(request.target, host: host) { await host.closeSession($0, undoable: undoable) }
            }
            guard !targets.isEmpty else { return failure("\(request.cmd.rawValue) requires at least one --target") }
            // every target resolves before anything closes, as macOS `resolveBatchSessions` does
            var ids: [UUID] = []
            for target in targets {
                switch resolve(target, host: host) {
                case .failure(let refusal): return failure(refusal.message)
                case .success(let id): if !ids.contains(id) { ids.append(id) }
                }
            }
            return ids.count == 1 ? await host.closeSession(ids[0], undoable: undoable) : await host.closeSessions(ids, undoable: undoable)
        case _ where NativeStructure.recentCommands.contains(request.cmd):
            return await recent(request, host: host)
        case .sessionRename:
            // a blank name restores the automatic one, as on a Mac
            guard let name = request.args?.name else { return failure("session.rename requires a name") }
            return await withSession(request.target, host: host) { await host.renameSession($0, to: name) }
        case .sessionRestart:
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, restarts: host)).dispatch(request)
                ?? failure("session.restart is not supported on Windows")
        case .windowFullscreen:
            switch window(request.target, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(let id):
                host.setFullscreen(!host.fullscreen)
                return ControlResponse(ok: true, result: ControlResult(id: (id ?? host.windowID).uuidString))
            }
        case .sessionReveal:
            return await withSession(request.target, host: host) { id in
                host.revealSession(id) ? ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                    : failure("session cwd is not an existing directory")
            }
        case .sessionSelect:
            return await withSession(request.target, host: host) { id in
                // an explicit open wakes a session a snooze holds, as a Mac's `session select` does
                host.wakeForOpen(id)
                host.selectSession(id, reveals: request.args?.noReveal != true)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        case .sessionGo:
            return go(request.args?.to ?? "", host: host)
        case .sessionType:
            guard let text = request.args?.text else { return failure("session.type requires text") }
            guard !text.contains("\0") else { return failure("text must not contain a NUL byte") }
            return await withInputPane(request, host: host) { id, pane in
                if let refusal = host.inputRefusal(of: id, pane: pane) { return failure(refusal) }
                return host.type(text, into: id, pane: pane) ? ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                    : failure(pane == nil ? "session not realized" : "no \(pane!.rawValue) pane")
            }
        case .sessionText:
            let args = request.args
            if args?.all == true, args?.lines != nil { return failure("--all and --lines are exclusive") }
            if let lines = args?.lines, lines <= 0 { return failure("--lines must be positive") }
            return await withPane(request, host: host) { id, pane in
                guard let screen = host.screen(of: id, pane: pane) else { return failure(pane == nil ? "session not realized" : "no \(pane!.rawValue) pane") }
                let text = text(screen.lines, rows: screen.rows, all: args?.all == true, last: args?.lines)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: text))
            }
        case .notify:
            guard let body = request.args?.body, !body.isEmpty else { return failure("notify requires a body") }
            return await withSession(request.target, host: host) { id in
                let note = host.notify(id, title: request.args?.title ?? "", body: body)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: note))
            }
        case .sessionStatus:
            let update: ControlSessionStatusUpdate
            switch ControlSessionMetadata.status(request.args) {
            case .failure(let rejection): return failure(rejection.message)
            case .success(let parsed): update = parsed
            }
            if let sound = update.sound, !sound.isEmpty, StatusSound.alias(for: sound) == nil { return failure(StatusSound.refusal(sound)) }
            // a server session's status is the server's, as its own agtermctl sets it; the catalog brings it back here
            if case .success(let id) = resolve(request.target, host: host), case .remote(_, let store) = owner(ofSession: id, host: host) {
                guard let actions = store.remoteActions else { return failure("remote window is not connected") }
                return await actions.setStatus(id, update)
            }
            return await withSession(request.target, host: host) { id in
                _ = host.setStatus(id, update)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        case .sessionContext:
            switch ControlSessionMetadata.context(request.args) {
            case .failure(let rejection): return failure(rejection.message)
            case .success(let context):
                return await withSession(request.target, host: host) { id in
                    host.setContext(id, context)
                    return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                }
            }
        case .sessionInfo:
            switch ControlSessionMetadata.info(request.args) {
            case .failure(let rejection): return failure(rejection.message)
            case .success(let info):
                return await withSession(request.target, host: host) { id in
                    host.setInfo(id, info)
                    return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                }
            }
        case .sessionProgress:
            let write: ControlProgressWrite
            switch ControlSessionMetadata.progress(request.args) {
            case .failure(let rejection): return failure(rejection.message)
            case .success(let parsed): write = parsed
            }
            // the OSC path drops reports silently, which a caller cannot see; it is told instead
            guard host.progressBarsOn else { return failure("progress bars are off (progress-style = false)") }
            // a server session's bar is the server's: its terminals run there and its stream mirrors the write here, where
            // a Mac writes its own surface (agterm-win's server rows have none)
            if case .success(let id) = resolve(request.target, host: host), case .remote(_, let store) = owner(ofSession: id, host: host) {
                guard let actions = store.remoteActions else { return failure("remote window is not connected") }
                return await actions.setProgress(id, write)
            }
            return await withSession(request.target, host: host) { id in
                guard let session = host.localStore.session(withID: id) else { return failure("no such session: \(id.uuidString)") }
                switch host.localStore.writeProgress(write, session: session) {
                case .success(let slot): return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, pane: slot.rawValue))
                case .failure(let refusal): return failure(refusal.message)
                }
            }
        case .sessionSeen:
            return await withSession(request.target, host: host) { id in
                host.markSeen(id)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        case .fontInc, .fontDec, .fontReset:
            let command: NativeMenu.Command = request.cmd == .fontInc ? .fontBigger : request.cmd == .fontDec ? .fontSmaller : .fontReset
            let points = NativeMenu.points(after: command, from: host.fontPoints)
            host.setFontPoints(points)
            return ControlResponse(ok: true, result: ControlResult(text: String(format: "%g", points)))
        case .themeList:
            return ControlResponse(ok: true, result: themeResult(host, themes: host.themeCatalog.names))
        case .themeSet:
            let args = request.args
            // --always-dark alone keeps the themes, where a bare theme.set resets them to the built-in colors
            let themed = args?.name != nil || args?.light != nil || args?.dark != nil || args?.alwaysDark == nil
            let setting: Result<Appearance, Appearance.Refusal> = themed ? host.appearance.setting(name: args?.name, light: args?.light, dark: args?.dark, catalog: host.themeCatalog)
                : .success(host.appearance)
            switch setting {
            case .failure(let refusal): return failure(refusal.description)
            case .success(var next):
                if let alwaysDark = args?.alwaysDark { next.alwaysDark = alwaysDark }
                host.setAppearance(next)
                return ControlResponse(ok: true, result: themeResult(host, themes: nil))
            }
        case .keymapList:
            return ControlResponse(ok: true, result: ControlResult(keymap: host.keymap))
        case .keymapReload:
            return ControlResponse(ok: true, result: ControlResult(count: host.reloadKeymap()))
        case .keymapRun, .keymapRunPane:
            // matched exactly, as the Mac's dispatcher does: a name differing only by spaces is another name
            guard let name = request.args?.name, !name.isEmpty else { return failure("\(request.cmd.rawValue) requires a command name") }
            var token: String?
            if request.cmd == .keymapRunPane {
                // the phone's custom commands (#773, upstream #1272) name the pane they were picked in
                guard let paneID = request.args?.paneID, !paneID.isEmpty else { return failure("keymap.run.pane requires a pane id") }
                token = paneID
            }
            guard let command = host.customCommand(named: name) else { return failure("no custom command named \(name)") }
            return await withSession(request.target, host: host) { id in
                var pane: NativePane?
                if let token {
                    guard let session = host.interactionSession(id) else { return failure("no such session") }
                    switch session.panePlacement(nil, paneID: token, requireVisible: false,
                                                 invalidPaneError: "a custom command runs in the left or right pane") {
                    case .resolved(_, let resolved): pane = resolved == .right ? .split : .primary
                    case .rejected(let response): return response
                    }
                }
                if let reason = host.startCustomCommand(command, session: id, pane: pane) { return failure("\(name) did not start: \(reason)") }
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        case .configReload:
            return ControlResponse(ok: true, result: ControlResult(count: host.reloadGhosttyConfig()))
        case .browserClear:
            if request.target != nil || request.args?.window != nil { return failure("browser.clear takes no target or --window") }
            if let refusal = await host.clearBrowser() { return failure("browser.clear: \(refusal)") }
            return ControlResponse(ok: true)
        case .browserLinks:
            if request.target != nil || request.args?.window != nil { return failure("browser.links takes no target or --window") }
            if let raw = request.args?.mode {
                guard let mode = LinkOpenMode(rawValue: raw) else { return failure("invalid link mode: \(raw)") }
                host.setLinkOpenMode(mode)
            }
            return ControlResponse(ok: true, result: ControlResult(text: host.linkOpenMode.rawValue))
        case .browserProfile:
            if request.target != nil || request.args?.window != nil { return failure("browser.profile takes no target or --window") }
            switch request.args?.mode {
            case nil: break
            case "separate": host.setWebPagesShared(false)
            case "shared": host.setWebPagesShared(true)
            case let raw?: return failure("invalid web page profile: \(raw) (separate or shared)")
            }
            return ControlResponse(ok: true, result: ControlResult(text: host.webPagesShared ? "shared" : "separate"))
        case .serverUpdates:
            if request.target != nil || request.args?.window != nil { return failure("server.updates takes no target or --window") }
            if let raw = request.args?.mode {
                guard let policy = ServerUpdatePolicy(rawValue: raw) else { return failure("invalid server update mode: \(raw) (ask, replace or older)") }
                host.setServerUpdates(policy)
            }
            return ControlResponse(ok: true, result: ControlResult(text: host.serverUpdates.rawValue))
        case .sessionOverlayOpen, .sessionOverlayClose, .sessionOverlayResize, .sessionOverlayResult, .sessionOverlaySubmit, .sessionOverlayText,
             .sessionOverlayCopy, .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle, .sessionOverlayNavigate,
             .sessionOverlayReload, .sessionOverlayPage:
            return await overlay(request, host: host)
        case .sessionOverlayCall:
            return await callPage(request, host: host)
        case .sessionOverlaySearch, .sessionOverlayFollow, .sessionOverlayChanges, .sessionOverlayFiles, .sessionOverlayWrap,
             .sessionOverlayExpand:
            return await textPage(request, host: host)
        case .windowList:
            return ControlResponse(ok: true, result: ControlResult(windows: remoteWindows(host)))
        case .windowRemoteOpen:
            return await openRemoteWindow(request.args?.host, originWindow: request.args?.originWindow, timeout: request.args?.timeout, host: host)
        case .windowRemoteDismiss:
            return dismissRemoteUnknown(request.target, host: host)
        case .windowRemoteReconnect:
            // a server window answering for itself names its own id in `--window`
            let named = request.target.flatMap { $0.lowercased() == "active" ? nil : $0 } ?? request.args?.window
            return reconnectRemoteWindow(named, host: host)
        case .sessionReconnect:
            return await withSession(request.target, host: host) { id in
                if let refusal = host.reconnectSession(id) { return failure(refusal) }
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        case .sessionRestore:
            return await restore(request, host: host)
        case .sessionRemoteNew:
            return await newRemoteSession(request, host: host)
        case .sessionSplit, .sessionSplitClose, .sessionSplitClosePane, .sessionSwap, .sessionFocus, .sessionResize, .sessionScratch:
            return await panes(request, host: host)
        case .quick, .quickType, .quickText:
            return quick(request, host: host)
        case .dashboard:
            return dashboard(request, host: host)
        case .surfaceZoom:
            return surfaceZoom(request, host: host)
        case .sessionCopy, .sessionSelectAll, .sessionPaste, .sessionPasteText, .sessionSearch, .surfaceCursor:
            return await surfaceIO(request, host: host)
        case .sidebar:
            guard let mode = ControlToggleMode.parse(request.args?.mode, on: "show", off: "hide") else {
                return failure("invalid sidebar mode: \(request.args?.mode ?? "toggle")")
            }
            host.setSidebarVisible(mode.desiredValue(current: host.sidebarVisible))
            return ControlResponse(ok: true)
        case .sidebarWidth:
            guard let points = request.args?.sidebarWidth, points.isFinite else {
                return failure("sidebar.width requires a width in points")
            }
            host.setSidebarWidth(points: points)
            return ControlResponse(ok: true, result: ControlResult(sidebarWidth: host.sidebarWidthPoints))
        case .sidebarDensity:
            let density: SidebarDensity
            switch ControlSidebarDensityMode.parse(request.args?.mode) {
            case .standard?: density = .standard
            case .compact?: density = .compact
            case .toggle?: density = host.sidebarDensity == .compact ? .standard : .compact
            case nil: return failure("invalid sidebar density: \(request.args?.mode ?? "toggle")")
            }
            host.setSidebarDensity(density)
            return ControlResponse(ok: true, result: ControlResult(text: density.rawValue))
        case .sidebarWorkspaceWeight:
            // a Mac's `ControlServer.setSidebarWorkspaceWeight`: Settings ▸ Appearance ▸ Workspace name weight, saved
            guard let weight = request.args?.mode.flatMap(SidebarWorkspaceWeight.init(rawValue:)) else {
                return failure("invalid workspace weight: \(request.args?.mode ?? "none"), want light|regular|medium|semibold|bold")
            }
            var next = host.appearance
            next.sidebarWorkspaceWeight = weight == .medium ? nil : weight.rawValue
            if next.sidebarWorkspaceWeight != host.appearance.sidebarWorkspaceWeight { host.setAppearance(next) }
            return ControlResponse(ok: true, result: ControlResult(text: weight.rawValue))
        case .dialogStyle:
            guard let mode = ControlDialogStyleMode.parse(request.args?.mode) else {
                return failure("invalid dialog style: \(request.args?.mode ?? "toggle")")
            }
            let style = mode.desired(current: host.dialogStyle)
            host.setDialogStyle(style)
            return ControlResponse(ok: true, result: ControlResult(text: style.rawValue))
        case .appIcon:
            guard let color = AppIconColor(rawValue: request.args?.mode ?? "") else {
                return failure("invalid app icon: \(request.args?.mode ?? "")")
            }
            host.setAppIcon(color)
            return ControlResponse(ok: true, result: ControlResult(text: color.rawValue))
        case .appLanguage:
            switch LocaleControl.choice(request.args?.mode, manifest: host.localeManifest) {
            case .invalid(let message): return failure(message)
            case .system: host.setLanguage(nil)
            case .tag(let tag): host.setLanguage(tag)
            }
            return ControlResponse(ok: true, result: ControlResult(text: host.language ?? "system"))
        case .localeList:
            var result = ControlResult()
            result.locales = LocaleControl.list(host.localeManifest, active: host.activeLocale)
            return ControlResponse(ok: true, result: result)
        case .sidebarFlaggedLayout:
            let layout: FlaggedViewLayout
            switch ControlFlaggedLayoutMode.parse(request.args?.mode) {
            case .flat?: layout = .flat
            case .plain?: layout = .plain
            case .tree?: layout = .tree
            case .toggle?: layout = host.flaggedLayout == .tree ? .flat : .tree
            case nil: return failure("invalid flagged layout: \(request.args?.mode ?? "toggle")")
            }
            host.setFlaggedLayout(layout)
            return ControlResponse(ok: true, result: ControlResult(text: layout.rawValue))
        case .insert, .insertSubmit:
            return await ControlDispatcher(actions: NativeStructure(store: host.localStore, interactions: host)).dispatch(request)
                ?? failure("insert is not supported on Windows")
        default:
            return failure("\(request.cmd.rawValue) is not supported on Windows")
        }
    }

    /// withPane resolves the session and `--pane`.
    static func withPane(_ request: ControlRequest, host: NativeControlHost,
                                 _ body: (UUID, NativePane?) async -> ControlResponse) async -> ControlResponse {
        var pane: NativePane?
        if let name = request.args?.pane {
            guard let parsed = NativePane(controlName: name) else { return failure("invalid pane: \(name) (left|right|scratch)") }
            pane = parsed
        }
        return await withSession(request.target, host: host) { await body($0, pane) }
    }

    /// withInputPane is `withPane` for typed and pasted input: a row of a server whose host does not answer is refused as
    /// a pane waiting for its host (upstream d1696328f), as the Mac's still-listed row is, not as an unknown session.
    static func withInputPane(_ request: ControlRequest, host: NativeControlHost,
                              _ body: (UUID, NativePane?) async -> ControlResponse) async -> ControlResponse {
        if case .failure = resolve(request.target, host: host), let target = request.target,
           case .resolved = ControlResolve.resolve(target, candidates: host.hostlessSessionIDs, active: nil) {
            return failure("pane is not connected; it is waiting for its host to answer")
        }
        return await withPane(request, host: host, body)
    }

    static func failure(_ message: String) -> ControlResponse { ControlResponse(ok: false, error: message) }

    /// runAction answers `action.run` (upstream 5679f91d7) with the dispatcher's checks, then the window's: an action
    /// with no Windows command is refused, never run as something else.
    static func runAction(_ request: ControlRequest, host: NativeControlHost) -> ControlResponse {
        guard let name = request.args?.name, let action = Action(rawValue: name) else {
            return failure("unknown action: \(request.args?.name ?? "")")
        }
        guard request.target == nil, request.args == ControlArgs(name: name) else {
            return failure("action.run takes only a name and acts on the current UI")
        }
        guard let command = WindowsKeymap.command(for: action) else { return failure("agterm for Windows has no \(name)") }
        return host.runAction(command, named: name).map(failure) ?? ControlResponse(ok: true)
    }

    /// themeResult is `theme.list` and `theme.set`'s read-back, the macOS app's shape: the theme on screen, the light and
    /// dark slots, and whether they follow the system; plus Windows' Always dark terminal and title bar.
    private static func themeResult(_ host: NativeControlHost, themes: [String]?) -> ControlResult {
        let appearance = host.appearance
        return ControlResult(theme: appearance.activeTheme(dark: host.systemIsDark), themes: themes, sync: appearance.followsSystem,
                             light: appearance.theme, dark: appearance.darkTheme, alwaysDark: appearance.alwaysDark)
    }

    /// resolve maps a target (id, unique prefix, or `active`/none for the selected session) to a session id.
    public struct Refusal: Error {
        public let message: String
        public init(message: String) { self.message = message }
    }

    public static let coveredRefusal = "pane is covered while another device leads it; take the lead first (session lead)"

    /// coveredRefusal answers a command that acts on a pane's own terminal while another client leads that pane: the
    /// daemon drops what the pane sends, and its grid is laid out for the leader's size. A Mac routes typing and reads
    /// through the daemon instead; zmx-win has no `type` yet, so Windows refuses them as it does paste.
    private static func coveredRefusal(_ request: ControlRequest, host: NativeControlHost) -> String? {
        let acts: Set<agtermCore.Command> = [.sessionType, .sessionPaste, .sessionPasteText, .sessionCopy, .sessionSelectAll, .sessionSearch]
        guard acts.contains(request.cmd), case .success(let id) = resolve(request.target, host: host) else { return nil }
        let pane = request.args?.pane.flatMap(StatusPane.init(controlName:))
        return host.leadCovered(id, pane: pane) ? coveredRefusal : nil
    }

    private static func takeLead(_ request: ControlRequest, host: NativeControlHost) -> ControlResponse {
        var pane = StatusPane.left
        if let raw = request.args?.pane {
            guard let parsed = StatusPane(controlName: raw) else { return failure("invalid pane: \(raw)") }
            pane = parsed
        }
        switch resolve(request.target, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let id):
            if let refusal = host.takeLead(id, pane: pane) { return failure(refusal) }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    static func resolve(_ target: String?, host: NativeControlHost) -> Result<UUID, Refusal> {
        let target = target ?? "active"
        let candidates = host.localSessions.map(\.id) + host.serverWorkspaces.flatMap(\.sessions).compactMap { UUID(uuidString: $0.id) }
        switch ControlResolve.resolve(target, candidates: candidates, active: host.selectedSession) {
        case .resolved(let id): return .success(id)
        case let resolution: return .failure(Refusal(message: ControlResolve.errorMessage(noun: "session", target: target, resolution: resolution)))
        }
    }

    static func withSession(_ target: String?, host: NativeControlHost,
                                    _ body: (UUID) async -> ControlResponse) async -> ControlResponse {
        switch resolve(target, host: host) {
        case .success(let id): await body(id)
        case .failure(let refusal): failure(refusal.message)
        }
    }

    private static func go(_ to: String, host: NativeControlHost) -> ControlResponse {
        let order = host.navigationOrder
        guard let direction = SessionNavigation(wire: to) else { return failure("unknown direction: \(to)") }
        let next: UUID?
        switch direction {
        case .next: next = SessionSidebar.neighbor(of: host.selectedSession, in: order, forward: true)
        case .previous: next = SessionSidebar.neighbor(of: host.selectedSession, in: order, forward: false)
        case .nextAttention, .previousAttention:
            // with no other session needing attention the selection stays, as on a Mac
            let includesActive = host.localStore.attentionIncludesActive
            next = SessionSidebar.attentionNeighbor(of: host.selectedSession, in: order, forward: direction == .nextAttention) {
                AgentStatusSettings.stops(host.agentStatus(of: $0), includesActive: includesActive)
            } ?? host.selectedSession
        case .nextVisible, .previousVisible:
            next = SessionSidebar.visibleNeighbor(of: host.selectedSession, in: order, shown: host.shownSessionIDs,
                                                  forward: direction == .nextVisible) ?? host.selectedSession
        case .first: next = order.first
        case .last: next = order.last
        case .position(let place): next = order.indices.contains(place - 1) ? order[place - 1] : nil
        case .back, .forward:
            let forward = direction == .forward
            guard let target = host.stepHistory(forward: forward) else {
                return failure("no session to go \(forward ? "forward" : "back") to")
            }
            return ControlResponse(ok: true, result: ControlResult(id: target.uuidString))
        }
        guard let next else { return failure("no session to navigate to") }
        host.selectSession(next)
        return ControlResponse(ok: true, result: ControlResult(id: next.uuidString))
    }

    /// remoteWindows are agterm-win's own window, then the `remotes.conf` remotes as remote windows: open while the
    /// server is started, with its stream's state, under an id derived from the name.
    static func remoteWindows(_ host: NativeControlHost) -> [ControlWindowNode] {
        // a remote window is a section of this one window, so it shares its full screen
        [ControlWindowNode(id: host.windowID.uuidString, name: "agterm", open: true, active: true, fullscreen: host.fullscreen)]
            + host.remoteServers.map { server in
            let id = remoteWindowID(server.name)
            let parts = serverParts(server.name)
            var node = ControlWindowNode(id: id.uuidString, name: server.label ?? server.name, open: server.started,
                                         active: false, fullscreen: server.started ? host.fullscreen : nil)
            let store = host.remoteStore(id)
            node.remote = ControlRemoteWindow(host: parts.name, catalogID: nil, state: server.state,
                                              detachedSessions: store?.catalogDetachedSessions ?? [],
                                              detachedWorkspaces: store?.catalogDetachedWorkspaces ?? [],
                                              origin: parts.origin == nil ? nil : "mac", originWindow: parts.origin,
                                              forward: server.forward, paused: server.paused)
            return node
        }
    }

    /// serverKey names a server window: the remote's name, or for a Live sessions host (a Mac, agterm-linux) the name and
    /// the host's window it mirrors, one window each as on a Mac. Commands still reach the host by the name alone.
    public nonisolated static func serverKey(_ name: String, origin: UUID?) -> String {
        origin.map { "\(name)#\($0.uuidString)" } ?? name
    }

    /// serverParts splits a `serverKey` into the remote's name and the origin window.
    public nonisolated static func serverParts(_ key: String) -> (name: String, origin: UUID?) {
        guard let hash = key.lastIndex(of: "#"), let origin = UUID(uuidString: String(key[key.index(after: hash)...])) else { return (key, nil) }
        return (String(key[..<hash]), origin)
    }

    /// remoteWindowID is the stable id of a remote's window: an FNV-1a hash of its name, the same every launch.
    public nonisolated static func remoteWindowID(_ name: String) -> UUID {
        var high: UInt64 = 0xcbf2_9ce4_8422_2325, low: UInt64 = 0x8422_2325_cbf2_9ce4
        for byte in name.utf8 {
            high = (high ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            low = (low ^ UInt64(byte) ^ (high >> 32)) &* 0x0000_0100_0000_01b3
        }
        var uuid = withUnsafeBytes(of: high.bigEndian) { Array($0) } + withUnsafeBytes(of: low.bigEndian) { Array($0) }
        uuid[6] = (uuid[6] & 0x0f) | 0x80
        uuid[8] = (uuid[8] & 0x3f) | 0x80
        return UUID(uuid: (uuid[0], uuid[1], uuid[2], uuid[3], uuid[4], uuid[5], uuid[6], uuid[7],
                           uuid[8], uuid[9], uuid[10], uuid[11], uuid[12], uuid[13], uuid[14], uuid[15]))
    }

    /// remoteServer resolves a destination to a `remotes.conf` remote or, as upstream does, an ssh destination.
    private static func remoteServer(_ destination: String?, command: String, host: NativeControlHost) -> Result<String, Refusal> {
        guard let destination, !destination.isEmpty else { return .failure(Refusal(message: "\(command) requires a host")) }
        guard host.remoteNames.contains(destination) || RemoteCommands.sshDestination(destination) != nil else {
            return .failure(Refusal(message: "\(command): \(destination) is neither defined in \(RemoteCommands.fileName) nor an ssh destination"))
        }
        return .success(destination)
    }

    /// openRemoteWindow starts the remote's server, or probes a started one again, and answers its window's id; a Live
    /// sessions host opens the window mirroring its chosen window instead.
    private static func openRemoteWindow(_ destination: String?, originWindow: String?, timeout: Double?, host: NativeControlHost) async -> ControlResponse {
        if let timeout, !(timeout > 0 && timeout <= 86400) { return failure("window.remote.open: timeout must be 1 to 86400 seconds") }
        switch remoteServer(destination, command: "window.remote.open", host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let name):
            switch await host.remoteOrigin(name, requested: originWindow, timeout: timeout) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(nil):
                if let refusal = host.startRemoteServer(name, timeout: timeout) { return failure(refusal) }
                // as a Mac's openRemote: up to 20 s for the window to know its server, so another name for an open
                // server answers with that window, which came forward in its place. The 20 s are the clock's: while a
                // question is up a wait can take far longer than asked, and a login waiting for the user's answer is no
                // reason to hold the reply (#588)
                var settled: String?
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(20)
                while clock.now < deadline {
                    settled = host.settledServerWindow(name)
                    if settled != nil { break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                return ControlResponse(ok: true, result: ControlResult(id: remoteWindowID(settled ?? name).uuidString))
            case .success(let origin?):
                let key = serverKey(name, origin: UUID(uuidString: origin.id))
                if let refusal = host.startOriginWindow(key, originName: origin.name) { return failure(refusal) }
                return ControlResponse(ok: true, result: ControlResult(id: remoteWindowID(key).uuidString))
            }
        }
    }

    private static func newRemoteSession(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        let create: RemoteSessionCreate
        switch RemoteSessionCreate.parse(request) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let parsed): create = parsed
        }
        switch remoteServer(create.host, command: "session.remote.new", host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let name):
            switch await host.remoteOrigin(name, requested: create.originWindow, timeout: nil) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(let origin?): return await host.newOriginSession(name, create, origin: origin)
            case .success(nil): break
            }
            guard host.remoteServers.contains(where: { $0.name == name && $0.state == .connected }) else {
                return failure("no connection to \(name)")
            }
            return await host.newRemoteSession(name, create)
        }
    }

    /// tree is the local window's, in the store's shape: its workspaces and the root, stored last, each session as it
    /// runs here. The store's selection is `active`, as a Mac window keeps its own while another is in front.
    public static func tree(_ host: NativeControlHost) -> ControlTree {
        let store = host.localStore
        let locals = Dictionary(host.localSessions.map { ($0.id.uuidString, $0) }) { first, _ in first }
        let shape = store.controlTree(paneForeground: { locals[$0.id.uuidString]?.foreground },
                                      splitPaneForeground: { locals[$0.id.uuidString]?.splitForeground }, flaggedLayout: host.flaggedLayout,
                                      // one size for every page until text viewers get their own (upstream #1486, #992)
                                      htmlZoom: host.pageZoom, viewerZoom: host.pageZoom, pageMethods: { host.pageMethods($0) })
        let workspaces = shape.workspaces.map { workspace in
            ControlWorkspaceNode(id: workspace.id, name: workspace.name, active: workspace.active, focused: workspace.focused,
                                 collapsed: workspace.collapsed, tint: workspace.tint, tintOn: workspace.tintOn, root: workspace.root,
                                 defaultDir: workspace.defaultDir, sessions: workspace.sessions.map { node in locals[node.id].map { sessionNode($0, shape: node, host: host) } ?? node })
        }
        let dashboard = host.dashboard
        var tree = ControlTree(workspaces: workspaces, idleMs: shape.idleMs, autoFollowMs: shape.autoFollowMs,
                           attentionIncludesActive: shape.attentionIncludesActive,
                           attentionNavigationAcrossWindows: shape.attentionNavigationAcrossWindows,
                           sidebarVisible: host.sidebarVisible, sidebarMode: shape.sidebarMode,
                           sidebarFlaggedLayout: shape.sidebarFlaggedLayout, flaggedOrder: shape.flaggedOrder, sidebarWidth: host.sidebarWidthPoints, workspaceFilter: shape.workspaceFilter, quickVisible: host.quickShown,
                           zoomedSurface: host.zoom.target?.controlID,
                           dashboardMembers: dashboard?.members.map(\.controlRef), dashboardHighlighted: dashboard?.highlighted?.controlRef,
                           dashboardFontSize: dashboard?.fontSize, dashboardFontMode: dashboard.map { NativeDashboard.fontModeName($0.fontMode) },
                           pickPending: host.pickController.pending?.id, askPending: host.pickController.pendingAsk?.id,
                           liveReset: host.zmxContext.liveReset, linkOpenMode: host.linkOpenMode.rawValue,
                           webPageProfile: host.webPagesShared ? "shared" : "separate",
                           sidebarDensity: host.sidebarDensity.rawValue,
                           sidebarWorkspaceWeight: host.appearance.effectiveSidebarWorkspaceWeight.rawValue, dialogStyle: host.dialogStyle.rawValue,
                           appIcon: host.appIcon.rawValue, serverUpdates: host.serverUpdates.rawValue,
                           canGoBack: host.historyTarget(forward: false) != nil, canGoForward: host.historyTarget(forward: true) != nil,
                           sidebarPanel: shape.sidebarPanel.map(wirePanel), snoozeWakeMode: shape.snoozeWakeMode,
                           activeProjection: shape.activeProjection, projections: shape.projections,
                           sidebarSelection: shape.sidebarSelection)
        tree.language = host.language ?? "system"
        return tree
    }

    /// wirePanel reports the panel's file and cwd in wire form, as every path a reply carries.
    private static func wirePanel(_ panel: ControlSidebarPanelNode) -> ControlSidebarPanelNode {
        ControlSidebarPanelNode(id: panel.id, file: panel.file.map(WirePath.toWire), cwd: panel.cwd.map(WirePath.toWire),
                                javascript: panel.javascript, height: panel.height, collapsed: panel.collapsed, title: panel.title,
                                state: panel.state, error: panel.error)
    }

    /// sessionNode is a local session as it runs here, with the store's flag, tint and companion fields.
    private static func sessionNode(_ local: Local, shape: ControlSessionNode, host: NativeControlHost) -> ControlSessionNode {
        let indicator = local.indicator
        let shown = indicator.status != .idle
        return ControlSessionNode(id: local.id.uuidString, name: local.name, cwd: WirePath.toWire(local.cwd), title: local.title, active: shape.active,
                           split: shape.split, hasSplit: shape.hasSplit, backedByZmx: local.backedByZmx,
                           splitAxis: shape.splitAxis, splitRatio: shape.splitRatio,
                           splitFocused: shape.splitFocused, overlay: shape.overlay, overlaySizePercent: shape.overlaySizePercent,
                           hud: shape.hud, ask: shape.ask, pick: shape.pick, scratch: shape.scratch, flagged: shape.flagged, ended: local.exited ? true : nil,
                           interactions: shape.interactions, commandWait: shape.commandWait, splitCommandWait: shape.splitCommandWait,
                           profile: shape.profile, foreground: shape.foreground, splitForeground: shape.splitForeground,
                           foregroundShell: shape.foregroundShell, splitForegroundShell: shape.splitForegroundShell,
                           restoreCommand: shape.restoreCommand, splitRestoreCommand: shape.splitRestoreCommand,
                           status: shown ? indicator.status.rawValue : nil, statusPane: shown ? indicator.statusPane?.rawValue : nil,
                           statusBlink: shown && indicator.blink ? true : nil, statusColor: shown ? indicator.color : nil,
                           statusShape: shown ? indicator.shape?.rawValue : nil,
                           statusChangedAt: local.statusChangedAt?.timeIntervalSince1970, statusSince: shape.statusSince,
                           activePanes: local.activePanes,
                           background: shape.background, paneBackgrounds: shape.paneBackgrounds,
                           unseen: local.unseen > 0 ? local.unseen : local.attention ? 1 : nil, fontSize: Double(host.fontPoints),
                           // one font per window, so a split pane has the window's size
                           splitFontSize: local.splitRealized ? Double(host.fontPoints) : nil,
                           surfaces: shape.surfaces, realized: shape.realized, context: local.context, remoteHost: shape.remoteHost,
                           splitCwd: shape.splitCwd, scratchCwd: shape.scratchCwd, presentation: shape.presentation,
                           presenters: shape.presenters, remoteOverlays: shape.remoteOverlays,
                           htmlOverlays: shape.htmlOverlays, hiddenOverlays: shape.hiddenOverlays, lastSelectedAt: shape.lastSelectedAt,
                           tint: shape.tint, tintOn: shape.tintOn, parent: shape.parent, collapsed: shape.collapsed, content: shape.content, info: local.info,
                           remoteSessionID: shape.remoteSessionID, followsCompanions: shape.followsCompanions, progress: shape.progress,
                           snoozedUntil: shape.snoozedUntil, snoozeEffectiveUntil: shape.snoozeEffectiveUntil, snoozeWake: shape.snoozeWake,
                           snoozeShowing: shape.snoozeShowing,
                           relayed: shape.host.flatMap { host in shape.via.map { RelayedChain(host: host, via: $0) } })
    }

    /// text is what `session.text` reads: the screen by default, every line with `all`, or the last `last` lines once
    /// trailing blank lines are dropped. Lines lose their trailing blanks, as a terminal's copy does.
    public nonisolated static func text(_ lines: [String], rows: Int, all: Bool, last: Int?) -> String {
        var trimmed = lines.map { line in String(line.reversed().drop { $0 == " " }.reversed()) }
        if !all, last == nil { trimmed = Array(trimmed.suffix(rows)) }
        while trimmed.last?.isEmpty == true { trimmed.removeLast() }
        if let last { trimmed = Array(trimmed.suffix(last)) }
        return trimmed.joined(separator: "\n")
    }
}

extension NativeControlHost {
    /// a host with no server windows of its own knows at once: the remote's own window
    public func settledServerWindow(_ key: String) -> String? { key }
    public var windowID: UUID { LocalWindow.id }
    public var agentHooks: AgentHookEngine? { nil }
    public func refreshForeground() async {}
    public var dashboardStores: [AppStore] { [localStore] }
    public var dashboardSessions: [UUID] { localSessions.map(\.id) }
    public func dashboardHasSplit(_ id: UUID) -> Bool { localStore.session(withID: id)?.hasSplit == true }
    public func openRemoteOverlay(_ id: UUID, _ open: NativeOverlay.Open) -> ControlResponse? { nil }
    public func openRemotePage(_ id: UUID, _ overlay: HtmlOverlay, sizePercent: Int?, color: String?, follow: Bool) -> ControlResponse? { nil }
    public func sidebarPanelChanged() {}
    public func reloadSidebarPanel() {}
    public var panelHosts: [NativeControlHost] { [self] }
    public var panelStore: AppStore? { localStore }
    public func panelHost(_ window: UUID) -> NativeControlHost? { nil }
}

@MainActor
extension NativeControlHost {
    /// selectSession selects `id` and scrolls its sidebar row into view, as every selection but `--no-reveal` does.
    public func selectSession(_ id: UUID) { selectSession(id, reveals: true) }

    public func followSession(_ id: UUID) { selectSession(id) }

    public func wakeForOpen(_ id: UUID) { _ = localStore.wakeForOpen(id) }

    /// historyTarget is the window's Back (`forward` false) or Forward target in `navigationOrder`, nil with none.
    public func historyTarget(forward: Bool) -> UUID? { historyPlace(forward: forward)?.id }

    /// stepHistory selects the Back or Forward target as control selects, recording no visit, then moves the history
    /// onto it; nil with none.
    @discardableResult
    public func stepHistory(forward: Bool) -> UUID? {
        guard let place = historyPlace(forward: forward) else { return nil }
        selectSession(place.id)
        navigationHistory.move(to: place.position)
        return place.id
    }

    private func historyPlace(forward: Bool) -> (id: UUID, position: Int)? {
        let valid = Set(navigationOrder)
        return forward ? navigationHistory.forwardTarget(current: selectedSession, valid: valid)
            : navigationHistory.backTarget(current: selectedSession, valid: valid)
    }
}

public extension NativeControlHost {
    func pageMethods(_: UUID) -> [String]? { nil }
    func callPage(_: PageCall) async -> PageCallOutcome { .failure(.noService, OverlayCallError.noService) }
}

extension NativeControl {
    /// maxPageCallReplyBytes bounds a page call's whole reply line, as a Mac's control server does: the page bounds the
    /// handler's value, but the envelope and its escaping can still pass the limit.
    static let maxPageCallReplyBytes = 1 << 20

    /// callPage validates a `session.overlay.call` before the page is looked up and answers every failure with a code, as
    /// `ControlDispatcher.dispatchPageCall` does.
    static func callPage(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        let call: PageCall
        switch PageCall.parse(request) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message, code: .invalidArgs)
        case .success(let parsed): call = parsed
        }
        let response: ControlResponse
        switch await host.callPage(call) {
        case .failure(let code, let message):
            response = ControlResponse(ok: false, error: message, code: code)
        case .value(let value):
            // the value was decoded from the page's JSON answer, so it always encodes again
            var result = ControlResult()
            result.value = value
            response = ControlResponse(ok: true, result: result)
        }
        guard let line = try? JSONEncoder().encode(response), line.count >= maxPageCallReplyBytes else { return response }
        return ControlResponse(ok: false, error: OverlayCallError.tooLarge(maxPageCallReplyBytes), code: .tooLarge)
    }
}
