import Foundation
import WinSDK
import AgtermWinKit
import agtermCore

/// ServerPanes is what a server session's split and scratch terminals attached, nil while one shows nothing.
struct ServerPanes {
    var split: String?
    var scratch: String?
}

/// ServerDeckEntry is one server session's terminals in this window. Every server session keeps its own attached, as a
/// Mac's remote window mounts every session in its deck, so `session type` and `session text` reach one out of view.
/// The entry with no session is what the window shows while no server session is in view.
final class ServerDeckEntry {
    let session: Foundation.UUID?
    let primary: NativeTerminal
    let split: NativeTerminal
    let scratch: NativeTerminal
    var panes = ServerPanes()
    /// launch is what `primary` was last given, so a session that ends or comes back is shown again.
    var launch: SessionSidebar.Launch?

    init(session: Foundation.UUID?, primary: NativeTerminal, split: NativeTerminal, scratch: NativeTerminal) {
        self.session = session
        self.primary = primary
        self.split = split
        self.scratch = scratch
    }

    var terminals: [NativeTerminal] { [primary, split, scratch] }
}

/// A server session shows the panes a local session does. Its catalog row carries the attach for each one, in
/// `splitInitialCommand` and `scratchCommand`, and the terminals follow the row the way agterm-linux's remote catalog
/// does. Axis, visibility and the scratch are the server's, while ratio and focus belong to this viewer.
extension NativeShell {
    /// makeServerDeckEntry makes session `id`'s terminals, or the idle ones for nil.
    func makeServerDeckEntry(_ id: Foundation.UUID?) -> ServerDeckEntry {
        let entry = ServerDeckEntry(session: id, primary: makeServerTerminal(.left, of: id), split: makeServerTerminal(.right, of: id),
                                    scratch: makeServerTerminal(nil, of: id))
        // a terminal is created visible; an entry shows only once placeServerPanes puts it in view
        entry.terminals.forEach { $0.setVisible(false) }
        return entry
    }

    /// enableServerDeck enables the in-view entry's terminals as `enabled` says and disables every other entry's, so no
    /// state set while another entry was in view outlives it.
    func enableServerDeck(_ enabled: Bool) {
        let inView = inViewDeck
        for entry in [idleDeck!] + Array(serverDeck.values) {
            for terminal in entry.terminals { EnableWindow(terminal.window, entry === inView && enabled) }
        }
    }

