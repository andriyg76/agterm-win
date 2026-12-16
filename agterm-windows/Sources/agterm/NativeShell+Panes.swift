import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// A local session's split and scratch, the dashboard and the quick terminal, as agterm on a Mac has them.
extension NativeShell {
    typealias Rect = NativeOverlay.Rect

    static let quickHotkey: Int32 = 1

    func local(_ id: Foundation.UUID?) -> LocalSession? { locals.first { $0.id == id } }

    /// canSplit is whether `id` takes a split and a scratch: a local session; a server session's panes are not shown here.
    func canSplit(_ id: Foundation.UUID) -> Bool { locals.contains { $0.id == id } || id == running && serverRowInView != nil }

    /// sessionArea is the terminal area beside the sidebar and between the title bar and the notice bar, which a
    /// session's panes share.
    var sessionArea: Rect {
        let content = contentSpan
        return Rect(x: sidebarWidth, y: content.top, width: max(clientRect.right - sidebarWidth, 1), height: content.bottom - content.top)
    }

    var dividerThickness: Int32 { scaled(4) }

    var viewState: NativeMenu.View {
        let session = local(selected)
        let served = serverRowInView != nil
        var view = NativeMenu.View(canSplit: (session != nil || served) && dashboard == nil,
                               hasSplit: session?.splitTerminal != nil || served && serverSplit != nil,
                               scratchShown: session?.scratchShown == true || served && serverScratchShown, quickShown: quickShown,
                               canDashboard: hasDashboardContent,
                               dashboardOpen: dashboard != nil, canToggleOverlay: selectedOverlayHidden != nil,
                               overlayShown: selectedOverlayHidden == false, sidebarVisible: settings.sidebarVisible)
        view.fullscreen = fullscreen
        view.zoomed = zoomed
        view.canZoom = activeZoomTarget.map(zoomAvailable) == true
        // a pending picker holds the selection, as on a Mac
        view.canGoBack = pickPalette == nil && historyTarget(forward: false) != nil
        view.canGoForward = pickPalette == nil && historyTarget(forward: true) != nil
        return view
    }

    /// hasDashboardContent is whether the MRU grid has a terminal session in scope to open over, the same pull
    /// `toggleDashboard` opens from; the button and Navigate ▸ Dashboard are disabled without one (umputun/agterm#1240).
    var hasDashboardContent: Bool {
        let ids = Set(locals.map(\.id))
        return NativeDashboard.mruSessions(recent: recentSessions, store: localStore, fill: true).contains(where: ids.contains)
    }

    /// enabled is whether a title bar button can act now; one that cannot stays in place, drawn dimmed.
    func enabled(_ button: TitleBar.Button) -> Bool {
        switch button {
        case .split, .scratch: viewState.canSplit
        case .overlays: viewState.canToggleOverlay
        case .dashboard: dashboard != nil || hasDashboardContent
        case .zoom: zoomed || viewState.canZoom
        case .attention: anyNeedsAttention || paletteMode == .attention
        // the runner ignores a command picked with no session, so every row would do nothing
        case .customCommands: !Keys.keymap.keymap.commands.isEmpty && selected != nil
        case .recent: !recentMenuSessions.isEmpty && pickPalette == nil
        // the dashboard takes no session step
        case .back: dashboard == nil && viewState.canGoBack
        case .forward: dashboard == nil && viewState.canGoForward
        default: true
        }
    }

    /// anyNeedsAttention is a local or server session that is not idle, which the attention indicator lists.
    var anyNeedsAttention: Bool { anySession { $0 != .idle } }

    /// anyBlocked turns the attention indicator amber, as on a Mac.
    var anyBlocked: Bool { anySession { $0 == .blocked } }

    private func anySession(_ status: (AgentStatus) -> Bool) -> Bool {
        locals.contains { status($0.indicator.status) }
            || servers.contains { $0.remote.store.workspaces.contains { $0.sessions.contains { status($0.agentIndicator.status) } } }
    }

    /// accentColor is the chrome's accent, the terminal palette's bright blue, as a COLORREF: macOS tints its update button so.
    var accentColor: UInt32 {
        let rgb = chromePalette.chromeAccent
        return (rgb & 0xFF) << 16 | (rgb & 0xFF00) | (rgb >> 16) & 0xFF
    }

    /// blockedColor is the sidebar's blocked glyph color as a COLORREF.
    var blockedColor: UInt32 {
        let rgb = settings.agentStatus.rgb(.blocked) ?? 0
        return (rgb & 0xFF) << 16 | (rgb & 0xFF00) | (rgb >> 16) & 0xFF
    }

