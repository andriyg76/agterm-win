import Foundation
import agtermCore

/// What this Mac does for the viewers of a relayed window (#763), a server window it shows to other hosts, as
/// agterm-win's `NativeOrigin+Relay` does. Presentation rides this Mac's own hub, fed by the server window's streams to
/// the far host: the hub serves the far host's state, `relayedWork` hands the work the far host gives this Mac to the
/// viewer leading its pane, and this Mac reports those leads to the far host as its own. Only a pane attach is per
/// viewer: the command to the far host that the asking agtermctl runs, as for the jobs, pages and pastes handed down.
extension ControlServer {
    struct RelayHost {
        let window: UUID
        let host: String
        let catalog: CatalogSnapshot
    }

    struct RelayRefusal: Error {
        let message: String
    }

    /// relayAgtermctl is the agtermctl a viewer's attach line runs on this Mac: the bundled one, else PATH's.
    static var relayAgtermctl: String { CLIInstaller.bundledTool?.path ?? CLIInstall.toolName }

    /// relayVersions is what a relayed window's catalog carries: no `checkedClose`, which serves only this Mac's own
    /// windows, so a phone offers no Close Session there rather than one that always fails.
    var relayVersions: CatalogVersions {
        var relayed = macCatalogVersions
        relayed.checkedClose = nil
        return relayed
    }

    /// relaysItself is whether server window `id` relays a catalog itself, nil while it has none to serve: closed, not
    /// connected, or not given a snapshot yet.
    func relaysItself(_ id: UUID) -> Bool? {
        guard let mirror = remoteCatalogs[id]?.actions.mirror, mirror.state == .connected, let catalog = mirror.catalog else { return nil }
        return catalog.relay == true
    }

    /// relayCatalog is server window `id`'s relayed catalog, bound to its open mirror; nil while it has none.
    func relayCatalog(_ id: UUID) -> RelayCatalog? {
        guard let mirror = remoteCatalogs[id]?.actions.mirror else { return nil }
        let relay = relayCatalogs[id] ?? {
            let created = RelayCatalog(window: id, agtermctl: Self.relayAgtermctl, epoch: originEpoch + ".relay", staleTimeout: 30,
                                       shape: originShape, versions: relayVersions)
            relayCatalogs[id] = created
            return created
        }()
        if relay.mirror !== mirror { relay.bind(mirror) }
        return relay
    }

    /// relayHost is relayed window `id`'s server window while this Mac serves it; else why not.
    func relayHost(_ id: UUID) -> Result<RelayHost, RelayRefusal> {
        switch originSource(id.uuidString) {
        case .failure(let refusal): return .failure(RelayRefusal(message: refusal.message(host: originHostName)))
        case .success(.own): return .failure(RelayRefusal(message: OriginCatalogRefusal.notOffered(host: originHostName)))
        case .success(.relay(let window)):
            guard let mirror = remoteCatalogs[window]?.actions.mirror, RelayCatalog.isServable(mirror), let catalog = mirror.catalog else {
                return .failure(RelayRefusal(message: OriginCatalogRefusal.notOffered(host: originHostName)))
            }
            return .success(RelayHost(window: window, host: mirror.host, catalog: catalog))
        }
    }