    /// makeServerTerminal is one of session `id`'s terminals; `pane` names what its keys and title report, and a scratch
    /// reports no title.
    private func makeServerTerminal(_ pane: StatusPane?, of id: Foundation.UUID?) -> NativeTerminal {
        let terminal = makeTerminal()
        guard let id else { return terminal }
        terminal.loginGate = { [unowned self] in server(of: id)?.remote.logins }
        if pane == .left || pane == .right { terminal.loginPane = RestartLogins.Pane(session: id, pane: pane?.rawValue ?? "") }
        terminal.loginReportsRole = pane != nil
        // OSC 9/777 of the pane it attaches; the server sends only `notify` through its stream
        terminal.onNotification = { [unowned self] title, body in deliver(id, title: title, body: body, source: .terminal) }
        terminal.onProgress = { [unowned self] in serverProgress($0, pane: pane, of: id) }
        // the store forwards the clear to the server, as a Mac's bridged row does
        terminal.onKeystroke = { [unowned self] keystroke in
            guard let store = server(of: id)?.remote.store, let session = store.session(withID: id) else { return }
            let before = session.agentIndicator
            store.clearStatus(by: keystroke, pane: pane ?? .scratch, reset: settings.agentStatus.reset, forSession: id)
            if session.agentIndicator != before { setNeedsRebuild() }
        }
        // this window counts a server row's unseen notifications itself, and a key lowers that count as Badge reset says
        terminal.onUserInput = { [unowned self] keystroke in
            guard BadgeReset.clears(unseen: serverUnseen[id] ?? 0, keystroke: keystroke, reset: settings.notifications.effectiveBadgeReset) else { return }
            serverUnseen[id] = nil
            setNeedsRebuild()
        }
        terminal.onLink = { [unowned self, unowned terminal] raw, shift in openServerLink(raw, shift: shift, pane: pane, of: id, terminal: terminal) }
        terminal.onSaveLink = { [unowned self] raw in saveServerLink(raw, pane: pane, of: id) }
        terminal.sessionName = { [unowned self] in sessionName($0) }
        terminal.onHeldKey = { [unowned self] in pane.map { handBackServerHeld(id, pane: $0) } ?? false }
        if pane == .left || pane == .right {
            // the pane's zmx client reports its role, and taking the lead attaches the same daemon again
            terminal.onLeadReport = { [unowned self, unowned terminal] in reportPaneLead($0, from: terminal) }
            terminal.onTakeLead = { [unowned self, unowned terminal] in takePaneLead(terminal) }
            terminal.reattach = { [unowned self, unowned terminal] lead in reattachServerPane(terminal, of: id, lead: lead) }
            // a clean attach exit is the daemon ending, which a restart on the server follows with a respawn
            terminal.onExit = { [unowned self, unowned terminal] code in
                let listed = { [weak self, weak terminal] in
                    guard let self, let terminal else { return false }
                    return leadPane(of: terminal).flatMap { self.server(of: id)?.remote.listedPane($0.pane, of: id) } != nil
                }
                let end = { [weak self, weak terminal] in if let terminal { self?.serverPaneEnded(terminal, of: id, code: code) } }
                if retryGoneAttach(terminal, code: code, listed: listed, end: end) { return }
                guard code == 0 else { return end() }
                guard let (pane, _) = leadPane(of: terminal), RemoteRespawnBook.shared.held(pane: pane, session: id) else { return }
                log("native shell: server pane \(pane) of [\(id)] attaches its respawned shell")
                terminal.reattach?(ZmxLeadAttachment(claim: false))
            }
        }
        if pane == nil {
            terminal.onExit = { [unowned self, unowned terminal] code in serverPaneEnded(terminal, of: id, code: code) }
        }
        if let pane, let named = CommandContext.Pane(rawValue: pane.rawValue) {
            terminal.onNaming = { [unowned self, unowned terminal] in serverNaming(id, terminal, pane: named) }
            terminal.onFocus = { [unowned self, unowned terminal] in serverPaneFocused(terminal, of: id) }
        }
        return terminal
    }

    /// openServerLink sends a path clicked in a server pane to the server, which opens the page from its own files and
    /// hands it here, as a Mac forwards a remote pane's click (`ForwardedClick`); a web link opens in the browser, and
    /// Shift cannot reveal a server's file here. A refused click beeps, as a Mac's does when its notice cannot show.
    private func openServerLink(_ raw: String, shift: Bool, pane: StatusPane?, of id: Foundation.UUID, terminal: NativeTerminal) {
        // an `ssh://` link opens a session running ssh from this PC, as a local pane's does (#909)
        if let link = SshLink.parse(raw) { return openSshLink(link) }
        let mode = shift ? LinkOpenMode.browser : settings.general.effectiveLinkOpenMode
        switch LinkPolicy.route(for: raw, mode: mode, origin: .remotePane(id)) {
        case .browser(let url), .overlay(let url, _, _):
            NativeTerminal.openInBrowser(url.absoluteString)
        case .forwardRemote(let path, let session):
            guard !shift, let server = server(of: session), case let (row, _)? = serverRow(session) else {
                MessageBeep(UINT(MB_OK))
                return
            }
            let identity: Foundation.UUID? = switch pane {
            case .left: row.paneIdentity
            case .right: row.splitPaneIdentity
            case .scratch, nil: row.originScratch ?? row.scratchClientIdentity
            }
            let click = RemoteLinkClick(raw: path, session: session, pane: identity, mode: mode)
            // an `open` rule may take the file, which comes here as a copy (upstream #1465)
            let book = Keys.keymap.keymap.openers.isEmpty ? nil : bookOpener(raw: path, session: session, terminal: terminal)
            if let refusal = server.remote.forwardLinkClick(click, hidden: zoomed || row.hudActive, book: book) {
                log(.warn, "native shell: a click on server session [\(session)] was not forwarded: \(refusal.rawValue)")
                MessageBeep(UINT(MB_OK))
            }
        case .selectSession(let session):
            if local(session) != nil || server(of: session) != nil { select(session, records: true) }
        default:
            break
        }
    }

