import AgtermWinKit
import Foundation
import Observation
import agtermCore

/// NativeOrigin serves agterm-win's local windows to a Mac, as agterm-linux b1445afb's `LinuxOriginCatalog` and
/// `ControlServer+Presentation` do: `version`'s `macCatalog`, `catalog.subscribe` streams, catalog operations and
/// `zmx.present` streams, and the overlays, asks and picks a session hands to the Mac leading its pane
/// (`ControlServer+OverlayJobs`, `LinuxOpenWork`). Every pane of an open window starts
/// with it, so the Linux host's `prepareOriginPanes`, which starts panes GTK never realized, has no counterpart.
@MainActor
final class NativeOrigin: CatalogStreamHost {
    static let shared = NativeOrigin()

    var catalogStreams: [CatalogStream] = []
    var catalogHeartbeat: Task<Void, Never>?
    var catalogHelloDeadline: TimeInterval { 5 }
    var catalogHubs: [CatalogHub] { catalogs.values.flatMap(\.hubs) + relays.values.flatMap(\.hubs) }
    var relayedWindows: [Foundation.UUID] { Array(relays.keys) }

    let presentationHub = PresentationHub(staleTimeout: 30)
    var presentationStreams: [PresentationStream] = []
    var presentationHeartbeat: Task<Void, Never>?
    var presentationHelloDeadline: TimeInterval { 5 }
    private lazy var mailRelay = PresentationMailRelay { [unowned self] in
        for id in presentationHub.subscribedSessions { localStore(forSession: id)?.publishPresentationMail(forSession: id) }
        for catalog in catalogs.values { catalog.markDirty() }
    }
    private var presentationWired = false
    private var openWorkTracking = 0

    let overlayJobs = OverlayJobs()
    var overlayJobStreams: [String: OverlayJobStream] = [:]
    var pendingJobCancels: Set<String> = []
    var pageServeStreams: [Foundation.UUID: PageServeStream] = [:]
    var pendingPageClaims: [String: PendingPageClaim] = [:]

    private var catalogs: [Foundation.UUID: OriginCatalog] = [:]
    /// relays serve the server windows shown to other hosts (#763), by window id.
    private var relays: [Foundation.UUID: RelayCatalog] = [:]
    /// relayedWork places the work relayed windows' hosts hand this host among its viewers (NativeOrigin+Relay).
    lazy var relayedWork = RelayedWork(hub: presentationHub)
    private var evidence = CatalogPaneEvidence()
    private var evidenceLoop: Task<Void, Never>?
    private let epoch = Foundation.UUID().uuidString
    /// heldBook holds agent questions for the phone list across every local window (NativeOrigin+HeldQuestions).
    let heldBook = HeldQuestions()
    lazy var phonePush: PhonePush = makePhonePush()
    var heldSweep: Task<Void, Never>?
    /// servedWindows is the list all-windows viewers were last sent; nil until the first such hello.
    private var servedWindows: [CatalogWindowEntry]?

    /// versions is the catalog hello `version` carries as `macCatalog`; `checkedClose` because `session.close.checked`
    /// is served (NativeStructure+CheckedClose), without which the phone offers no Close Session.
    var versions: CatalogVersions {
        CatalogVersions(server: NativeApp.version, protocolVersion: PresentationCodec.version, catalog: CatalogCodec.version,
                        live: NativeApp.zmx.decision.active == .live, statusSince: true, windows: true, checkedClose: true)
    }

    /// relayVersions is what a relayed server window's catalog carries: no `checkedClose`, since checked close serves only
    /// this PC's own windows and refuses a server window's sessions (NativeStructure+CheckedClose), so the phone offers
    /// no Close Session there rather than one that always fails.
    var relayVersions: CatalogVersions {
        var relayed = versions
        relayed.checkedClose = nil
        return relayed
    }

    var hostName: String { ProcessInfo.processInfo.hostName }

    func origin(_ window: String?) -> Result<OriginCatalogSource, OriginCatalogRefusal> {
        NativeApp.book.originCatalogStore(window: window, liveActive: versions.live == true, servers: NativeApp.remoteNames,
                                          relay: Self.relaysItself) { id in
            NativeApp.shells.first { $0.windowID == id && $0.serverName == nil }?.localStore
        }
    }