    func buttonIsActive(_ button: TitleBar.Button) -> Bool {
        switch button {
        case .scratch: viewState.scratchShown
        case .split: local(selected)?.split?.shown == true || serverRowInView != nil && serverSplit?.shown == true
        case .overlays: selectedOverlayHidden == true
        case .dashboard: viewState.dashboardOpen
        case .quick: viewState.quickShown
        case .zoom: zoomed
        case .attention: paletteMode == .attention
        default: false
        }
    }

    /// openLink follows a Ctrl+click in session `id` as agterm-linux's `openResolvedLink` does: a web link the overlay can
    /// show, or a file a page shows, opens over the session, a refused file is revealed, and Shift reveals a file or sends
    /// a web link to the browser. A path is spelled for core first (`TerminalLink.portable`) and found on disk off the main thread.
    func openLink(_ raw: String, session id: Foundation.UUID, browser: Bool, from terminal: NativeTerminal?) {
        guard let session = local(id) else { return }
        let stored = session.stored
        let scratch = terminal != nil && terminal === session.scratch
        // a row attached from another host names that host's files, which no page here shows yet
        let origin: LinkPolicy.ClickOrigin = scratch ? .scratch(id) : stored.remoteHost != nil ? .remotePane(id) : .pane(id)
        let cwd: String? = scratch ? stored.scratchCwd
            : terminal != nil && terminal === session.splitTerminal ? stored.splitCwd ?? stored.effectiveCwd : stored.effectiveCwd
        let mode = browser ? LinkOpenMode.browser : settings.general.effectiveLinkOpenMode
        let link = TerminalLink.portable(raw), home = TerminalLink.portable(NSHomeDirectory())
        let locations = LinkPolicy.locations(for: link, origin: origin, cwd: cwd.map(TerminalLink.portable), home: home)
        guard !locations.isEmpty else {
            return openRoute(LinkPolicy.route(for: link, mode: mode, origin: origin, home: home), raw: raw, browser: browser, from: terminal)
        }
        Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                locations.first { FileManager.default.fileExists(atPath: TerminalLink.native($0.path)) }
            }.value
            let route = found.map { LinkPolicy.route(for: $0, mode: mode, origin: origin) }
                ?? LinkPolicy.route(for: link, mode: mode, origin: origin, home: home)
            // the line of the spelling that was found reaches an `open` rule as $AGT_LINE (umputun/agterm#1210)
            self?.openRoute(route, raw: raw, browser: browser, from: terminal, line: found?.line)
        }
    }

    /// openRoute carries out a local pane's route; a keymap `open` rule taking the file runs instead of its page.
    private func openRoute(_ route: LinkPolicy.Route, raw: String, browser: Bool, from terminal: NativeTerminal?, line: Int? = nil) {
        if let file = LinkPolicy.openerFile(for: route, source: .detected, intent: browser ? .browser : .normal),
           case let path = TerminalLink.native(file.path), case .success = BoundedFile.check(path: path, maxBytes: Int.max),
           let rule = Keys.keymap.keymap.opener(forFile: file.lastPathComponent) {
            runCustomCommand(rule.command, from: terminal, openerPath: path, openerLine: line)
            return
        }
        if browser, let file = route.localFile { return revealFile(file) }
        switch route {
        case .overlay(let url, let id, let percent):
            let page = HtmlOverlay(source: .url(url), navigation: true, javascript: true, persistent: true, browse: true, clicked: true)
            if !openClickedPage(id, page, sizePercent: percent) { NativeTerminal.openInBrowser(raw) }
        case .browser(let url):
            NativeTerminal.openInBrowser(url.absoluteString)
        case .image(let url, let id):
            openClickedFile(id, .image(path: TerminalLink.native(url.path)), sizePercent: nil, file: url)
        case .markdown(let url, let id, let percent):
            openClickedFile(id, .markdown(path: TerminalLink.native(url.path)), sizePercent: percent, file: url)
        case .text(let link):
            openClickedFile(link.session, .text(path: TerminalLink.native(link.url.path), line: link.line), sizePercent: link.sizePercent,
                            file: link.url, textLog: link.opensAsLog ? TextLog(tail: TextPage.defaultTail, follow: true) : nil)
        case .document(let url, let id, let percent):
            openClickedFile(id, .document(path: TerminalLink.native(url.path)), sizePercent: percent, file: url)
        case .pdf(let url, let id, let percent):
            guard case .success = PdfPage.check(path: TerminalLink.native(url.path)) else { return revealFile(url) }
            openClickedFile(id, .pdf(path: TerminalLink.native(url.path)), sizePercent: percent, file: url)
        case .reveal(let url):
            revealFile(url)
        case .selectSession(let id):
            if local(id) != nil || server(of: id) != nil { select(id, records: true) }
        case .forwardRemote, .ignore:
            break
        }
    }

    /// openClickedFile opens a clicked file's page over its session, or reveals the file when the session cannot show it.
    private func openClickedFile(_ id: Foundation.UUID, _ source: HtmlSource, sizePercent: Int?, file: URL, textLog: TextLog? = nil) {
        if !openClickedPage(id, HtmlOverlay(source: source, clicked: true, textLog: textLog), sizePercent: sizePercent) { revealFile(file) }
    }

    /// openClickedPage opens a clicked page where a Mac's click does: over a hidden clicked page, which gives way, and
    /// handed to the Mac presenting the session; false while zoom, a HUD, a program or a shown page holds the slot.
    private func openClickedPage(_ id: Foundation.UUID, _ page: HtmlOverlay, sizePercent: Int?) -> Bool {
        guard !zoomed, let session = localStore.session(withID: id) else { return false }
        if session.overlayHidden, session.htmlOverlay?.clicked == true { closeOverlay(id) }
        guard localStore.session(withID: id)?.overlayActive == false else { return false }
        if let handed = openRemotePage(id, page, sizePercent: sizePercent, color: nil, follow: false) { return handed.ok }
        openPageOverlay(id, page, sizePercent: sizePercent)
        return true
    }

    private func revealFile(_ url: URL) {
        let arguments = "/select,\"\(TerminalLink.native(url.path))\""
        _ = ShellExecuteW(window, Array("open".utf16) + [0], Array("explorer.exe".utf16) + [0], Array(arguments.utf16) + [0], nil, SW_SHOWNORMAL)
    }

    /// wirePane hands a pane's program events to its session; they find the pane by its terminal, which a swap moves.
    func wirePane(_ terminal: NativeTerminal, of id: Foundation.UUID) {
        terminal.onExit = { [unowned self, weak terminal] code in if let terminal { paneExited(id, terminal, code: code) } }
        terminal.onAttention = { [unowned self] in localAttention(id) }
        terminal.onNotification = { [unowned self] in deliver(id, title: $0, body: $1, source: .terminal) }
        terminal.onProgress = { [unowned self, weak terminal] in if let terminal { localProgress(id, terminal, $0) } }
        terminal.onNaming = { [unowned self, weak terminal] in if let terminal { localNaming(id, terminal) } }
        terminal.onFocus = { [unowned self, weak terminal] in if let terminal { paneFocused(id, terminal) } }
        terminal.onKeystroke = { [unowned self, weak terminal] in if let terminal { paneTyped(id, terminal, $0) } }
        terminal.onLink = { [unowned self, weak terminal] in openLink($0, session: id, browser: $1, from: terminal) }
        terminal.onLeadReport = { [unowned self, weak terminal] in if let terminal { reportPaneLead($0, from: terminal) } }
        terminal.onTakeLead = { [unowned self, weak terminal] in if let terminal { takePaneLead(terminal) } }
        terminal.onHeldKey = { [weak self, weak terminal] in
            guard let self, let pane = terminal.flatMap({ UUID(uuidString: $0.paneToken) }) else { return false }
            return NativeOrigin.shared.handBackHeld(pane: pane) || handBackAttachedHeld(id, pane: pane)
        }
    }

    /// paneTyped clears an agent's status by the keystroke, in the pane the terminal is now: Settings has no status
    /// reset choice yet, so it is a Mac's default, the first key.
    private func paneTyped(_ id: Foundation.UUID, _ terminal: NativeTerminal, _ keystroke: StatusKeystroke) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        let session = locals[index]
        let pane: StatusPane = terminal === session.scratch ? .scratch : terminal === session.splitTerminal ? .right : .left
        let before = session.indicator
        localStore.clearStatus(by: keystroke, pane: pane, reset: settings.agentStatus.reset, forSession: id)
        if session.indicator != before { setNeedsRebuild() }
    }

    // MARK: placement

    /// placeSessions shows the selected session's panes, its scratch over them, or the dashboard's grid, and hides the
    /// rest; overlays then go over them.
    func placeSessions() {
        guard window != nil else { return }
        if clearInvalidZoom() { return }
        let area = sessionArea
        if let dashboard {
            placeDashboard(dashboard, in: area)
        } else {
            let localInView = local(selected) != nil
            placeServerPanes(in: area, inView: !localInView)
            for session in locals {
                let inView = session.id == selected
                if inView, let surface = zoomSurface(of: session.id) {
                    let target = zoomTerminal(session.id, surface)
                    for terminal in session.terminals { placePane(terminal, area, shown: terminal === target) }
                    continue
                }
                let covered = session.scratchShown && session.scratch != nil
                let layout = PaneLayout(area: area, split: session.splitTerminal == nil ? nil : session.split, divider: dividerThickness)
                placePane(session.terminal, layout.primary, shown: inView && !covered)
                if let split = session.splitTerminal { placePane(split, layout.split, shown: inView && !covered) }
                if let scratch = session.scratch { placePane(scratch, area, shown: inView && covered) }
            }
        }
        placeOverlays()
        invalidateTitleBar()
    }

    func placePane(_ terminal: NativeTerminal, _ rect: Rect?, shown: Bool) {
        if let rect { terminal.move(x: rect.x, y: rect.y, width: rect.width, height: rect.height) }
        show(terminal, shown && rect != nil)
    }

    private func show(_ terminal: NativeTerminal, _ shown: Bool) {
        if IsWindowVisible(terminal.window) != shown { terminal.setVisible(shown) }
    }

    // MARK: split

    /// splitKey is a split key or button: over a shown scratch it hides the scratch, else it toggles the split on `axis`.
    func splitKey(_ axis: SplitAxis?) {
        guard let selected else { return }
        if let row = serverRowInView, selected == running {
            sendServerPane(row.scratchActive ? .setScratch(selected, shown: false) : .setSplit(selected, shown: !row.isSplit, axis: axis?.rawValue))
            return
        }
        guard let session = local(selected) else { return }
        if session.scratchShown {
            setScratch(selected, shown: false, command: nil)
            return
        }
        if let row = localStore.session(withID: selected) {
            let shown = !(row.isSplit && (axis == nil || axis == row.splitAxis))
            let split = ControlRequest(cmd: .sessionSplit, target: selected.uuidString, args: ControlArgs(mode: shown ? "on" : "off", axis: axis?.rawValue))
            if forwardAttached(split, row: selected, action: "Split") { return }
        }
        localStore.toggleSplit(selected, axis: axis)
        panesChanged(selected)
    }

    func focusPaneKey(split: Bool) {
        guard let selected, let row = local(selected)?.stored ?? serverRowInView, row.hasSplit else { return }
        row.splitFocused = split
        panesChanged(selected)
    }

    /// panesChanged shows the session's panes as its store session has them, starting a split's shell it lacks.
    func panesChanged(_ id: Foundation.UUID) {
        guard let session = local(id) else {
            guard id == running else { return }
            let hadFocus = hasFocus(id)
            syncServerPanes()
            rebuild()
            if hadFocus || id == selected && GetFocus() != nil { focus() }
            return
        }
        let hadFocus = hasFocus(id)
        if session.stored.hasSplit, session.splitTerminal == nil { startSplitPane(id) } else { placeSessions() }
        rebuild()
        if hadFocus || id == selected && GetFocus() != nil { focus() }
    }

    /// startSplitPane starts the shell of a split the store session has and no terminal shows yet, in its saved folder
    /// or else the primary pane's.
    func startSplitPane(_ id: Foundation.UUID) {
        guard let session = local(id) else { return }
        let stored = session.stored
        let terminal = makeTerminal()
        wirePane(terminal, of: id)
        stored.splitSurface = terminal
        // placed first, so the shell starts at its pane's grid
        placeSessions()
        // every split-creating path mints this before exposing the pane; a split saved before that rule lacks one
        if stored.splitPaneIdentity == nil {
            stored.splitPaneIdentity = UUID()
            localStore.save()
        }
        // an attached row's split attaches the remote's split daemon, never under a local daemon
        let attached = stored.remoteHost != nil
        startPane(terminal, commandLine: attached ? stored.splitInitialCommand ?? session.commandLine : session.commandLine,
                  directory: existingFolder(stored.splitCwd ?? stored.initialSplitCwd ?? session.directory),
                  environment: sessionEnvironment(id, pane: .right), paneIdentity: attached ? nil : stored.splitPaneIdentity,
                  run: attached ? nil : paneRun(stored, pane: .right))
        if attached { armAttachedPane(terminal, of: id) }
        log("native shell: split \(stored.splitAxis.rawValue) in [\(id)]")
        if dashboard != nil { dashboardSessionsChanged() }
    }

    func closeSplit(_ id: Foundation.UUID) {
        if id == running, serverRowInView?.hasSplit == true { return sendServerPane(.closeSplit(id)) }
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].splitTerminal != nil else { return }
        let hadFocus = hasFocus(id)
        localStore.closeSplit(id)
        panesLeft(id, hadFocus: hadFocus)
    }

    func swapPanes(_ id: Foundation.UUID) {
        if id == running, serverRowInView?.hasSplit == true { return sendServerPane(.swap(id)) }
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].splitTerminal != nil,
              localStore.swapPanes(id) == nil else { return }
        placeSessions()
        rebuild()
    }

    /// paneFocused follows a click into the other pane of a shown split.
    private func paneFocused(_ id: Foundation.UUID, _ terminal: NativeTerminal) {
        guard let session = local(id) else { return }
        let covered: OverlayPane? = terminal === session.splitTerminal ? .right : terminal === session.terminal ? .left : nil
        if session.stored.askCovers(covered ?? .left), covered != nil || session.stored.askPaneIdentity == nil { paneFocusedUnderAsk(id) }
        guard session.splitTerminal != nil else { return }
        let inSplit = terminal === session.splitTerminal
        guard inSplit || terminal === session.terminal, inSplit != session.stored.splitFocused else { return }
        session.stored.splitFocused = inSplit
        rebuild()
    }

    /// paneExited closes the pane whose program ended: a split or scratch goes; a primary pane with a split hands its
    /// place to the split, as a Mac promotes it; a lone primary pane stays, exited, to restart, where a Mac closes the
    /// session: Windows has no undo-close to bring it back.
    /// localProgress hands a pane's or a program overlay's OSC 9;4 report to the store, as a Mac's `wireProgress` does:
    /// dropped while `progress-style` is off, and from a terminal that no longer holds one of the session's slots.
    func localProgress(_ id: Foundation.UUID, _ terminal: NativeTerminal, _ report: ProgressReport) {
        guard TerminalAppearance.config.progressStyle, let session = localStore.session(withID: id),
              session.progressSlot(of: terminal) != nil else { return }
        localStore.reportProgress(report, token: terminal.progressToken, session: session)
    }

    private func paneExited(_ id: Foundation.UUID, _ terminal: NativeTerminal, code: Int) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        localStore.clearProgress(token: terminal.progressToken, reason: .exited)
        // a clean attach exit is the origin's daemon ending, which a respawn there brings back
        if code == 0, terminal !== locals[index].scratch, attachedPaneHeld(terminal, of: id) { return }
        closeExitedPane(id, terminal)
    }

    /// closeExitedPane closes a pane whose program ended, as `paneExited` describes.
    func closeExitedPane(_ id: Foundation.UUID, _ terminal: NativeTerminal) {
        guard let index = locals.firstIndex(where: { $0.id == id }) else { return }
        if terminal === locals[index].scratch {
            dropScratch(index)
        } else if terminal === locals[index].splitTerminal {
            closeSplit(id)
        } else if terminal === locals[index].terminal, locals[index].splitTerminal != nil {
            let hadFocus = hasFocus(id)
            localStore.closePrimaryPane(id)
            panesLeft(id, hadFocus: hadFocus)
        } else if terminal === locals[index].terminal {
            localExited(id)
        }
    }

    /// panesLeft shows what is left of a session whose pane closed.
    private func panesLeft(_ id: Foundation.UUID, hadFocus: Bool) {
        placeSessions()
        rebuild()
        if dashboard != nil { dashboardSessionsChanged() }
        if hadFocus { focus() }
    }

    private func existingFolder(_ path: String?) -> String? {
        var isFolder: ObjCBool = false
        if let path, FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue { return path }
        return ProcessInfo.processInfo.environment["USERPROFILE"]
    }

    // MARK: divider

    private func point(_ lParam: LPARAM) -> (x: Int32, y: Int32) {
        (Int32(Int16(truncatingIfNeeded: lParam)), Int32(Int16(truncatingIfNeeded: lParam >> 16)))
    }

    /// selectedLayout is the selected session's panes while its split is shown and nothing covers them.
    private var selectedLayout: (id: Foundation.UUID, split: NativeSplit, layout: PaneLayout)? {
        guard dashboard == nil, let selected else { return nil }
        if serverRowInView != nil, let split = serverSplit, split.shown, !serverScratchShown, visibleTerminal === serverOnScreen {
            return (selected, split, PaneLayout(area: sessionArea, split: split, divider: dividerThickness))
        }
        guard let session = local(selected), session.splitTerminal != nil, let split = session.split, split.shown,
              !session.scratchShown, session.overlay.map({ $0.state.hidden }) != false else { return nil }
        return (session.id, split, PaneLayout(area: sessionArea, split: split, divider: dividerThickness))
    }

    /// bodyMouseDown takes a press below the title bar: on a dashboard cell it jumps there, on a divider it starts a
    /// drag, and a double-click on one evens the split.
    func bodyMouseDown(_ lParam: LPARAM, double: Bool) -> Bool {
        let (x, y) = point(lParam)
        guard y >= titleBar.contentTop else { return false }
        if onSidebarDivider(x: x) {
            sidebarDragging = true
            SetCapture(window)
            return true
        }
        if let dashboard {
            let cells = NativeDashboard.cells(in: sessionArea, count: dashboard.members.count, gap: scaled(6), caption: scaled(22))
            if let index = NativeDashboard.cell(at: x, y, in: cells) { jump(to: dashboard.members[index]) }
            return true
        }
        guard let shown = selectedLayout, shown.layout.onDivider(x: x, y: y, slop: scaled(2)) else { return false }
        if double {
            paneRow(shown.id)?.store.applySplitRatio(NativeSplit.defaultRatio, forSession: shown.id)
            panesChanged(shown.id)
        } else {
            dragging = (shown.id, sessionArea)
            SetCapture(window)
        }
        return true
    }

    func dragDivider(_ lParam: LPARAM) -> Bool {
        if sidebarDragging {
            sidebarResizeDrag(x: point(lParam).x)
            return true
        }
        guard let dragging, let row = paneRow(dragging.id)?.row, row.hasSplit else { return false }
        let (x, y) = point(lParam)
        // saved once, when the drag ends
        row.splitRatio = PaneLayout.ratio(at: x, y, area: dragging.area, axis: row.splitAxis, divider: dividerThickness)
        placeSessions()
        return true
    }

    /// endDividerDrag applies the release point first: Windows can deliver the button-up before the move that reached it.
    func endDividerDrag(_ lParam: LPARAM) -> Bool {
        _ = dragDivider(lParam)
        if sidebarDragging {
            sidebarDragging = false
            ReleaseCapture()
            return true
        }
        guard let ended = dragging else { return false }
        dragging = nil
        ReleaseCapture()
        if let pane = paneRow(ended.id), let ratio = pane.row.splitRatio { pane.store.applySplitRatio(ratio, forSession: ended.id) }
        return true
    }

    /// onSidebarDivider is whether a child's WM_NCHITTEST point is in the sidebar divider's grab zone.
    func onSidebarDivider(screen lParam: LPARAM) -> Bool {
        var point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))
        ScreenToClient(window, &point)
        return point.y >= titleBar.contentTop && onSidebarDivider(x: point.x)
    }

    /// dividerCursor shows the resize arrows over a divider and while dragging one.
    func dividerCursor() -> Bool {
        var cursor = POINT()
        GetCursorPos(&cursor)
        ScreenToClient(window, &cursor)
        if sidebarDragging || (cursor.y >= titleBar.contentTop && onSidebarDivider(x: cursor.x)) {
            SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32644))) // IDC_SIZEWE
            return true
        }
        let axis: SplitAxis
        if let dragging, let split = local(dragging.id)?.split {
            axis = split.axis
        } else if let shown = selectedLayout, shown.layout.onDivider(x: cursor.x, y: cursor.y, slop: scaled(2)) {
            axis = shown.split.axis
        } else {
            return false
        }
        SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: axis == .leftRight ? 32644 : 32645))) // IDC_SIZEWE, IDC_SIZENS
        return true
    }

    // MARK: scratch

    /// setScratch shows or hides the session's scratch, starting its shell in the session's folder, or `command` beside the
    /// session as an overlay's runs, when it has none; a `command` replaces a running one.
    func setScratch(_ id: Foundation.UUID, shown: Bool, command: String?) {
        if id == running, serverRowInView != nil { return sendServerPane(.setScratch(id, shown: shown, command: command)) }
        guard let session = local(id) else { return }
        let hadFocus = hasFocus(id)
        let stored = session.stored
        let wasShown = stored.scratchActive
        if command != nil, session.scratch != nil { localStore.replaceScratch(id, emitVisibility: false) }
        if stored.scratchActive != shown { localStore.toggleScratch(id, emitVisibility: shown != wasShown) }
        if shown, session.scratch == nil {
            let terminal = makeTerminal()
            wirePane(terminal, of: id)
            stored.scratchSurface = terminal
            stored.scratchCwd = session.directory
            placeSessions()
            if let command {
                let launch = NativeOverlay.launch(command, sessionCommandLine: session.commandLine, cwd: nil, directory: session.directory)
                terminal.start(launch.commandLine, directory: existingFolder(launch.directory),
                               environment: sessionEnvironment(id, pane: .scratch))
            } else {
                terminal.start(ShellIntegration.commandLine(session.commandLine), directory: existingFolder(session.directory),
                               environment: ShellIntegration.environment(for: session.commandLine, merging: sessionEnvironment(id, pane: .scratch)))
            }
            log("native shell: scratch in [\(id)]")
        } else {
            placeSessions()
        }
        if hadFocus || id == selected && GetFocus() != nil { focus() }
    }

    private func dropScratch(_ index: Int) {
        let id = locals[index].id
        guard locals[index].scratch != nil else { return }
        let hadFocus = hasFocus(id)
        localStore.closeScratch(id)
        placeSessions()
        if hadFocus { focus() }
    }

    // MARK: dashboard

    /// toggleDashboard opens the grid on the most recently used local terminal sessions in the navigation scope (the
    /// flagged view, the workspace filter), the cell font scaled to it, or closes it; with none in scope it does nothing.
    func toggleDashboard() {
        if dashboard != nil {
            closeDashboard()
            return
        }
        let ids = Set(locals.map(\.id))
        let ordered = NativeDashboard.mruSessions(recent: recentSessions, store: localStore, fill: true).filter(ids.contains)
        let members = NativeDashboard.members(for: ordered.map { .init(session: $0, pane: nil) }, hasSplit: { local($0)?.splitTerminal != nil }).members
        guard !members.isEmpty else { return }
        openDashboard(members, fontMode: .auto)
    }

    func openDashboard(_ members: [DashboardMember], fontMode: DashboardFontMode) {
        zoom.clear()
        if dashboard != nil { closeDashboard(refocus: false) }
        quick?.hide()
        let inView = local(selected).map { DashboardMember(session: $0.id, surface: $0.split?.focused == true && $0.splitTerminal != nil ? .split : .primary) }
        let size = fontMode.appliedFontSize(memberCount: members.count, base: Double(terminalPoints))
        dashboard = NativeControl.Dashboard(members: members, highlighted: inView.flatMap { members.contains($0) ? $0 : nil } ?? members.first,
                                            fontMode: fontMode, fontSize: size)
        if let size { members.compactMap(memberTerminal).forEach { $0.setFontSize(Float(size)) } }
        let instance = GetModuleHandleW(nil)
        captions = members.map { _ in
            CreateWindowExW(0, Array("STATIC".utf16) + [0], nil, DWORD(WS_CHILD) | DWORD(SS_LEFT) | DWORD(SS_CENTERIMAGE) | DWORD(SS_ENDELLIPSIS),
                            0, 0, 1, 1, window, nil, instance, nil)
        }.compactMap { $0 }
        captions.forEach { SendMessageW($0, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: captionFont))), 0) }
        log("native shell: dashboard of \(members.count) pane(s)")
        placeSessions()
        focus()
    }

    func closeDashboard() { closeDashboard(refocus: true) }

    func closeDashboard(refocus: Bool) {
        guard let open = dashboard else { return }
        dashboard = nil
        if open.fontSize != nil { open.members.compactMap(memberTerminal).forEach { $0.setFontSize(terminalPoints) } }
        captions.forEach { DestroyWindow($0) }
        captions = []
        placeSessions()
        if refocus { focus() }
    }

    /// dashboardSessionsChanged drops the cells whose pane is gone, and closes a grid left with none.
    func dashboardSessionsChanged() {
        guard let open = dashboard else { return }
        let survivors = open.members.filter { memberTerminal($0) != nil }
        guard survivors != open.members else { return }
        closeDashboard(refocus: false)
        if !survivors.isEmpty { openDashboard(survivors, fontMode: open.fontMode) }
    }

    private func memberTerminal(_ member: DashboardMember) -> NativeTerminal? {
        local(member.session)?.pane(member.surface == .split ? .split : .primary)
    }

    private func placeDashboard(_ dashboard: NativeControl.Dashboard, in area: Rect) {
        let shown = Set(dashboard.members.compactMap { memberTerminal($0).map(ObjectIdentifier.init) })
        for terminal in terminalsShown where !shown.contains(ObjectIdentifier(terminal)) { show(terminal, false) }
        let cells = NativeDashboard.cells(in: area, count: dashboard.members.count, gap: scaled(6), caption: scaled(22))
        for (index, member) in dashboard.members.enumerated() where cells.indices.contains(index) {
            guard let terminal = memberTerminal(member) else { continue }
            placePane(terminal, cells[index].terminal, shown: true)
            guard captions.indices.contains(index), let session = local(member.session) else { continue }
            let strip = cells[index].caption
            let text = " " + NativeDashboard.caption(name: session.name, member: member, split: session.splitTerminal == nil ? nil : session.split?.axis)
            SetWindowTextW(captions[index], Array(text.utf16) + [0])
            MoveWindow(captions[index], strip.x, strip.y, strip.width, strip.height, true)
            ShowWindow(captions[index], SW_SHOW)
            InvalidateRect(captions[index], nil, true)
        }
    }

    /// dashboardKey answers a key while the grid has the keyboard: arrows move the highlight, Enter jumps, Esc closes,
    /// and the keymap's chords run their commands.
    func dashboardKey(_ key: Int32) -> Bool {
        guard var open = dashboard else { return false }
        let direction: DashboardLayout.Direction? = switch key {
        case VK_LEFT: .left
        case VK_RIGHT: .right
        case VK_UP: .up
        case VK_DOWN: .down
        default: nil
        }
        if let direction, let highlighted = open.highlighted, let from = open.members.firstIndex(of: highlighted) {
            let (columns, _) = DashboardLayout.grid(count: open.members.count)
            open.highlighted = open.members[DashboardLayout.move(from: from, direction: direction, cols: columns, count: open.members.count)]
            dashboard = open
            captions.forEach { InvalidateRect($0, nil, true) }
            return true
        }
        switch key {
        case VK_RETURN:
            if let highlighted = open.highlighted { jump(to: highlighted) }
            return true
        case VK_ESCAPE:
            closeDashboard()
            return true
        default:
            guard let chord = Keys.chord(virtualKey: key) else { return false }
            if let command = WindowsKeymap.fixedWindowCommand(for: chord) {
                windowCommand(command)
                return true
            }
            switch Keys.keymap.press(chord) {
            case .command(let command):
                windowCommand(command)
                return true
            case .custom(let command):
                runCustomCommand(command, sessionless: true)
                return true
            case .consumed: return true
            case .pass: return false
            }
        }
    }

    /// jump closes the grid into `member`'s session with that pane focused.
    private func jump(to member: DashboardMember) {
        closeDashboard(refocus: false)
        select(member.session, records: true)
        if let session = local(member.session), session.stored.hasSplit {
            session.stored.splitFocused = member.surface == .split
            panesChanged(member.session)
        }
        focus()
    }

    // MARK: quick terminal

    var quickShown: Bool { quick?.shown ?? false }

    /// toggleQuick is the quick terminal's key, button and global hotkey: a person's summon, dismissed by clicking away.
    func toggleQuick() {
        if quickShown {
            quick?.hide()
            return
        }
        // the click on the button that toggles it is what just took the keyboard from it
        if let quick, Date().timeIntervalSince(quick.resignedAt) < 0.4 { return }
        showQuick(pinned: false)
    }

    func showQuick(pinned: Bool) {
        // one panel serves every window; its keys reach the window in front
        if quick == nil {
            let made = QuickWindow(points: { TerminalAppearance.points(NativeApp.settings.fontPoints) },
                                   sizePercent: { NativeApp.settings.interface.quickSizePercent },
                                   configure: { terminal in
                terminal.onWindowCommand = { command in
                    if command == .quickTerminal || command == .closeSession { NativeApp.quick?.hide() } else { NativeApp.front?.windowCommand(command) }
                }
                terminal.onFontSize = { NativeApp.front?.setFontSize($0) }
                terminal.onAttention = nil
            }, start: { terminal in NativeApp.front?.startQuickShell(terminal) })
            made.onVisibility = { NativeApp.shells.forEach { $0.invalidateTitleBar() } }
            quick = made
        }
        quick?.show(pinned: pinned)
    }

    /// startQuickShell runs the default profile in the selected local session's folder, else the user's home.
    func startQuickShell(_ terminal: NativeTerminal) {
        let commandLine = quickProfileCommandLine ?? "cmd.exe"
        var environment = ProcessInfo.processInfo.environment.merging(
            SurfaceEnvironment.quickTerminal(socketPath: socketPath, programVersion: version)) { $1 }
        terminal.start(ShellIntegration.commandLine(commandLine), directory: existingFolder(local(selected)?.directory),
                       environment: ShellIntegration.environment(for: commandLine, merging: environment))
        log("native shell: quick terminal started")
    }

    /// userStarted holds the sessions New Session just made, whose launch HUD shows at once rather than after a glance.
    static var userStarted: Set<Foundation.UUID> = []

    /// armLaunchHud shows a progress panel over session `id` while `terminal`'s program starts, counting the seconds it
    /// has waited, and an error panel when it fails. A restored or attached session's start shows it only past 0.2 s.
    func armLaunchHud(_ id: Foundation.UUID, _ terminal: NativeTerminal, name: String) {
        let delay: UInt64 = Self.userStarted.remove(id) == nil ? 200_000_000 : 0
        guard terminal.launching else { return }
        let hud = NativeRemoteAttachHud(host: self, session: id, action: name) { [weak self] in self?.present(.notice($0)) }
        let began = Date()
        let shown = Task { @MainActor [weak terminal] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            while !Task.isCancelled, terminal?.launching == true {
                let waited = Int(Date().timeIntervalSince(began))
                hud.progress(waited < 1 ? "starting…" : "starting… \(waited) s")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        terminal.onLaunched = { failure in
            shown.cancel()
            if let failure { hud.fail(failure) } else { hud.close() }
        }
    }
}