    /// serverProgress hands a server pane's OSC 9;4 report to the store mirroring its row, keyed by the pane identity,
    /// which a row without a surface resolves to its slot; dropped while `progress-style` is off.
    private func serverProgress(_ report: ProgressReport, pane: StatusPane?, of id: Foundation.UUID) {
        guard TerminalAppearance.config.progressStyle, case let (row, store)? = serverRow(id) else { return }
        let identity: Foundation.UUID? = switch pane {
        case .left: row.paneIdentity
        case .right: row.splitPaneIdentity
        case .scratch, nil: row.scratchClientIdentity
        }
        guard let identity else { return }
        store.reportProgress(report, token: identity.uuidString, session: row)
    }

    /// inViewDeck is the running session's entry, else the idle one.
    var inViewDeck: ServerDeckEntry { running.flatMap { serverDeck[$0] } ?? idleDeck }

    var remoteTerminal: NativeTerminal { inViewDeck.primary }
    var remoteSplitTerminal: NativeTerminal { inViewDeck.split }
    var remoteScratchTerminal: NativeTerminal { inViewDeck.scratch }

    /// serverDeckTerminals are every server session's terminals, the idle ones included.
    var serverDeckTerminals: [NativeTerminal] { idleDeck.terminals + serverDeck.values.flatMap(\.terminals) }

    /// serverRow is server session `id`'s catalog row and the store that mirrors it.
    func serverRow(_ id: Foundation.UUID) -> (row: Session, store: AppStore)? {
        guard let store = server(of: id)?.remote.store, let row = store.session(withID: id) else { return nil }
        return (row, store)
    }

    /// runningRow is the running session's catalog row and the store that mirrors it.
    var runningRow: (row: Session, store: AppStore)? { running.flatMap(serverRow) }

    /// paneRow is the row behind session `id`'s panes here and its store: a local session's, or the running server row.
    func paneRow(_ id: Foundation.UUID) -> (row: Session, store: AppStore)? {
        if let session = local(id) { return (session.stored, localStore) }
        return id == running ? runningRow : nil
    }

    /// serverRowInView is the running row while its session is the one selected.
    var serverRowInView: Session? { selected == running && local(selected) == nil ? runningRow?.row : nil }

    /// sendServerPane sends a pane key's operation to the server; the row change it makes comes back through the catalog.
    func sendServerPane(_ operation: RemoteOperation) {
        guard let running else { return }
        Task { _ = await perform(operation, on: running) }
    }

    /// serverSplit(of:) is server session `id`'s split while its terminal attached one.
    func serverSplit(of id: Foundation.UUID) -> NativeSplit? {
        guard let row = serverRow(id)?.row, row.hasSplit, serverDeck[id]?.panes.split != nil else { return nil }
        return NativeSplit(axis: row.splitAxis, ratio: row.splitRatio ?? NativeSplit.defaultRatio, shown: row.isSplit, focused: row.splitFocused)
    }

    func serverScratchShown(of id: Foundation.UUID) -> Bool {
        serverRow(id)?.row.scratchActive == true && serverDeck[id]?.panes.scratch != nil
    }

    /// serverOnScreen(of:) is the pane server session `id` shows: a shown scratch, else the focused pane.
    func serverOnScreen(of id: Foundation.UUID) -> NativeTerminal? {
        serverPane(NativePane.onScreen(split: serverSplit(of: id), scratchShown: serverScratchShown(of: id)), of: id) ?? serverDeck[id]?.primary
    }