    private var originWindows: [CatalogWindowEntry] {
        NativeApp.book.originWindowEntries(liveActive: versions.live == true, isOpen: { id in NativeApp.shells.contains { $0.windowID == id && $0.serverName == nil } },
                                           relays: { Self.relaysItself($0) == false })
    }

    /// relaysItself is whether server window `key` relays a catalog itself, nil while it has none to serve: closed, not
    /// connected, or not given a snapshot yet.
    private static func relaysItself(_ key: String) -> Bool? {
        guard let mirror = NativeApp.serverShell(key)?.serverRemote?.mirror, mirror.state == .connected, let catalog = mirror.catalog else {
            return nil
        }
        return catalog.relay == true
    }

    func catalogWindows(for hello: CatalogHello) -> CatalogWindowsSubscription {
        let entries = originWindows
        servedWindows = entries
        return .serve(versions, entries)
    }

    /// windowsMayHaveChanged sends every all-windows viewer the window list when a window opened, closed or was renamed.
    func windowsMayHaveChanged() {
        guard let served = servedWindows else { return }
        let entries = originWindows
        guard entries != served else { return }
        servedWindows = entries
        for stream in catalogStreams { stream.windowsChanged(entries) }
    }

    func catalogSubscription(for hello: CatalogHello) -> CatalogSubscription {
        switch origin(hello.window) {
        case .failure(let refusal): return .refuse(reason: refusal.message(host: hostName), final: refusal.final)
        case .success(.local(let id, let store)):
            let catalog = catalog(id, store: store)
            return .serve(hello.activity == true ? catalog.activityHub : catalog.hub, versions)
        case .success(.relay(let key)):
            guard let relay = self.relay(key) else { return .refuse(reason: OriginCatalogRefusal.notOffered(host: hostName), final: false) }
            return .serve(hello.activity == true ? relay.activityHub : relay.hub, relayVersions)
        }
    }

    /// catalogServes is whether a viewer's hello naming `window` is served.
    func catalogServes(window: Foundation.UUID) -> Bool {
        if case .success = origin(window.uuidString) { return true }
        return false
    }

    /// settingsChanged republishes every window's catalogs, which carry Settings' status glyphs.
    func settingsChanged() {
        for catalog in catalogs.values { catalog.markDirty() }
        for relay in relays.values { relay.activityPublisher.markDirty() }
    }

    /// markActivityDirty republishes every window's activity catalog, for a hold Observation cannot see.
    func markActivityDirty() {
        for catalog in catalogs.values { catalog.activityPublisher.markDirty() }
    }

