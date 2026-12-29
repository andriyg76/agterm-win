import Foundation
import Observation
import AgtermWinKit
import agtermCore

/// RemoteWindow is one window onto an agterm-server, wired as the Mac wires its remote windows: an AppStore the
/// catalog mirror keeps equal to the server's catalog, fed by RemoteCatalogClient over the remote's own command.
@MainActor
final class RemoteWindow: RemoteCatalogEffects {
    let host: RemoteHost
    /// key is the window's `NativeControl.serverKey`: the remote's name, with the origin window for a Live sessions host.
    let key: String
    let store: AppStore
    private(set) var mirror: RemoteCatalogMirror!
    private var client: RemoteCatalogClient!
    private(set) var actions: RemoteCatalogActions!
    private let transport: RemoteTransport
    /// logins is the hold on new logins after the SSH agent refused one, which `resumeLogins` lifts.
    let logins: LoginPause
    private var started = false
    /// reconnectPausedStreams launches the streams the hold paused once the catalog is back after `resumeLogins`, so a
    /// still-refusing agent is asked once rather than once per session.
    private var reconnectPausedStreams = false
    /// drainingStreams relaunches waiting streams one at a time after a retry: the next starts once the last one's login
    /// got through, so an agent that still refuses is asked once.
    private var drainingStreams = false
    /// drained are the streams this drain already relaunched; a stream that failed for another reason retries on its own.
    private var drained: Set<UUID> = []
    /// changed runs whenever what the sidebar shows may have moved.
    var changed: () -> Void = {}
    /// onNotification runs with a notification a server session posted, from its program or a `notify` there.
    var onNotification: (UUID, PresentationNotify) -> Void = { _, _ in }
    /// onReplicaOverlay shows a program overlay the origin handed over on a catalog session row.
    var onReplicaOverlay: (@MainActor (UUID, PresentationOverlay) -> Bool)?
    var onReplicaOverlayClose: (@MainActor (UUID, PresentationOverlayChange) -> Void)?
    var onReplicaOverlayResize: (@MainActor (UUID, PresentationOverlayChange) -> Void)?
    var onSound: (@MainActor (UUID, PresentationSound) -> Void)?
    /// onReplicaAsk shows a button-only ask the origin handed over on a catalog session row.
    var onReplicaAsk: (@MainActor (UUID, PresentationAsk) -> Bool)?
    /// onReplicaAskDismiss takes down an ask the origin ended without an answer.
    var onReplicaAskDismiss: (@MainActor (UUID, PresentationAskRef) -> Void)?
    /// onReplicaPick shows a session pick the origin handed over on a catalog session row.
    var onReplicaPick: (@MainActor (UUID, PresentationPick) -> Bool)?
    /// onReplicaPickDismiss takes down a pick the origin ended without an answer.
    var onReplicaPickDismiss: (@MainActor (UUID, PresentationPickRef) -> Void)?
    /// onReplicaHud shows, updates, or clears the HUD the origin mirrors on a catalog session row.
    var onReplicaHud: (@MainActor (UUID, PresentationHud?) -> Void)?
    /// onFocusSplit moves the keyboard to the split this PC added to a row, once the server shows it.
    var onFocusSplit: (@MainActor (UUID) -> Void)?
    /// onReplicaPage shows a page the origin handed over; nil when shown, otherwise the refusal sent upstream.
    var onReplicaPage: (@MainActor (UUID, PresentationPage) -> String?)?
    var onReplicaPageClose: (@MainActor (UUID, PresentationPageChange) -> Void)?
    var onReplicaPageCommand: (@MainActor (UUID, PresentationPageCommand) -> Void)?
    /// onLinkRefused hears why the server did not open a path forwarded from a session's pane.
    var onLinkRefused: (@MainActor (UUID, RemoteLinkRefusal) -> Void)?
    /// onLinkSnapshot hears the server offer the file of a click booked here for an `open` rule or a save (upstream #1465, #1472).
    var onLinkSnapshot: (@MainActor (UUID, PresentationLinkSnapshot) -> Void)?
    /// onLinkClickRefused names the booked click a refusal answers; onLinkSaveRefused takes it first, true for a save.
    var onLinkClickRefused: (@MainActor (UUID) -> Void)?
    var onLinkSaveRefused: (@MainActor (UUID, RemoteLinkRefusal) -> Bool)?
    /// onConnectionEnded hears that the stream clicks were booked on, named by `connections`, is gone.
    var onConnectionEnded: (@MainActor (UUID) -> Void)?
    /// connections names each session's current stream, so an offer on a later stream never matches an earlier click.
    private(set) var connections: [UUID: UUID] = [:]
    /// onPaneNeedsAttach runs with a pane identity and its row when the row's pane must attach again.
    var onPaneNeedsAttach: (UUID, UUID) -> Void = { _, _ in }
    /// onRespawns hears session `id`'s respawn counts: a snapshot's (seed) or one pane's new shell.
    var onRespawns: (UUID, PresentationRespawns, Bool) -> Void = { _, _, _ in }
    /// onViewed is the server's panes of session `id` this PC shows while in use, which its view report carries.
    var onViewed: (@MainActor (UUID) -> Set<UUID>)?
    /// onLeadDevices runs when the devices leading session `id`'s panes changed, which their covers name.
    var onLeadDevices: (UUID) -> Void = { _ in }
    /// onPresentationStopped runs when a session's `zmx present` stream is torn down.
    var onPresentationStopped: (UUID) -> Void = { _ in }
    // a presentation stream per server session, as a Mac's remote window keeps them
    private var presenters: [UUID: RemotePresentationClient] = [:]
    /// relayed folds each stream's frames, which this host's own viewers of the window take when it is shown to other
    /// hosts (#763, NativeOrigin+Relay).
    private var relayed: [UUID: RelayedPresentationState] = [:]
    private var ticking: Task<Void, Never>?
    /// viewStateFile keeps what this window detached, its workspace folders, focus and filter, its rows' snoozes and its
    /// panes' leads, as a Mac's window library does; the rest of a Mac's remote view state (fonts, ratios, folds) is not
    /// kept on Windows.
    private let viewStateFile: URL
    /// restartLeads are the saved leads each pane's first attach after a restart takes back (#851); kept apart from the
    /// mirror's view, whose `apply` would also reset the row's context, font and fold.
    private var restartLeads: [Foundation.UUID: String] = [:]
    /// savedLeads are the leads the view file last got, so a lead change writes only when one moved.
    private var savedLeads: [Foundation.UUID: String] = [:]
    private var leadSavePending = false
    /// savedFocus and savedSessionLeads are what the file last got, kept by a save made while no catalog is mirrored,
    /// whose store has no workspaces or panes to read them from.
    private var savedFocus: (workspaces: [Foundation.UUID], filter: Bool) = ([], false)
    private var savedSessionLeads: [Foundation.UUID: [Foundation.UUID: String]] = [:]
    private static let viewWriter = DispatchQueue(label: "agterm.remote-view-state")