    func serverPane(_ pane: NativePane, of id: Foundation.UUID) -> NativeTerminal? {
        guard let entry = serverDeck[id] else { return nil }
        switch pane {
        case .primary: return entry.primary
        case .split: return entry.panes.split == nil ? nil : entry.split
        case .scratch: return entry.panes.scratch == nil ? nil : entry.scratch
        }
    }

    /// serverSplit is the running row's split while its terminal attached one.
    var serverSplit: NativeSplit? { running.flatMap(serverSplit(of:)) }

    var serverScratchShown: Bool { running.map(serverScratchShown(of:)) ?? false }

    /// serverOnScreen is the running session's pane in view.
    var serverOnScreen: NativeTerminal { running.flatMap(serverOnScreen(of:)) ?? remoteTerminal }

    func serverPane(_ pane: NativePane) -> NativeTerminal? { running.flatMap { serverPane(pane, of: $0) } }

    /// syncServerPanes gives every server session in this window its terminals, attaches, re-attaches or drops each
    /// one's panes to match its row, drops the terminals of rows gone, then lays them out.
    func syncServerPanes() {
        var rows: [Foundation.UUID: (row: Session, label: String)] = [:]
        for server in servers {
            for row in server.remote.store.workspaces.flatMap(\.sessions) { rows[row.id] = (row, server.label) }
        }
        for (id, entry) in serverDeck where rows[id] == nil {
            entry.terminals.forEach { $0.teardown() }
            serverDeck[id] = nil
        }
        var placed = true
        for (id, found) in rows {
            if serverDeck[id] == nil {
                serverDeck[id] = makeServerDeckEntry(id)
                placed = false
            }
            if found.row.hasSplit, found.row.splitInitialCommand != serverDeck[id]?.panes.split { placed = false }
        }
        // placed first, as local panes are, so each pane's console starts at its grid: a resize sent while its first
        // program is still connecting can be lost on Windows Server 2025, leaving the console wider than the pane (#766)
        if !placed { placeSessions() }
        for (id, found) in rows {
            guard let entry = serverDeck[id] else { continue }
            // the server promoted the split: the primary now attaches to what the split did
            if !found.row.hasSplit, let split = entry.panes.split,
               case .command(split) = SessionSidebar.launch(for: found.row, hostLabel: found.label) { dashboardSplitPromoted(id) }
            syncServerPanes(of: found.row, hostLabel: found.label, in: entry)
        }
        // a card whose session or split went away leaves the grid
        if dashboard != nil { dashboardSessionsChanged() }
        placeSessions()
    }

    private func syncServerPanes(of row: Session, hostLabel: String, in entry: ServerDeckEntry) {
        attachServerPrimary(row, hostLabel: hostLabel, in: entry)
        let split = row.hasSplit ? row.splitInitialCommand : nil
        if let split, split != entry.panes.split, let identity = row.splitPaneIdentity {
            RemoteRespawnBook.shared.attachStarted(pane: identity, session: row.id)
            serverAttachStarted(identity, entry.split)
        }
        attach(entry.split, split, &entry.panes.split)
        // a hidden scratch keeps its attach, and the row names it again only once its daemon changes
        let scratch = row.scratchDaemon == nil ? nil : row.scratchCommand ?? entry.panes.scratch
        if scratch != nil, scratch != entry.panes.scratch { serverAttachStarted(row.scratchDaemon?.identity, entry.scratch) }
        attach(entry.scratch, scratch, &entry.panes.scratch)
    }