    func catalogViewersChanged() {
        for catalog in catalogs.values { catalog.activityPublisher.publish() }
        for relay in relays.values { relay.activityPublisher.publish() }
        guard !catalogStreams.isEmpty, evidenceLoop == nil else { return }
        // the pane evidence follows daemons that start or end outside any operation, as the Linux host's heartbeat refreshes it
        evidenceLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, !self.catalogStreams.isEmpty else { break }
                _ = self.refreshEvidence()
            }
            self?.evidenceLoop = nil
        }
    }

    private var shape: CatalogProjection {
        var shape = CatalogProjection(endpoint: NativeApp.zmxClient.endpoint) { pane in
            let count = MessageBus.shared.pending(for: pane)
            return count > 0 ? count : nil
        }
        shape.question = { [weak self] session in self?.heldBook.catalogQuestion(forSession: session) }
        shape.configuredStatus = { state in NativeApp.settings.agentStatus.catalogStatus(state) }
        return shape
    }

    private func catalog(_ id: Foundation.UUID, store: AppStore) -> OriginCatalog {
        let catalog = catalogs[id] ?? {
            let shape = self.shape
            let options = OriginCatalog.Options(epoch: epoch, staleTimeout: 30, shape: shape, versions: versions,
                                                recent: { window in
                (NativeApp.shells.first { $0.windowID == window }?.localRecent.list ?? []).map(ControlRecentItem.init)
            })
            let created = OriginCatalog(window: id, options: options)
            created.projection.evidence = evidence
            // a phone's sidebar.panel.attach has no page server here yet (upstream #1372)
            created.servesPanel = false
            catalogs[id] = created
            return created
        }()
        if catalog.store !== store { catalog.bind(store) }
        return catalog
    }

    /// relay is server window `key`'s relayed catalog, bound to its open mirror; nil while it has none.
    private func relay(_ key: String) -> RelayCatalog? {
        guard let mirror = NativeApp.serverShell(key)?.serverRemote?.mirror else { return nil }
        let id = NativeControl.remoteWindowID(key)
        let relay = relays[id] ?? {
            let created = RelayCatalog(window: id, agtermctl: SettingsWindow.phoneRedeemer ?? "agtermctl.exe", epoch: epoch + ".relay", staleTimeout: 30, shape: self.shape, versions: relayVersions)
            relays[id] = created
            return created
        }()
        if relay.mirror !== mirror { relay.bind(mirror) }
        return relay
    }

    /// windowClosed refuses the closed window's viewers without ending their retries, since the window can open again.
    func windowClosed(_ id: Foundation.UUID) {
        catalogs[id]?.bind(nil)
        relays[id]?.bind(nil)
        windowWithdrawn(id)
    }

    /// windowWithdrawn refuses the viewers of window `id`, hidden from other hosts, closed, or a server window whose
    /// catalog is gone, without ending their retries, all with one answer that names no reason (see
    /// `OriginCatalogRefusal.notOffered`). An all-windows viewer loses it from the list instead.
    func windowWithdrawn(_ id: Foundation.UUID) {
        let hubs = (catalogs[id]?.hubs ?? []) + (relays[id]?.hubs ?? [])
        let reason = OriginCatalogRefusal.notOffered(host: hostName)
        for stream in catalogStreams where hubs.contains(where: stream.serves) { stream.refuse(reason: reason, final: false) }
        endRelayed(id)
        windowsMayHaveChanged()
    }

    /// serverCatalogMoved republishes server window `key`'s relay once its mirror took a revision; a snapshot that
    /// makes it a relay itself withdraws it.
    func serverCatalogMoved(_ key: String, snapshot: Bool) {
        let id = NativeControl.remoteWindowID(key)
        guard let relay = relays[id] else {
            if snapshot { windowsMayHaveChanged() }
            return
        }
        relay.mirrorMoved()
        if snapshot, relay.mirror?.catalog?.relay == true { windowWithdrawn(id) }
        if snapshot { windowsMayHaveChanged() }
    }

    /// serverCatalogStateChanged withdraws server window `key` from its viewers once its stream to its server is down.
    func serverCatalogStateChanged(_ key: String, _ state: RemoteCatalogMirror.State) {
        switch state {
        case .disconnected, .refused: windowWithdrawn(NativeControl.remoteWindowID(key))
        case .connecting, .connected: windowsMayHaveChanged()
        }
    }

    /// refreshEvidence joins `zmx list` with every window's claims, on the main actor as agterm-win's other `zmx list` reads.
    @discardableResult
    func refreshEvidence() -> Bool {
        guard let observed = NativeApp.zmxClient.listSessions() else { return false }
        let walk = NativeApp.zmxClaims
        let evidence = CatalogPaneEvidence(inventory: ZmxInventory.join(observed: observed, claims: walk.claims, inventoryComplete: walk.complete))
        self.evidence = evidence
        for catalog in catalogs.values where catalog.projection.evidence != evidence { catalog.projection.evidence = evidence }
        return true
    }

    /// subscribe answers `catalog.subscribe` on `client`, then keeps the connection as a catalog stream; false when it
    /// refused, and the caller closes the connection.
    nonisolated static func subscribe(_ client: Int32, reply: (ControlResponse) -> Bool) -> Bool {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var response = ControlResponse(ok: false, error: "internal")
        Task { @MainActor in
            // Outside Live sessions only server windows are served (`origin`), which need no local daemon listing.
            let listed = shared.versions.live != true || shared.refreshEvidence()
            response = ControlResponse(ok: listed, error: listed ? nil : "could not list live sessions")
            answer.signal()
        }
        answer.wait()
        guard reply(response), response.ok else { return false }
        Task { @MainActor in shared.adoptCatalogStream(descriptor: client) }
        return true
    }

    /// request runs `catalog.op` and every request carrying an operation id through its window's receipt book; nil for
    /// any other request.
    func request(_ request: ControlRequest) async -> ControlResponse? {
        guard request.args?.opID != nil || request.cmd == .catalogOp else { return nil }
        let book: CatalogOperationBook
        let host: any CatalogOperationHost
        let local: Bool
        switch self.origin(request.args?.window) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message(host: hostName))
        case .success(.local(let window, let store)):
            refreshEvidence()
            let catalog = catalog(window, store: store)
            book = catalog.book
            local = true
            host = catalog.operation(store: { NativeApp.shells.first { $0.windowID == window }?.localStore }, run: Self.runUnselected)
        case .success(.relay(let key)):
            guard let relay = self.relay(key) else { return ControlResponse(ok: false, error: OriginCatalogRefusal.closed(key).message(host: hostName)) }
            book = relay.book
            local = false
            host = relay.operation(run: Self.runUnselected)
        }
        if request.cmd == .catalogOp {
            guard let id = request.target, CatalogReceipt.isValidOpID(id) else {
                return ControlResponse(ok: false, error: "catalog.op requires an operation id")
            }
            guard (request.args?.epoch == nil) == (request.args?.rev == nil) else {
                return ControlResponse(ok: false, error: "catalog.op takes epoch and rev together")
            }
            let position = request.args?.epoch.flatMap { epoch in request.args?.rev.map { CatalogPosition(epoch: epoch, rev: $0) } }
            return book.lookup(id, sent: position, host: host)
        }
        guard let opID = request.args?.opID else { return nil }
        let response = await book.serve(request, opID: opID, host: host)
        if local { refreshEvidence() }
        return response
    }

    /// runUnselected runs a viewer's operation as a request here, leaving the window's selection where it is.
    private static func runUnselected(_ request: ControlRequest) async -> ControlResponse {
        var plain = request
        if [.sessionNew, .sessionCompanionNew, .sessionCompanionDuplicate].contains(request.cmd) {
            var args = plain.args ?? ControlArgs()
            args.noSelect = true
            plain.args = args
        }
        return await NativeApp.handle(plain)
    }
}