    /// `claimOnOpen` is a user's open, whose first rows take the lead on a Mac origin; a relaunch or reconnect never claims.
    init(key: String, stateDirectory: URL, claimOnOpen: Bool = false, controlEventSink: ((ControlEventDraft) -> Void)? = nil) {
        let parts = NativeControl.serverParts(key)
        let host = RemoteHost(name: parts.name)
        self.host = host
        // this window's commands may ask the user what ssh asks (#588)
        AskpassService.shared.open(parts.name, window: key)
        self.key = key
        let name = host.name
        let logins = LoginPause { RemoteLogin.needed(program: RemoteCommands.current.invocation(for: name, ["true"])?.first) }
        self.logins = logins
        transport = RemoteTransport(host: host, pause: logins)
        let windows = stateDirectory.appendingPathComponent("windows")
        try? FileManager.default.createDirectory(at: windows, withIntermediateDirectories: true)
        let id = NativeControl.remoteWindowID(key).uuidString
        store = AppStore(persistence: PersistenceStore(directory: windows, fileName: "remote-\(id).json"),
                         controlEventSink: controlEventSink, paneFinalizer: nil)
        // a review this PC keeps over one of its sessions is placed by this window's id, as on a Mac's remote window
        store.takeReviews(window: NativeControl.remoteWindowID(key))
        viewStateFile = windows.appendingPathComponent("remote-\(id)-view.json")
        let saved = (try? Data(contentsOf: viewStateFile)).flatMap { try? JSONDecoder().decode(RemoteWindowViewState.self, from: $0) }
        restartLeads = Self.leads(saved?.sessions)
        savedSessionLeads = (saved?.sessions ?? [:]).compactMapValues(\.leads)
        savedFocus = (saved?.focusedWorkspaces ?? [], saved?.workspaceFilter ?? false)
        savedLeads = restartLeads
        mirror = RemoteCatalogMirror(host: host.name, store: store, effects: self,
                                     viewState: RemoteWindowViewState(sessions: Self.snoozes(saved?.sessions),
                                                                      detachedSessions: saved?.detachedSessions ?? [],
                                                                      detachedWorkspaces: saved?.detachedWorkspaces ?? [],
                                                                      focusedWorkspaces: saved?.focusedWorkspaces ?? [],
                                                                      workspaceFilter: saved?.workspaceFilter ?? false,
                                                                      workspaceDirectories: saved?.workspaceDirectories ?? [:]),
                                     originWindow: parts.origin, claimOnOpen: claimOnOpen)
        // the panel is this PC's own, kept with the window's view state as a Mac's remote window keeps it
        store.restoreSidebarPanel(saved?.sidebarPanel)
        client = RemoteCatalogClient(mirror: mirror, transport: transport, runner: transport.runner)
        actions = RemoteCatalogActions(mirror: mirror, runner: transport.runner)
        store.remoteActions = actions
        store.relayedHost = NativeApp.relayedHost(key)
        // a clear made here reaches the server, whose status would otherwise stay on its phone and other viewers
        store.onOriginFrame = { [weak self] id, body in MainActor.assumeIsolated { self?.sendToOrigin(id, body) ?? false } }
        // RemoteCatalogActions installs its own hook; chain it, or deltas never redraw the sidebar
        let actionsMoved = mirror.onCatalogMoved
        mirror.onCatalogMoved = { [weak self] whole in
            actionsMoved?(whole)
            log(.trace, "catalog moved (snapshot: \(whole)), \(self?.store.workspaces.count ?? 0) workspace(s)")
            if whole { self?.refreshProfiles() }
            self?.changed()
            // a viewer of this window shown to other hosts takes the revision too (#763)
            NativeOrigin.shared.serverCatalogMoved(key, snapshot: whole)
        }
        logins.onChange = { [weak self] in self?.changed() }
        watchSnoozes()
        watchLeads()
        watchFocus()
    }