    /// zmxRelay answers `zmx.relay` from this Mac's agtermctl serving another host's viewer of a relayed window.
    func zmxRelay(_ relay: ControlZmxRelay) -> ControlResponse {
        switch relayHost(relay.window) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let found): return relay.answer(host: found.host, catalog: found.catalog)
        }
    }

    /// relayedWindow is the relayed window serving session `id` to this Mac's viewers, nil for any other session.
    func relayedWindow(forSession id: UUID) -> UUID? {
        for window in relayCatalogs.keys {
            guard case .success(let found) = relayHost(window),
                  found.catalog.workspaces.contains(where: { $0.sessions.contains { $0.id == id } }) else { continue }
            return window
        }
        return nil
    }

    /// isServerWindowRow is whether session `id` is a row of one of this Mac's server windows, whose stream frames are
    /// folded for viewers of the window once it is shown to other hosts.
    func isServerWindowRow(_ id: UUID) -> Bool {
        guard let store = library.store(forSession: id), let window = library.windowID(for: store),
              let source = library.windows.first(where: { $0.id == window })?.source else { return false }
        return source.originWindow == nil
    }

    static var relayedKinds: Set<String> { PresentationHub.relayedKinds(speaking: PresentationHub.supportedKinds) }

    /// relayFrame folds what the far host sent on session `id`'s stream and passes the change to this Mac's viewers.
    /// A status frame goes out from `relayedStatusSince`, which the stream calls next with the frame's stamp.
    func relayFrame(_ body: PresentationFrame.Body, session id: UUID) {
        guard isServerWindowRow(id) else { return }
        if case .ended = body { return relayedEnded(id) }
        var state = relayedPresentations[id] ?? RelayedPresentationState()
        let deltas = state.take(body)
        relayedPresentations[id] = state
        if case .status = body {
            relayedStatusPending.insert(id)
            return
        }
        for delta in deltas {
            let stamp: Double? = if case .status = delta { state.statusSince } else { nil }
            presentationHub.publish(delta, session: id, statusSince: stamp)
        }
        presentationHub.setUpstreamLeadDevices(state.leadDevices, session: id)
    }

    /// relayedStatusSince stamps relayed session `id`'s status with the far host's `stamp` and sends it to the viewers.
    func relayedStatusSince(_ stamp: Double?, session id: UUID) {
        guard relayedStatusPending.remove(id) != nil, var state = relayedPresentations[id] else { return }
        let status = state.snapshot().status
        for delta in state.take(.status(status), statusSince: stamp) { presentationHub.publish(delta, session: id, statusSince: stamp) }
        relayedPresentations[id] = state
    }

    /// relayedEnded tells relayed session `id`'s viewers the far host removed it for good.
    func relayedEnded(_ id: UUID) {
        PresentationEnds.shared.record([id])
        relayedWork.end(session: id)
        presentationHub.end(sessions: [id])
    }

    /// relayedStreamStopped drops what session `id`'s stream to the far host folded and handed down.
    func relayedStreamStopped(_ id: UUID) {
        relayedPresentations[id] = nil
        relayedStatusPending.remove(id)
        relayedWork.end(session: id)
    }

    /// relayHandDown gives what the far host handed this Mac to the viewer leading its pane; else `here` shows it in the
    /// server window, false when it cannot.
    func relayHandDown(_ request: PresentationFrame.Body, session id: UUID, here: () -> Bool) -> Bool {
        if let window = relayedWindow(forSession: id),
           relayedWork.handDown(request, session: id, window: window, primary: catalogPanes(id).first) != .host {
            return true
        }
        if here() { return true }
        relayedWork.answeredHere(request, session: id)
        return false
    }

    /// relayedDownstream hands the far host's follow-up to the viewer holding that work; false to apply it here.
    func relayedDownstream(_ body: PresentationFrame.Body, session id: UUID) -> Bool {
        relayedWork.downstream(body, session: id)
    }

    /// answerOrigin sends one frame up session `id`'s stream, dropping an ask or pick answered here from `relayedWork`.
    func answerOrigin(_ body: PresentationFrame.Body, forSession id: UUID) {
        relayedWork.answeredHere(body, session: id)
        remoteClients[id]?.answer(body)
    }

    /// catalogPanes are server session `id`'s panes as its window's catalog lists them, its primary first.
    func catalogPanes(_ id: UUID) -> [UUID] {
        guard let store = library.store(forSession: id), let window = library.windowID(for: store),
              let catalog = remoteCatalogs[window]?.actions.mirror.catalog else { return [] }
        return catalog.workspaces.lazy.flatMap(\.sessions).first { $0.id == id }?.panes.map(\.identity) ?? []
    }

    /// relayedLeads are the panes of session `id` this Mac's viewers lead, which this Mac reports leading.
    func relayedLeads(_ id: UUID) -> Set<UUID> {
        Set(catalogPanes(id).filter { presentationHub.leadClaimant(session: id, pane: $0) != nil })
    }

    /// relayedViewed are the panes of session `id` this Mac's viewers show while in use.
    func relayedViewed(_ id: UUID) -> Set<UUID> {
        Set(catalogPanes(id).filter { presentationHub.viewed(session: id, pane: $0) })
    }

    /// relayedSound hands a status sound to the viewer leading session `id`'s primary pane; false to play it here.
    func relayedSound(_ sound: PresentationSound, session id: UUID) -> Bool {
        guard relayedWindow(forSession: id) != nil, let primary = catalogPanes(id).first,
              let owner = presentationHub.leadClaimant(session: id, pane: primary) else { return false }
        return presentationHub.send(.sound(sound), toOwner: owner)
    }

    /// relayedPresenterFrame takes what a viewer sent about relayed session `id`: work handed down answers the far host
    /// under this Mac's owner, a refusal gives it to this Mac, and a clear, seen or click goes up as is.
    func relayedPresenterFrame(_ body: PresentationFrame.Body, forSession id: UUID, from sender: Int) {
        switch body {
        case .statusClear, .statusSeen, .linkClick: answerOrigin(body, forSession: id)
        default:
            switch relayedWork.upstream(body, session: id, from: sender) {
            case .send(let answer)?: answerOrigin(answer, forSession: id)
            case .show(let request)?: showRelayedHere(request, session: id)
            case nil: return
            }
        }
    }

    func relayedOwnerLost(forSession id: UUID, owner: Int) {
        for outcome in relayedWork.ownerLost(session: id, owner: owner) {
            switch outcome {
            case .send(let answer): answerOrigin(answer, forSession: id)
            case .show(let request): showRelayedHere(request, session: id)
            }
        }
        remoteClients[id]?.refreshLeads()
    }

    /// reconcileRelayed tells the far host which of relayed session `id`'s panes this Mac now leads, and moves its asks
    /// and picks between this Mac and the viewers as the lead moved among them, which the far host cannot see.
    func reconcileRelayed(_ id: UUID) {
        remoteClients[id]?.refreshLeads()
        let moved = relayedWork.reconcile(session: id, primary: catalogPanes(id).first)
        for dismissal in moved.dismiss {
            switch dismissal {
            case .askDismiss(let ref): library.store(forSession: id)?.dismissReplicaAsk(ref, forSession: id)
            case .pickDismiss(let ref): SessionPickBook.shared.dismissReplica(ref, session: id)
            default: continue
            }
        }
        for request in moved.show { showRelayedHere(request, session: id) }
    }

    /// showRelayedHere shows an ask or pick of relayed session `id` in its server window here, refusing it to the far
    /// host when it cannot be shown.
    func showRelayedHere(_ request: PresentationFrame.Body, session id: UUID) {
        switch request {
        case .askRequest(let ask):
            guard !showReplicaAsk(ask, forSession: id) else { return }
            answerOrigin(.askRejected(PresentationAskRef(id: ask.id, owner: ask.owner, offer: ask.offer)), forSession: id)
        case .pickRequest(let pick):
            guard !showReplicaPick(pick, forSession: id) else { return }
            answerOrigin(.pickRejected(PresentationPickRef(id: pick.id, owner: pick.owner, offer: pick.offer)), forSession: id)
        default: return
        }
    }

    /// relayedJob refuses a relayed host's overlay job with the command that runs it there; nil for any other job.
    func relayedJob(_ job: String, token: String?) -> ControlResponse? {
        guard let window = relayedWork.window(ofJob: job) else { return nil }
        return redirect(window) { try RemoteSession.runJobCommand(host: $0, job: job, token: token) }
    }

    /// relayedPage refuses a relayed host's page token with the command that serves it there; nil for any other token.
    func relayedPage(_ token: String) -> ControlResponse? {
        guard let window = relayedWork.window(ofPageToken: token) else { return nil }
        return redirect(window) { try RemoteSession.pageServeCommand(host: $0, token: token) }
    }

    private func redirect(_ window: UUID, command: (String) throws -> [String]) -> ControlResponse {
        switch relayHost(window) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let found): return ControlRelayCommand.redirect(window: window, host: found.host, command: command)
        }
    }

    /// serverCatalogMoved republishes server window `id`'s relay once its mirror took a revision; a snapshot that makes
    /// it a relay itself withdraws it.
    func serverCatalogMoved(_ id: UUID, snapshot: Bool) {
        if let relay = relayCatalogs[id] {
            relay.mirrorMoved()
            if snapshot, relay.mirror?.catalog?.relay == true { originWindowWithdrawn(id) }
        }
        if snapshot { trackOriginWindows() }
    }

    /// serverCatalogStateChanged withdraws server window `id` from its viewers once its stream to its server is down or
    /// resubscribing, when the catalog they hold goes stale; a fresh snapshot offers it again.
    func serverCatalogStateChanged(_ id: UUID, _ state: RemoteCatalogMirror.State) {
        switch state {
        case .disconnected, .refused, .connecting: originWindowWithdrawn(id)
        case .connected: trackOriginWindows()
        }
    }

    /// originWindowWithdrawn refuses the viewers of window `id`, hidden from other hosts, closed, or a server window
    /// whose catalog is gone, without ending their retries (`OriginCatalogRefusal.notOffered`), and ends what a relayed
    /// window's viewers reach its host through; a relayed attach, job or page ends at its next check.
    func originWindowWithdrawn(_ id: UUID) {
        let hubs = (originCatalogs[id]?.hubs ?? []) + (relayCatalogs[id]?.hubs ?? [])
        let reason = OriginCatalogRefusal.notOffered(host: originHostName)
        for stream in catalogStreams where hubs.contains(where: stream.serves) { stream.refuse(reason: reason, final: false) }
        // the far host may still count this Mac its presenter, so handed-down work comes back here or is refused to it
        var sessions: Set<UUID> = []
        for (session, outcome) in relayedWork.withdraw(window: id) {
            sessions.insert(session)
            switch outcome {
            case .send(let answer): answerOrigin(answer, forSession: session)
            case .show(let request): showRelayedHere(request, session: session)
            }
        }
        dropOrphanedPresentationStreams()
        for session in sessions { remoteClients[session]?.refreshLeads() }
        trackOriginWindows()
    }
}