extension NativeOrigin: OverlayJobStreamHost {
    /// runJob answers `session.overlay.job.run` on `client`, then hands the connection to the claimed job; false when it
    /// refused, and the caller closes the connection.
    nonisolated static func runJob(_ client: Int32, target: String?, token: String?, reply: (ControlResponse) -> Bool) -> Bool {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var response = ControlResponse(ok: false, error: "internal")
        Task { @MainActor in
            if let target, let relayed = shared.relayedJob(target, token: token) {
                response = relayed
            } else if let target, Foundation.UUID(uuidString: target) != nil {
                response = shared.claimJobStream(target, token: token)
            } else {
                response = ControlResponse(ok: false, error: target == nil ? "session.overlay.job.run requires a job id" : "invalid job id")
            }
            answer.signal()
        }
        answer.wait()
        guard let job = target, response.ok else {
            _ = reply(response)
            return false
        }
        guard reply(response) else {
            Task { @MainActor in shared.overlayJobs.helperGone(job) }
            return false
        }
        Task { @MainActor in shared.adoptOverlayJobStream(descriptor: client, job: job) }
        return true
    }
}

/// The pages a session hands to the Mac leading its pane, served back to that Mac over `session.overlay.page.serve`,
/// as agterm-linux b1445afb's `LinuxPageServeHost` and `ControlServer+PageServe` do.
extension NativeOrigin: PageServeHost {
    private var openPageStores: [AppStore] { NativeApp.shells.filter { $0.serverName == nil }.map(\.localStore) }

    /// emitPageEvent records an `agterm.emit` of a page this origin handed to a Mac, in the session holding it now, as a
    /// Mac's `ControlServer.emitPageEvent` does (upstream #1493). This host hands out no page attachments.
    func emitPageEvent(_ event: PageEvent, from stream: PageServeStream) -> Bool {
        let none = PageAttachmentBook(clock: Date.init, servedPage: { _, _ in nil })
        return openPageStores.contains { $0.emitRemotePageEvent(event, from: stream, attachments: none) }
    }

    func claimRemotePage(token: String) -> (page: Foundation.UUID, served: PageServeClaim)? {
        for store in openPageStores {
            guard let claim = store.claimRemotePage(token: token) else { continue }
            return (claim.overlay.id, PageServeClaim(source: claim.overlay.source, links: claim.overlay.markdownLinks, log: claim.overlay.textLog))
        }
        return nil
    }

