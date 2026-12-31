import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// A local session's split and scratch, the dashboard and the quick terminal, as agterm on a Mac has them.
extension NativeShell {
    /// wslAgtermctl is the agtermctl a local WSL pane hands its agents, nil while Settings ▸ System keeps them on
    /// agterm-server in WSL (#890).
    var wslAgtermctl: String? { settings.general.wslAgentTarget == true ? SettingsWindow.phoneRedeemer : nil }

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
        view.canReloadPage = pageReloadTarget != nil
        view.zoomed = zoomed
        view.canZoom = activeZoomTarget.map(zoomAvailable) == true
        // a pending picker holds the selection, as on a Mac
        view.canGoBack = pickPalette == nil && historyTarget(forward: false) != nil
        view.canGoForward = pickPalette == nil && historyTarget(forward: true) != nil
        view.attentionAcrossWindows = settings.agentStatus.acrossWindows && NativeApp.shells.count > 1
        view.hasSnoozed = !NativeShell.snoozedRows.isEmpty
        return view
    }

    /// hasDashboardContent is whether the MRU grid has a terminal session in scope to open over, the same pull
    /// `toggleDashboard` opens from; the button and Navigate ▸ Dashboard are disabled without one (umputun/agterm#1240).
    var hasDashboardContent: Bool {
        !dashboardMRU.isEmpty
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
        case .snoozed: !NativeShell.snoozedRows.isEmpty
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
        case .quick: viewState.quickShown
        case .zoom: zoomed
        case .attention: paletteMode == .attention
        // the open dashboard's button is its exit, not a lit toggle
        default: false
        }
    }

    /// openLink follows a Ctrl+click in session `id` as agterm-linux's `openResolvedLink` does: a web link the overlay can
    /// show, or a file a page shows, opens over the session, a refused file is revealed, and Shift reveals a file or sends
    /// a web link to the browser. A path is spelled for core first (`TerminalLink.portable`) and found on disk off the main thread.
    func openLink(_ raw: String, session id: Foundation.UUID, browser: Bool, from terminal: NativeTerminal?) {
        guard let session = local(id) else { return }
        // an `ssh://` link opens a session running ssh, whatever opens web links (#909)
        if let link = SshLink.parse(raw) { return openSshLink(link) }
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
            return openRoute(LinkPolicy.route(for: link, mode: mode, origin: origin, home: home), origin: origin, raw: raw, browser: browser,
                             from: terminal)
        }
        Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                locations.first { FileManager.default.fileExists(atPath: TerminalLink.native($0.path)) }
            }.value
            let route = found.map { LinkPolicy.route(for: $0, mode: mode, origin: origin) }
                ?? LinkPolicy.route(for: link, mode: mode, origin: origin, home: home)
            // the line of the spelling that was found reaches an `open` rule as $AGT_LINE (umputun/agterm#1210)
            self?.openRoute(route, origin: origin, raw: raw, browser: browser, from: terminal, line: found?.line)
        }
    }

    /// openHudLink follows a Ctrl+click on a link a HUD shows, local or server, as a Mac's does from a HUD: a web link goes
    /// to the browser whatever the link-open setting, a file found here is revealed, and a session link does nothing.
    func openHudLink(_ raw: String, local: Bool) {
        let link = TerminalLink.portable(raw), home = TerminalLink.portable(NSHomeDirectory())
        // a server session's HUD names the server's files, never this PC's, however alike their paths
        let locations = local ? LinkPolicy.locations(for: link, origin: .hud, cwd: nil, home: home) : []
        if locations.isEmpty {
            switch LinkPolicy.route(for: link, mode: .browser, origin: .hud, home: home) {
            case .browser(let url): return NativeTerminal.openInBrowser(url.absoluteString)
            case .reveal(let url) where local: return revealHudFile([TerminalLink.native(url.path)], raw: raw)
            case .reveal:
                MessageBeep(UINT(MB_OK))
                return
            default: return log(.warn, "native shell: a HUD's link \(raw) opens nothing")
            }
        }
        revealHudFile(locations.map { TerminalLink.native($0.path) }, raw: raw)
    }

    /// revealHudFile reveals the first of `paths` that exists; a server session's HUD names the server's files, which
    /// are not here.
    private func revealHudFile(_ paths: [String], raw: String) {
        Task { @MainActor [weak self] in
            let found = await Task.detached(priority: .userInitiated) { paths.first { FileManager.default.fileExists(atPath: $0) } }.value
            guard let found else {
                log(.warn, "native shell: a HUD's link \(raw) names no file here")
                MessageBeep(UINT(MB_OK))
                return
            }
            self?.revealFile(URL(fileURLWithPath: found))
        }
    }

    /// openRoute carries out a local pane's route. A keymap `open` rule naming the file runs instead, on any regular file a
    /// page shows or not (upstream #1465), and a symlink only when the rule also names the file it ends at.
    private func openRoute(_ route: LinkPolicy.Route, origin: LinkPolicy.ClickOrigin, raw: String, browser: Bool,
                           from terminal: NativeTerminal?, line: Int? = nil) {
        if let file = LinkPolicy.openerFile(for: route, origin: origin, source: .detected, intent: browser ? .browser : .normal),
           let rule = Keys.keymap.keymap.opener(forFile: file.lastPathComponent) {
            let path = TerminalLink.native(file.path)
            Task { @MainActor [weak self, weak terminal] in
                let takes = await Task.detached(priority: .userInitiated) {
                    guard case .success = BoundedFile.check(path: path, maxBytes: Int.max) else { return false }
                    return rule.takesTarget(ofPath: path)
                }.value
                guard let self else { return }
                guard takes else { return showRoute(route, raw: raw, browser: browser) }
                runCustomCommand(rule.command, from: terminal, openerPath: path, openerLine: line)
            }
            return
        }
        showRoute(route, raw: raw, browser: browser)
    }

    /// showRoute opens a clicked route's page, or the browser, or reveals the file.
    private func showRoute(_ route: LinkPolicy.Route, raw: String, browser: Bool) {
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
        terminal.onUserInput = { [unowned self] in paneKeyed(id, $0) }
        terminal.onLink = { [unowned self, weak terminal] in openLink($0, session: id, browser: $1, from: terminal) }
        terminal.sessionName = { [unowned self] in sessionName($0) }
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

    /// paneKeyed lowers the session's unseen count by Settings ▸ Notifications ▸ Badge reset (agtermCore `BadgeReset`), as a
    /// Mac's pane input does for a key, never for `session.type`; the session's banners stay.
    private func paneKeyed(_ id: Foundation.UUID, _ keystroke: StatusKeystroke) {
        if localStore.clearUnseen(by: keystroke, reset: settings.notifications.effectiveBadgeReset, forSession: id) { setNeedsRebuild() }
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
            if forwardAttached(split, row: selected, action: L10n.t("shell.action.split")) { return }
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

    func closePrimaryPane(_ id: Foundation.UUID) {
        guard let index = locals.firstIndex(where: { $0.id == id }), locals[index].splitTerminal != nil else { return }
        let hadFocus = hasFocus(id)
        dashboardSplitPromoted(id)
        guard localStore.closePane(id, identity: locals[index].stored.paneIdentity) else { return }
        panesLeft(id, hadFocus: hadFocus)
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
        applyPaneMute()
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
        if terminal !== locals[index].scratch, let pane = UUID(uuidString: terminal.paneToken) {
            let listed = { [weak self] in
                guard let store = self?.localStore else { return false }
                return store.session(withID: id)?.remotePresentation?.binding.daemon(forLocalPane: pane) != nil
                    && !store.canCloseRemovedRemotePane(pane, forSession: id)
            }
            if retryGoneAttach(terminal, code: code, listed: listed, end: { [weak self, weak terminal] in
                if let terminal { self?.closeExitedPane(id, terminal) }
            }) { return }
        }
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
            dashboardSplitPromoted(id)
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

    func existingFolder(_ path: String?) -> String? {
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
        if onSidebarPanelEdge(x: x, y: y) {
            sidebarPanelDragging = true
            beginSidebarPanelDrag(y: y)
            SetCapture(window)
            return true
        }
        if onSidebarDivider(x: x) {
            sidebarDragging = true
            SetCapture(window)
            return true
        }
        if dashboard != nil {
            dashboardClick(x: x, y: y)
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
        if sidebarPanelDragging {
            sidebarPanelResizeDrag(y: point(lParam).y, ended: false)
            return true
        }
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
        if sidebarPanelDragging {
            sidebarPanelDragging = false
            ReleaseCapture()
            sidebarPanelResizeDrag(y: point(lParam).y, ended: true)
            sidebarPanelDragOrigin = nil
            return true
        }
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
        if sidebarPanelDragging || onSidebarPanelEdge(x: cursor.x, y: cursor.y) {
            SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32645))) // IDC_SIZENS
            return true
        }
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
                               environment: ShellIntegration.environment(for: session.commandLine, merging: sessionEnvironment(id, pane: .scratch),
                                                                         agtermctl: wslAgtermctl))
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
                       environment: ShellIntegration.environment(for: commandLine, merging: environment, agtermctl: wslAgtermctl))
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
                hud.progress(waited < 1 ? L10n.t("shell.starting") : L10n.t("shell.startingFor", ["seconds": "\(waited)"]))
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        terminal.onLaunched = { failure in
            shown.cancel()
            if let failure { hud.fail(failure) } else { hud.close() }
        }
    }
}