    /// applyServerRespawns feeds the server's respawn counts into the book for server row `id`'s panes, and attaches a
    /// pane again once the server started a new shell under its daemon: a Linux server's zmx runs the new shell's
    /// command only after a viewer attaches, so `session.restart` waits on it.
    func applyServerRespawns(_ respawns: PresentationRespawns, seed: Bool, forSession id: Foundation.UUID) {
        guard case let (row, _)? = serverRow(id), let entry = serverDeck[id] else { return }
        var panes = [(row.paneIdentity, entry.primary)]
        if let split = row.splitPaneIdentity, let terminal = serverPane(.split, of: id) { panes.append((split, terminal)) }
        for (pane, terminal) in panes {
            let daemon = ZmxSupport.daemonName(for: pane)
            guard seed || respawns.generations[daemon] != nil else { continue }
            let mark = RemoteRespawnBook.Mark(epoch: respawns.epoch, generation: respawns.generations[daemon] ?? 0)
            if RemoteRespawnBook.shared.observe(mark, pane: pane, session: id, seed: seed) { terminal.reattach?(ZmxLeadAttachment(claim: false)) }
        }
    }

    /// serverPaneNeedsAttach starts server row `id`'s pane `identity` attaching again, as agterm-linux replaces the pane.
    func serverPaneNeedsAttach(_ identity: Foundation.UUID, session id: Foundation.UUID) {
        guard case let (row, store)? = serverRow(id), let owner = server(of: id), let entry = serverDeck[id] else { return }
        let scratch = identity == row.scratchDaemon?.identity ? row.scratchClientIdentity : nil
        store.clearProgress(token: (scratch ?? identity).uuidString, reason: .linkLost)
        if identity == row.splitPaneIdentity {
            entry.panes.split = nil
        } else if identity == row.scratchDaemon?.identity {
            guard let command = row.scratchCommand ?? entry.panes.scratch else { return }
            entry.panes.scratch = command
            serverAttachStarted(identity, entry.scratch)
            entry.scratch.start(command, environment: serverPaneEnvironment)
        } else {
            attachServerPrimary(row, hostLabel: owner.label, in: entry, again: true)
        }
        syncServerPanes()
    }

    private func attach(_ terminal: NativeTerminal, _ command: String?, _ attached: inout String?) {
        guard command != attached else { return }
        attached = command
        if let command { terminal.start(command, environment: serverPaneEnvironment) } else { terminal.show(notice: "") }
    }

    /// placeServerPanes lays the running session's panes over `area`, all hidden while a local session is in view. Every
    /// other server session's panes take the same area hidden, so their grids stay the size they show at.
    func placeServerPanes(in area: Rect, inView: Bool) {
        let shown = running.flatMap { serverDeck[$0] }
        for (id, entry) in serverDeck where entry !== shown { placeServerEntry(entry, of: id, in: area, inView: false) }
        idleDeck.terminals.forEach { placePane($0, area, shown: inView && shown == nil && $0 === idleDeck.primary) }
        guard let running, let entry = shown else { return }
        if inView, let surface = zoomSurface(of: running) {
            let target = zoomTerminal(running, surface)
            for terminal in entry.terminals { placePane(terminal, area, shown: terminal === target) }
            return
        }
        placeServerEntry(entry, of: running, in: area, inView: inView)
    }

    private func placeServerEntry(_ entry: ServerDeckEntry, of id: Foundation.UUID, in area: Rect, inView: Bool) {
        let split = serverSplit(of: id)
        let covered = serverScratchShown(of: id)
        let layout = PaneLayout(area: area, split: split, divider: dividerThickness)
        placePane(entry.primary, layout.primary, shown: inView && !covered)
        placePane(entry.split, layout.split ?? area, shown: inView && !covered && split != nil)
        placePane(entry.scratch, area, shown: inView && covered)
    }

    /// serverPaneFocused follows a click into the other pane of the running session's shown split; a click into a pane an
    /// ask covers goes back to the ask, as on a local session.
    private func serverPaneFocused(_ terminal: NativeTerminal, of id: Foundation.UUID) {
        guard id == running, let entry = serverDeck[id], let row = runningRow?.row else { return }
        if row.askCovers(terminal === entry.split ? .right : .left) { paneFocusedUnderAsk(id) }
        guard serverSplit?.shown == true else { return }
        let inSplit = terminal === entry.split
        guard inSplit != row.splitFocused else { return }
        row.splitFocused = inSplit
        applyPaneMute()
        rebuild()
        titleChanged()
    }
}