    /// remotePagePlace is where page `page` is reserved now, nil once it ended or the stream it was handed to is gone.
    func remotePagePlace(_ page: Foundation.UUID) -> (session: Foundation.UUID, pane: OverlayPane?, window: Foundation.UUID?)? {
        for shell in NativeApp.shells where shell.serverName == nil {
            for session in shell.localStore.workspaces.flatMap(\.sessions) {
                guard let slot = session.remoteOverlays.slot(job: page.uuidString), slot.page != nil,
                      let owner = slot.owner, presentationHub.isConnected(owner: owner) else { continue }
                return (session.id, slot.pane, shell.windowID)
            }
        }
        return nil
    }

    func endRemotePage(_ page: Foundation.UUID) {
        for shell in NativeApp.shells where shell.serverName == nil {
            for session in shell.localStore.workspaces.flatMap(\.sessions) {
                guard let slot = session.remoteOverlays.slot(job: page.uuidString) else { continue }
                shell.localStore.closeRemoteOverlay(session.id, pane: slot.pane)
                shell.setNeedsRebuild()
                return
            }
        }
    }

    func reofferLostPage(_ page: Foundation.UUID) -> Bool { openPageStores.contains { $0.remotePageLost(page) } }
    func isCurrentPageClaim(_ page: Foundation.UUID, token: String) -> Bool {
        openPageStores.lazy.compactMap { $0.remotePageClaimToken(page) }.first == token
    }
    func isPageCandidateClaim(_ page: Foundation.UUID, token: String) -> Bool {
        openPageStores.contains { $0.pageCandidateClaimed(page, token: token) }
    }
    func commitPageCandidate(_ page: Foundation.UUID, token: String) -> PageMove? {
        for store in openPageStores {
            if let move = store.commitPageCandidate(page, token: token) { return move }
        }
        return nil
    }
    func finishPageMove(_ move: PageMove) { openPageStores.forEach { $0.finishPageMove(move) } }
    func pageCandidateFailed(_ page: Foundation.UUID, token: String) -> Bool {
        openPageStores.contains { $0.failPageCandidate(page, token: token) }
    }

    func dispatchPageBridge(_ request: ControlRequest) async -> ControlResponse? { await NativeApp.handle(request) }

    nonisolated static func pageMimeType(_ path: String) -> String {
        mimeTypes[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
    }

    // agterm-server's table: Windows keeps no MIME database a plain process can read without the registry
    private nonisolated static let mimeTypes = [
        "html": "text/html", "htm": "text/html", "css": "text/css", "js": "text/javascript", "mjs": "text/javascript",
        "json": "application/json", "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg",
        "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "ico": "image/x-icon", "txt": "text/plain",
        "md": "text/markdown", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "wasm": "application/wasm", "xml": "application/xml", "pdf": "application/pdf", "mp4": "video/mp4",
        "webm": "video/webm", "mp3": "audio/mpeg", "wav": "audio/wav",
    ]

    /// schedulePageClaimExpiry ends every file page whose channel was not claimed in time, once `seconds` passed.
    func schedulePageClaimExpiry(after seconds: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((seconds + 0.1) * 1_000_000_000))
            guard let self else { return }
            for store in openPageStores { store.expireRemotePageClaims() }
        }
    }

    /// servePage answers `session.overlay.page.serve` on `client`, then keeps the connection as the page's channel; false
    /// when it refused, and the caller closes the connection.
    nonisolated static func servePage(_ client: Int32, token: String?, reply: (ControlResponse) -> Bool) -> Bool {
        guard let token, !token.isEmpty else {
            _ = reply(ControlResponse(ok: false, error: "page-serve requires a token"))
            return false
        }
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var response = ControlResponse(ok: false, error: "page not claimable")
        Task { @MainActor in
            response = shared.relayedPage(token) ?? shared.claimPageStream(token)
            answer.signal()
        }
        answer.wait()
        let written = reply(response)
        guard response.ok, let page = response.result?.id.flatMap(Foundation.UUID.init(uuidString:)) else { return false }
        Task { @MainActor in
            if written { shared.adoptPageServeStream(descriptor: client, page: page, token: token) } else { shared.pageClaimUnanswered(page, token: token) }
        }
        return written
    }
}

extension NativeOrigin: PresentationStreamHost {
    private var localStores: [AppStore] { NativeApp.shells.filter { $0.serverName == nil }.map(\.localStore) }

    private func localShell(forSession id: Foundation.UUID) -> NativeShell? {
        NativeApp.shells.first { $0.serverName == nil && $0.localStore.session(withID: id) != nil }
    }