    private static func leads(_ views: [Foundation.UUID: RemoteWindowViewState.SessionView]?) -> [Foundation.UUID: String] {
        (views ?? [:]).values.reduce(into: [:]) { $0.merge($1.leads ?? [:]) { _, new in new } }
    }

    /// watchLeads saves the view state soon after a pane's lead moves, merging the changes of one turn into one write,
    /// so a lead taken just before agterm-win is killed is still on disk.
    private func watchLeads() {
        withObservationTracking {
            _ = ZmxLeadBook.shared.states
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !leadSavePending {
                    leadSavePending = true
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        leadSavePending = false
                        if Self.leads(RemoteWindowViewState.capture(from: store).sessions) != savedLeads { saveViewState() }
                    }
                }
                watchLeads()
            }
        }
    }

    /// snoozes keeps each snoozed row's snooze and its context, which restoring the view sets back on the row.
    private static func snoozes(_ views: [Foundation.UUID: RemoteWindowViewState.SessionView]?) -> [Foundation.UUID: RemoteWindowViewState.SessionView] {
        (views ?? [:]).compactMapValues { view in
            view.snooze == nil && view.snoozeWaiting != true ? nil
                : RemoteWindowViewState.SessionView(context: view.context, snooze: view.snooze, snoozeWaiting: view.snoozeWaiting)
        }
    }

    /// watchFocus saves the view state whenever the window's focus set or filter changes, so a server window opens again
    /// with the workspaces it showed (#336).
    private func watchFocus() {
        withObservationTracking {
            _ = store.focusedWorkspaceIDs
            _ = store.focusEnabled
        } onChange: {
            Task { @MainActor [weak self] in
                self?.saveViewState()
                self?.watchFocus()
            }
        }
    }

    /// watchSnoozes saves the view state whenever a row's snooze changes, so a snooze outlives a restart as on a Mac;
    /// a snoozed row's status too, since its waiting episode (saved as `snoozeWaiting`) follows it.
    private func watchSnoozes() {
        withObservationTracking {
            for session in store.workspaces.flatMap(\.sessions) where session.snooze != nil { _ = session.agentIndicator.status }
        } onChange: {
            Task { @MainActor [weak self] in
                self?.catalogViewStateChanged()
                self?.watchSnoozes()
            }
        }
    }

    var connected: Bool { mirror.state == .connected }

    /// profiles are what the server's `version` last listed; nil for a host without launch profiles, or until it answered.
    private(set) var profiles: RemoteProfiles?

    /// refreshProfiles asks the server's `version` again; the catalog connecting and each menu opening call it, so an
    /// edit of the server's file shows by the open after the one that asked.
    func refreshProfiles() {
        let runner = transport.runner, name = host.name
        Task { @MainActor [weak self] in
            guard let argv = try? RemoteSession.controlCommand(host: name, arguments: ["version"]) else { return }
            let reply = await runner(argv)
            let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(reply.stdout.utf8))
            let fresh = RemoteProfiles(response?.result)
            guard let self, fresh != profiles else { return }
            profiles = fresh
            changed()
        }
    }

    /// answerPresentation sends one frame upstream on `id`'s presentation stream, for replica overlay close and the like.
    func answerPresentation(_ id: UUID, _ body: PresentationFrame.Body) {
        NativeOrigin.shared.relayedWork.answeredHere(body, session: id)
        presenters[id]?.answer(body)
    }

    /// sendToOrigin hands a `status.clear` or `status.seen` to a server that agreed the kind, as a Mac's presenter does.
    private func sendToOrigin(_ id: UUID, _ body: PresentationFrame.Body) -> Bool {
        guard let client = presenters[id], client.originSupports(PresentationHub.statusClearKind) else { return false }
        answerPresentation(id, body)
        return true
    }

    /// relayedSnapshot is what a viewer of server session `id` on another host starts from, as the server last said it.
    func relayedSnapshot(_ id: UUID) -> PresentationSnapshot? { relayed[id]?.snapshot() }

    /// refreshLeads tells the server at once which of session `id`'s panes this host and its viewers lead.
    func refreshLeads(_ id: UUID) { presenters[id]?.refreshLeads() }

    /// catalogPanes are server session `id`'s panes as the catalog lists them, its primary first.
    func catalogPanes(_ id: UUID) -> [UUID] {
        mirror.catalog?.workspaces.lazy.flatMap(\.sessions).first { $0.id == id }?.panes.map(\.identity) ?? []
    }

    /// perform sends a structural operation to the server; the catalog stream brings back what it changed.
    func perform(_ operation: RemoteOperation) async -> ControlResponse {
        switch actions.prepare(operation) {
        case .ready(let prepared):
            // the restarted pane attaches before the reply, which waits for that attach: it must not wait for this turn
            guard case .restart(let id, let pane, _) = operation else { return await actions.send(prepared) }
            let restarted = RestartLogins.Pane(session: id, pane: pane.rawValue)
            logins.restarts.begin(restarted)
            defer { logins.restarts.end(restarted) }
            return await actions.send(prepared)
        case .refused(let response): return response
        }
    }

    func start() {
        started = true
        client.start()
    }

    /// resumeLogins is `window.remote.reconnect` and the paused notice's Retry: logins start again, the catalog connects
    /// now, and the session streams that wait follow once it is up.
    func resumeLogins() {
        AskpassService.shared.resume(host.name)
        logins.resume()
        if connected {
            reconnectWaitingStreams()
        } else {
            reconnectPausedStreams = true
            if started { client.reconnect() }
        }
    }

    /// reconnectPresentation is `session.reconnect` on row `id`: true while its stream runs, false when it has none.
    func reconnectPresentation(_ id: UUID) -> Bool { presenters[id]?.reconnect() == true }

    /// streamWaiting is whether row `id`'s stream runs with no link, nil when the row has no stream.
    func streamWaiting(_ id: UUID) -> Bool? { presenters[id].map(\.waiting) }

    private func reconnectWaitingStreams() {
        reconnectPausedStreams = false
        drainingStreams = true
        drained = []
        reconnectNextWaitingStream()
    }

    private func drainStep(_ id: UUID, _ connection: RemotePresentationConnection) {
        guard drainingStreams, drained.contains(id) else { return }
        switch connection {
        case .connecting: break
        case .failed where connection.pausesStream: drainingStreams = false
        case .connected, .failed, .unsupported: reconnectNextWaitingStream()
        }
    }

    private func reconnectNextWaitingStream() {
        guard drainingStreams, !logins.paused else { drainingStreams = false; return }
        guard let next = presenters.first(where: { $0.value.waiting && !drained.contains($0.key) }) else {
            drainingStreams = false
            return
        }
        drained.insert(next.key)
        _ = next.value.reconnect()
    }

    /// stop ends the catalog stream and every presentation stream, as the server's window closes.
    func stop() {
        // bounded, so a stalled disk never holds the window's close or quit
        let drained = DispatchSemaphore(value: 0)
        Self.viewWriter.async { drained.signal() }
        if drained.wait(timeout: .now() + 2) == .timedOut { log(.warn, "remote \(host.name): the view state was still being written at close") }
        client.stop()
        for id in Array(presenters.keys) { stopPresentation(id) }
        NativeApp.catalogBindings.release(key)
        AskpassService.shared.forget(host.name, window: key)
        ticking?.cancel()
        ticking = nil
    }

    func session(_ id: UUID) -> Session? {
        store.workspaces.lazy.flatMap(\.sessions).first { $0.id == id }
    }

    // MARK: RemoteCatalogEffects

    func attachCommand(host _: String, pane: CatalogPane, claim: Bool) -> String {
        let restart = restartLeads.removeValue(forKey: pane.identity)
        let lead = ZmxLeadAttachment(claim: claim, reclaim: claim ? nil : ZmxLeadBook.shared.pendingReclaim(pane: pane.identity) ?? restart)
        guard let line = attachLine(pane, lead: lead) else { return "cmd.exe /k echo agterm: cannot attach \(pane.daemon)" }
        ZmxLeadBook.shared.begin(lead, pane: pane.identity)
        return line
    }

    func scratchAttachCommand(host _: String, pane: CatalogPane) -> String {
        attachLine(pane, lead: nil) ?? "cmd.exe /k echo agterm: cannot attach \(pane.daemon)"
    }

    /// attachLine attaches `pane` with explicit leadership when `lead` is set; nil when no command can name it.
    func attachLine(_ pane: CatalogPane, lead: ZmxLeadAttachment?) -> String? {
        do {
            return try host.attachCommandLine(endpoint: pane.endpoint, daemon: pane.daemon, lead: lead)
        } catch {
            log(.warn, "attach command for \(pane.daemon) failed: \(error)")
            return nil
        }
    }

    /// listedPane is session `id`'s pane `identity` as the catalog lists it.
    func listedPane(_ identity: UUID, of id: UUID) -> CatalogPane? {
        mirror.catalog?.workspaces.lazy.flatMap(\.sessions).first { $0.id == id }?.panes.first { $0.identity == identity }
    }

    func catalogFocusSplit(_ session: Session) { onFocusSplit?(session.id) }

    func catalogRowAdded(_ session: Session) {
        startPresentation(session)
        changed()
    }

    func catalogRowRemoved(_ id: UUID) {
        stopPresentation(id)
        changed()
    }

    func catalogRowEnded(_ id: UUID) {
        stopPresentation(id)
        changed()
    }

    /// phonePairing pairs a phone with this window's host through the host's own `agtermctl phone pair --json`.
    func phonePairing() -> RemotePhonePairing {
        let name = host.name
        return RemotePhonePairing(host: name, transport: transport) { try RemoteSession.phonePairCommand(host: name, address: $0) }
    }

    // MARK: presentation

    /// startPresentation opens `session`'s `zmx present` stream. While the session is shown here, this Mac is a
    /// presenter: notifications, program overlays the origin hands over, and related replica surfaces arrive here.
    private func startPresentation(_ session: Session) {
        let id = session.id
        guard presenters[id] == nil, session.content == .terminal, let binding = session.remotePresentation?.binding else { return }
        let argv: [String]
        do {
            argv = try RemoteSession.presentCommand(host: host.name, session: binding.remoteSessionID)
        } catch {
            log(.warn, "presentation for \(id): \(error)")
            return
        }
        var effects = RemotePresentationEffects(
            // the agents running on the server report there; its stream carries their status, context and info here
            status: { [weak self] status in
                self?.store.applyRemoteStatus(status, forSession: id)
                self?.changed()
            },
            snapshotStatus: { [weak self] status in
                self?.store.applyRemoteSnapshotStatus(status, forSession: id)
                self?.changed()
            },
            hud: { [weak self] hud in self?.onReplicaHud?(id, hud) },
            notify: { [weak self] in self?.onNotification(id, $0) },
            // the tree reads the stream's state back, and leaving connected withdraws what it put on screen
            connection: { [weak self] connection in
                log("presentation for \(id): \(connection)")
                // the server takes back what it handed this host, so viewers here lose what was handed on to them
                if connection != .connected { NativeOrigin.shared.relayedWork.end(session: id) }
                self?.store.setRemoteConnection(connection, forSession: id)
                self?.store.setRemoteStreamPaused(connection.pausesStream, forSession: id)
                self?.drainStep(id, connection)
                self?.changed()
            },
            context: { [weak self] context in
                self?.store.applyRemoteContext(context, forSession: id)
                self?.changed()
            },
            info: { [weak self] info in
                self?.store.applyRemoteInfo(info, forSession: id)
                self?.changed()
            },
            mode: { [weak self] mode in
                self?.store.setRemoteMode(mode, forSession: id)
                self?.changed()
            },
            // what the server hands this host goes on to the viewer here leading its pane (NativeOrigin+Relay)
            askRequest: { [weak self] ask in
                guard let self else { return false }
                return self.handDown(.askRequest(ask), session: id) { self.onReplicaAsk?(id, ask) ?? false }
            },
            askDismiss: { [weak self] ref in
                guard !NativeOrigin.shared.relayedWork.downstream(.askDismiss(ref), session: id) else { return }
                self?.onReplicaAskDismiss?(id, ref)
            },
            pickRequest: { [weak self] pick in
                guard let self else { return false }
                return self.handDown(.pickRequest(pick), session: id) { self.onReplicaPick?(id, pick) ?? false }
            },
            pickDismiss: { [weak self] ref in
                guard !NativeOrigin.shared.relayedWork.downstream(.pickDismiss(ref), session: id) else { return }
                self?.onReplicaPickDismiss?(id, ref)
            },
            overlayRequest: { [weak self] overlay in
                guard let self else { return false }
                return self.handDown(.overlayRequest(overlay), session: id) { self.onReplicaOverlay?(id, overlay) ?? false }
            },
            overlayClose: { [weak self] change in
                guard !NativeOrigin.shared.relayedWork.downstream(.overlayClose(change), session: id) else { return }
                self?.onReplicaOverlayClose?(id, change)
            },
            overlayResize: { [weak self] change in
                guard !NativeOrigin.shared.relayedWork.downstream(.overlayResize(change), session: id) else { return }
                self?.onReplicaOverlayResize?(id, change)
            },
            sound: { [weak self] sound in
                guard let self, self.store.session(withID: id) != nil else { return }
                guard !NativeOrigin.shared.relayedSound(sound, session: id, primary: self.catalogPanes(id).first) else { return }
                self.onSound?(id, sound)
            },
            pageRequest: { [weak self] page in
                // `onReplicaPage?(...) ?? refusal` would turn a shown page's nil into the refusal
                guard let self, let show = self.onReplicaPage else { return RemotePresentationClient.pagesUnsupported }
                var refusal: String?
                _ = self.handDown(.pageRequest(page), session: id) {
                    refusal = show(id, page)
                    return refusal == nil
                }
                return refusal
            },
            pageClose: { [weak self] change in
                guard !NativeOrigin.shared.relayedWork.downstream(.pageClose(change), session: id) else { return }
                self?.onReplicaPageClose?(id, change)
            },
            pageCommand: { [weak self] command in
                guard !NativeOrigin.shared.relayedWork.downstream(.pageCommand(command), session: id) else { return }
                self?.onReplicaPageCommand?(id, command)
            },
            respawns: { [weak self] respawns, seed in self?.onRespawns(id, respawns, seed) },
            linkRefused: { [weak self] in self?.onLinkRefused?(id, $0) },
            linkClickRefused: { [weak self] in self?.onLinkClickRefused?($0) },
            linkSaveRefused: { [weak self] in self?.onLinkSaveRefused?($0, $1) ?? false },
            linkSnapshot: { [weak self] in self?.onLinkSnapshot?(id, $0) },
            message: { [weak self] in self?.store.emitRemoteMessage($0, forSession: id) },
            mail: { [weak self] mail in
                self?.store.applyRemoteMail(mail, forSession: id)
                self?.changed()
            },
            // the server's `session.progress` writes; off drops them as it drops OSC, so a frame cannot bring back a bar
            progress: { [weak self] progress in
                guard TerminalAppearance.config.progressStyle else { return }
                self?.store.applyRemoteProgress(progress, forSession: id)
            },
            jobProgress: { [weak self] progress in
                guard !NativeOrigin.shared.relayedWork.downstream(.jobProgress(progress), session: id) else { return }
                guard TerminalAppearance.config.progressStyle else { return }
                self?.store.applyRemoteJobProgress(progress, forSession: id)
            },
            leadDevices: { [weak self] devices in
                self?.store.applyRemoteLeadDevices(devices, forSession: id)
                self?.onLeadDevices(id)
                self?.changed()
            },
            // the panes this host's viewers lead count as this host's, so the server hands their work here
            leads: { [weak self] in
                guard let self, let session = self.store.session(withID: id) else { return [] }
                return self.store.originLeads(of: session).union(NativeOrigin.shared.relayedLeads(id, panes: self.catalogPanes(id)))
            },
            viewed: { [weak self] in
                guard let self else { return [] }
                return (self.onViewed?(id) ?? []).union(NativeOrigin.shared.relayedViewed(id, panes: self.catalogPanes(id)))
            },
            // a PC in use, or a viewer's Mac in use, defers the server's phone alerts, as an attached Mac's report does
            inUse: { NativeOrigin.pcInUse() || NativeOrigin.shared.presentationHub.viewerInUse() },
            warn: { log(.warn, "presentation for \(id): \($0)") })
        effects.relay = { [weak self] body in self?.relayFrame(body, session: id) }
        let client = RemotePresentationClient(argv: argv, presentationVersion: binding.presentationVersion, transport: transport,
                                              effects: effects, presents: true, acceptsFiles: true,
                                              kinds: WindowsPresentation.kinds)
        presenters[id] = client
        endConnection(id)
        connections[id] = UUID()
        client.start()
        startTicking()
    }

    /// handBack returns the question the server holds for its `pane` of session `id` to the agent; false when it holds none.
    func handBack(session id: UUID, pane: UUID) -> Bool { presenters[id]?.handBack(pane: pane) == true }

    /// forwardLinkClick sends a path clicked in one of `click.session`'s panes to the server, which opens its page and
    /// hands it back as a Mac's remote pane click does; the answer is why it did not go, nil once sent. `book` books the
    /// click on the session's stream when an `open` rule may take the file, which then goes out even where a page would be
    /// hidden, asking for the file alone.
    func forwardLinkClick(_ click: RemoteLinkClick, hidden: Bool,
                          book: ((UUID) -> (click: UUID, selectors: [String])?)? = nil) -> RemoteLinkRefusal? {
        let client = presenters[click.session]
        let snapshots = book != nil && client?.originSupports(PresentationHub.linkSnapshotKind) == true
        switch store.linkClickRequest(click, originSupportsClick: client?.originSupports(PresentationHub.linkClickKind) == true,
                                      hidden: hidden && !snapshots) {
        case .failure(let reason): return reason
        case .success(var frame):
            if snapshots, click.pane != nil, let connection = connections[click.session], let booked = book?(connection) {
                frame.click = booked.click
                frame.openers = booked.selectors
                frame.snapshotOnly = hidden ? true : nil
            } else if hidden {
                return .hidden
            }
            client?.answer(.linkClick(frame))
            return nil
        }
    }

    /// saveLinkClick asks the server for the file a path clicked in a pane names, to be saved here; `book` books it on the
    /// session's stream. The answer is why it did not go, nil once sent.
    func saveLinkClick(_ click: RemoteLinkClick, book: (UUID) -> UUID?) -> RemoteLinkRefusal? {
        guard let client = presenters[click.session], let connection = connections[click.session] else { return .connectionLost }
        switch store.linkClickRequest(click, originSupportsClick: client.originSupports(PresentationHub.linkSaveKind), hidden: false) {
        case .failure(let reason): return reason == .originTooOld ? .saveUnsupported : reason
        case .success(var frame):
            guard let booked = book(connection) else { return .unreadable }
            frame.click = booked
            frame.save = true
            client.answer(.linkClick(frame))
            return nil
        }
    }

    private func endConnection(_ id: UUID) {
        if let connection = connections.removeValue(forKey: id) { onConnectionEnded?(connection) }
    }

    private func stopPresentation(_ id: UUID) {
        presenters.removeValue(forKey: id)?.stop()
        endConnection(id)
        relayed[id] = nil
        NativeOrigin.shared.relayedWork.end(session: id)
        onPresentationStopped(id)
    }

    /// relayFrame folds what the server sent on session `id`'s stream and passes the change to this host's viewers.
    private func relayFrame(_ body: PresentationFrame.Body, session id: UUID) {
        if case .ended = body { return NativeOrigin.shared.relayedEnded(id) }
        var state = relayed[id] ?? RelayedPresentationState()
        let deltas = state.take(body)
        relayed[id] = state
        NativeOrigin.shared.publishRelayed(deltas, leadDevices: state.leadDevices, session: id)
    }

    /// handDown gives what the server handed this host to the viewer here leading its pane; else `here` shows it in this
    /// window, false when it cannot.
    private func handDown(_ request: PresentationFrame.Body, session id: UUID, here: () -> Bool) -> Bool {
        let work = NativeOrigin.shared.relayedWork
        guard work.handDown(request, session: id, window: NativeControl.remoteWindowID(key), primary: catalogPanes(id).first) == .host else {
            return true
        }
        if here() { return true }
        work.answeredHere(request, session: id)
        return false
    }

    /// startTicking drives the streams' retries and liveness once a second while any is open.
    private func startTicking() {
        guard ticking == nil else { return }
        ticking = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !self.presenters.isEmpty else {
                    self?.ticking = nil
                    return
                }
                for client in self.presenters.values { client.tick() }
            }
        }
    }
    func catalogPaneNeedsAttach(_ identity: UUID, session: UUID) {
        log("pane \(identity) of \(session) needs an attach")
        onPaneNeedsAttach(identity, session)
    }
    /// catalogBound refuses a catalog another open window shows, as a Mac's `catalogBound` does: this remote is another
    /// name for that window's server, so this window closes and that one comes forward (`NativeApp.catalogDuplicate`).
    func catalogBound(_ catalogID: UUID) -> Bool {
        guard case .duplicate(let existing) = NativeApp.catalogBindings.bind(catalogID, key: key) else {
            log(.trace, "bound to catalog \(catalogID)")
            return true
        }
        log("remote \(key): catalog \(catalogID) is already shown by \(existing)'s window; \(host.name) is another name for that server")
        NativeApp.catalogDuplicate(key, of: existing)
        return false
    }
    func catalogViewStateChanged() {
        saveViewState()
        changed()
    }

    /// saveViewState writes what this PC keeps of the window: its detached rows, workspace folders, focus, filter and
    /// sidebar panel.
    func saveViewState() {
        let captured = RemoteWindowViewState.capture(from: store)
        var sessions = Self.snoozes(captured.sessions)
        for (id, view) in captured.sessions {
            guard let leads = view.leads else { continue }
            sessions[id, default: RemoteWindowViewState.SessionView()].leads = leads
        }
        var kept = RemoteWindowViewState(sessions: sessions,
                                         detachedSessions: captured.detachedSessions, detachedWorkspaces: captured.detachedWorkspaces,
                                         focusedWorkspaces: captured.focusedWorkspaces, workspaceFilter: captured.workspaceFilter,
                                         workspaceDirectories: captured.workspaceDirectories)
        kept.sidebarPanel = store.sidebarPanelSnapshot
        // before its catalog the store has no workspaces or panes, so what the file had stays for the catalog to apply
        if !store.catalogMirrored {
            kept.focusedWorkspaces = savedFocus.workspaces
            kept.workspaceFilter = savedFocus.filter
            for (id, leads) in savedSessionLeads { kept.sessions[id, default: RemoteWindowViewState.SessionView()].leads = leads }
        }
        savedFocus = (kept.focusedWorkspaces, kept.workspaceFilter)
        savedSessionLeads = kept.sessions.compactMapValues(\.leads)
        savedLeads = Self.leads(kept.sessions)
        let file = viewStateFile, name = host.name
        guard let data = try? JSONEncoder().encode(kept) else { return log(.error, "remote \(name): encoding the view state failed") }
        let write = { @Sendable in
            do { try data.write(to: file, options: .atomic) } catch { log(.error, "remote \(name): saving the view state failed: \(error)") }
        }
        // off the main thread, so a slow disk never stalls the window; stop waits for what is queued
        Self.viewWriter.async(execute: write)
    }

    func catalogStateChanged(_ state: RemoteCatalogMirror.State) {
        log("catalog state: \(state)")
        // as the mirror's armed leads: only the panes of the first snapshot take back a lead saved before the open
        if state == .connected { restartLeads = [:] }
        if state == .connected, reconnectPausedStreams { reconnectWaitingStreams() }
        changed()
        NativeOrigin.shared.serverCatalogStateChanged(key, state)
    }
}