    func localStore(forSession id: Foundation.UUID) -> AppStore? {
        localStores.first { $0.session(withID: id) != nil || $0.pendingCloseSession(withID: id) != nil }
    }

    func presentationSourceExists(_ session: Foundation.UUID) -> Bool {
        localStore(forSession: session) != nil || relayedRemote(forSession: session) != nil
    }

    /// presentationSnapshot carries an empty respawn count in this run's epoch for a local session: agterm-win does not
    /// watch a daemon's owner respawn yet, so a viewer never sees a count go back. A relayed session's is the far host's.
    func presentationSnapshot(forSession id: Foundation.UUID) -> PresentationSnapshot {
        guard let store = localStore(forSession: id) else {
            return relayedRemote(forSession: id)?.relayedSnapshot(id) ?? PresentationSnapshot(status: nil, hud: nil)
        }
        var snapshot = store.presentationSnapshot(forSession: id)
        snapshot.respawns = PresentationRespawns(epoch: epoch, generations: [:])
        return snapshot
    }

    /// publishAppearance gives phones the look terminals draw with now while Settings ▸ Phones shares it, and `.empty`,
    /// the phone's own look, otherwise, as a Mac's `ControlServer.phoneAppearance`; the hub sends only a change.
    func publishAppearance() {
        presentationHub.publishAppearance(NativeApp.settings.phonesUseTheme == true ? TerminalTheme.phoneLook(NativeTerminal.theme, cursor: NativeTerminal.cursor, sidebar: Self.sidebarColor) : .empty)
    }

    /// sidebarColor is the sidebar's color as the window draws it, without High Contrast, which a phone does not follow.
    static var sidebarColor: UInt32 {
        ChromePalette.recompute(theme: TerminalAppearance.selected, sidebarTint: NativeApp.settings.sidebarTint,
                                sidebarShift: TerminalAppearance.sidebarShift).sbBg
    }

    /// prepareForPresentationStream puts the hub on every local window's store, as the Linux host's
    /// `attachPresentationHub` does on each adoption, so a window opened since publishes too.
    func prepareForPresentationStream() {
        for store in localStores {
            if store.presentationHub !== presentationHub { store.presentationHub = presentationHub }
            if store.overlayJobs !== overlayJobs { store.overlayJobs = overlayJobs }
        }
        if !presentationWired {
            presentationWired = true
            presentationHub.onOwnerLost = { [weak self] id, owner in self?.presenterLost(forSession: id, owner: owner) }
            presentationHub.onPresenterFrame = { [weak self] id, sender, body in self?.receivePresenterFrame(body, forSession: id, from: sender) }
            presentationHub.onOpenWork = { [weak self] id in self?.reconcileOpenWork(forSession: id) }
            presentationHub.kindCap = { [weak self] id in self?.relayedRemote(forSession: id) == nil ? nil : Self.relayedKinds }
            RemotePageEnds.shared.onEnd = { [weak self] page in self?.pageChannelEnded(page) }
            RemotePageEnds.shared.onWithdrawn = { [weak self] page in self?.pageChannelEnded(page) }
            overlayJobs.onFinished = { [weak self] job in
                self?.pendingJobCancels.remove(job.id)
                guard let shell = self?.localShell(forSession: job.session) else { return }
                shell.localStore.finishRemoteOverlay(job)
                shell.setNeedsRebuild()
            }
            mailRelay.start()
        }
        dropOrphanedPresentationStreams()
        trackOpenWorkPlaces()
    }

    private func pageChannelEnded(_ page: Foundation.UUID) {
        pendingPageClaims = pendingPageClaims.filter { $0.value.page != page }
        pageServeStreams.removeValue(forKey: page)?.shutdown()
    }

    private func presenterLost(forSession id: Foundation.UUID, owner: Int) {
        guard let shell = localShell(forSession: id) else { return relayedOwnerLost(forSession: id, owner: owner) }
        shell.localStore.remoteOverlayOwnerLost(forSession: id, owner: owner)
        shell.setNeedsRebuild()
    }

    /// receivePresenterFrame applies what a viewer's presenter sent, as agterm-linux b1445afb's
    /// `LinuxPresenterFrameRouter` does.
    private func receivePresenterFrame(_ body: PresentationFrame.Body, forSession id: Foundation.UUID, from sender: Int) {
        guard let shell = localShell(forSession: id) else { return relayedPresenterFrame(body, forSession: id, from: sender) }
        let store = shell.localStore
        switch body {
        case .askResolve(let answer): store.resolveRemoteAsk(answer, forSession: id)
        case .pickResolve(let answer): SessionPickBook.shared.resolveRemote(answer, session: id)
        case .pickRejected(let ref):
            SessionPickBook.shared.handBack(session: id, owner: ref.owner, refused: ref, to: shell.pickController, window: shell.windowID)
            shell.syncInteractions()
        case .statusClear(let clear): store.applyPresenterClear(clear, forSession: id, reset: NativeApp.settings.agentStatus.reset)
        case .statusSeen(let seen): store.applyPresenterSeen(seen, forSession: id, badgeReset: NativeApp.settings.notifications.effectiveBadgeReset)
        // a refused ask is not a lost presenter: its overlay jobs stay with it
        case .askRejected(let ref) where store.isPresentingRemotely(ref, forSession: id):
            shell.takeBackRemoteAsk(forSession: id, owner: ref.owner)
        case .overlayRejected(let change): store.rejectRemoteOverlay(change.job, forSession: id, from: sender)
        case .overlayClosed(let change): store.remoteOverlaySurfaceClosed(change.job, forSession: id, from: sender)
        case .pageState, .pageResult, .pageRejected, .pageClosed:
            if case .pageRejected(let change) = body { log(.warn, "origin: presenter refused page \(change.page): \(change.reason ?? "no reason")") }
            store.receiveRemotePageFrame(body, forSession: id, from: sender)
        default: return
        }
        // the window draws status, badges and slots from the store session, which only it knows changed
        shell.setNeedsRebuild()
    }

    /// reconcileOpenWork moves a session's open ask, pick and overlays to where its pane lead now is, as agterm-linux's
    /// `LinuxOpenWork` does.
    private func reconcileOpenWork(forSession id: Foundation.UUID) {
        guard let shell = localShell(forSession: id) else { return reconcileRelayed(id) }
        if shell.localStore.reconcileOpenWork(forSession: id, local: shell.openWorkLocal).offered {
            scheduleOverlayJobExpiry(after: OverlayJobs.launchWindow)
            schedulePageClaimExpiry(after: AppStore.pageClaimWindow)
        }
        shell.syncInteractions()
        shell.setNeedsRebuild()
        trackOpenWorkPlaces()
    }

    /// trackOpenWorkPlaces schedules a placement pass for every presented session once what decides a place changes:
    /// a pane's lead, the window's modal slot or selection, or the session's ask and overlay slots.
    private func trackOpenWorkPlaces() {
        openWorkTracking &+= 1
        let generation = openWorkTracking
        withObservationTracking {
            for id in presentationHub.subscribedSessions {
                guard let shell = localShell(forSession: id), let session = shell.localStore.session(withID: id) else { continue }
                for pane in [session.paneIdentity, session.splitPaneIdentity].compactMap({ $0 }) { _ = ZmxLeadBook.shared.role(pane: pane) }
                _ = shell.pickController.modalPending
                _ = shell.localStore.selectedSessionID
                _ = session.askPending
                _ = (session.overlayActive, session.hudActive)
            }
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                for id in presentationHub.subscribedSessions { presentationHub.scheduleOpenWork(id) }
                if openWorkTracking == generation { trackOpenWorkPlaces() }
            }
        }
    }

    /// present answers `zmx.present` on `client`, then keeps the connection as a presentation stream; false when it
    /// refused, and the caller closes the connection.
    nonisolated static func present(_ client: Int32, target: String?, reply: (ControlResponse) -> Bool) -> Bool {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var response = ControlResponse(ok: false, error: "internal")
        Task { @MainActor in
            // a relayed session is served by this hub too, from the server window's own stream to its host (NativeOrigin+Relay)
            if let id = target.flatMap(Foundation.UUID.init(uuidString:)), shared.relayedRemote(forSession: id) != nil {
                response = ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            } else {
                response = NativeControl.openPresentation(target, in: shared.localStores)
            }
            answer.signal()
        }
        answer.wait()
        guard reply(response), response.ok, let id = response.result?.id.flatMap(Foundation.UUID.init(uuidString:)) else { return false }
        Task { @MainActor in shared.adoptPresentationStream(descriptor: client, session: id) }
        return true
    }
}
