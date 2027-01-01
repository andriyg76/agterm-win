import AgtermWinKit
import Foundation
import agtermCore

/// What this host does for the viewers of a relayed window (#763), a server window it shows to other hosts.
/// Presentation rides this host's own hub, fed by the server window's stream to the far host: the hub serves the far
/// host's state to the viewers, this host hands the work the far host gives it to the viewer leading its pane, and
/// reports those leads to the far host as its own. Only a pane attach is per viewer, as for a local pane: the command to
/// the far host that the asking agtermctl runs, as for the overlay jobs, pages and pastes handed down.
extension NativeOrigin {
    struct RelayHost {
        let key: String
        let host: String
        let catalog: CatalogSnapshot
    }

    struct RelayRefusal: Error {
        let reason: String
    }

    /// relayHost is relayed window `id`'s server window while this host serves it; else why not.
    func relayHost(_ id: Foundation.UUID) -> Result<RelayHost, RelayRefusal> {
        switch origin(id.uuidString) {
        case .failure(let refusal): return .failure(RelayRefusal(reason: refusal.message(host: hostName)))
        case .success(.local): return .failure(RelayRefusal(reason: OriginCatalogRefusal.notOffered(host: hostName)))
        case .success(.relay(let key)):
            guard let remote = NativeApp.serverShell(key)?.serverRemote, RelayCatalog.isServable(remote.mirror),
                  let catalog = remote.mirror.catalog else {
                return .failure(RelayRefusal(reason: OriginCatalogRefusal.notOffered(host: hostName)))
            }
            return .success(RelayHost(key: key, host: remote.host.name, catalog: catalog))
        }
    }

    /// relay answers `zmx.relay`: the command to the window's host for an attach or a paste, or whether a running one
    /// may go on.
    func relay(_ relay: ControlZmxRelay) -> ControlResponse {
        let found: RelayHost
        switch relayHost(relay.window) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.reason)
        case .success(let host): found = host
        }
        let pane = relay.daemon.flatMap { RelayCatalog.pane(named: $0, in: found.catalog) }
        if relay.daemon != nil, pane == nil { return ControlResponse(ok: false, error: "the session is gone from the window") }
        let argv: [String]
        do {
            switch relay.kind {
            case .check: return ControlResponse(ok: true)
            case .attach:
                guard let pane else { return ControlResponse(ok: false, error: "zmx.relay attach requires a daemon") }
                argv = try RemoteSession.attachCommand(host: found.host, endpoint: pane.endpoint, daemon: pane.daemon, lead: relay.lead)
            case .paste: argv = try RemoteSession.pasteReceiveCommand(host: found.host)
            }
        } catch {
            return ControlResponse(ok: false, error: "no command reaches the window's host: \(error)")
        }
        var result = ControlResult()
        result.relay = ControlRelayCommand(argv: argv, window: relay.window.uuidString, daemon: relay.daemon)
        return ControlResponse(ok: true, result: result)
    }

    /// relayedRemote is the server window serving relayed session `id` to this host's viewers, nil for any other session.
    func relayedRemote(forSession id: Foundation.UUID) -> RemoteWindow? {
        for window in relayedWindows {
            guard case .success(let found) = relayHost(window), found.catalog.workspaces.contains(where: { $0.sessions.contains { $0.id == id } }) else {
                continue
            }
            return NativeApp.serverShell(found.key)?.serverRemote
        }
        return nil
    }

    /// relayedKinds are what this host agrees with a viewer of a relayed session: what it speaks to the far host, which it
    /// forwards, and a phone's `asks.only`, which it honors itself. A held question stays with the far host's phones.
    static var relayedKinds: Set<String> {
        Set(WindowsPresentation.kinds).union([PresentationHub.asksOnlyKind]).subtracting([PresentationHub.heldQuestionKind])
    }

    /// publishRelayed sends relayed session `id`'s viewers what the far host's frames changed, and the devices it names
    /// as its panes' leads.
    func publishRelayed(_ deltas: [PresentationFrame.Body], leadDevices: [Foundation.UUID: PresentationDevice], session id: Foundation.UUID) {
        for body in deltas { presentationHub.publish(body, session: id) }
        presentationHub.setUpstreamLeadDevices(leadDevices, session: id)
    }

    /// relayedEnded tells relayed session `id`'s viewers the far host removed it for good.
    func relayedEnded(_ id: Foundation.UUID) {
        PresentationEnds.shared.record([id])
        relayedWork.end(session: id)
        presentationHub.end(sessions: [id])
    }

    /// relayedLeads are the far host's `panes` of relayed session `id` this host's viewers lead, which this host reports
    /// leading, so the far host hands their work here.
    func relayedLeads(_ id: Foundation.UUID, panes: [Foundation.UUID]) -> Set<Foundation.UUID> {
        Set(panes.filter { presentationHub.leadClaimant(session: id, pane: $0) != nil })
    }

    /// relayedViewed are the `panes` of relayed session `id` this host's viewers show while in use.
    func relayedViewed(_ id: Foundation.UUID, panes: [Foundation.UUID]) -> Set<Foundation.UUID> {
        Set(panes.filter { presentationHub.viewed(session: id, pane: $0) })
    }

    /// relayedSound hands a status sound the far host gave this host to the viewer leading session `id`'s `primary` pane;
    /// false to play it here.
    func relayedSound(_ sound: PresentationSound, session id: Foundation.UUID, primary: Foundation.UUID?) -> Bool {
        guard let primary, let owner = presentationHub.leadClaimant(session: id, pane: primary) else { return false }
        return presentationHub.send(.sound(sound), toOwner: owner)
    }

    /// relayedPresenterFrame takes what a viewer sent about relayed session `id`: work handed down answers the far host
    /// under this host's owner, a refusal or a lost viewer gives it to this host, and a clear, seen or click goes up as is.
    func relayedPresenterFrame(_ body: PresentationFrame.Body, forSession id: Foundation.UUID, from sender: Int) {
        guard let remote = relayedRemote(forSession: id) else { return }
        switch body {
        case .statusClear, .statusSeen, .linkClick: remote.answerPresentation(id, body)
        default:
            switch relayedWork.upstream(body, session: id, from: sender) {
            case .send(let answer)?: remote.answerPresentation(id, answer)
            case .show(let request)?: showRelayedHere(request, session: id, remote: remote)
            case nil: return
            }
        }
    }

    func relayedOwnerLost(forSession id: Foundation.UUID, owner: Int) {
        guard let remote = relayedRemote(forSession: id) else { return }
        for outcome in relayedWork.ownerLost(session: id, owner: owner) {
            switch outcome {
            case .send(let answer): remote.answerPresentation(id, answer)
            case .show(let request): showRelayedHere(request, session: id, remote: remote)
            }
        }
        remote.refreshLeads(id)
    }

    /// reconcileRelayed tells the far host which of relayed session `id`'s panes this host now leads, and moves its asks
    /// and picks between this host and the viewers as the lead moved among them, which the far host cannot see.
    func reconcileRelayed(_ id: Foundation.UUID) {
        guard let remote = relayedRemote(forSession: id) else { return }
        remote.refreshLeads(id)
        let moved = relayedWork.reconcile(session: id, primary: remote.catalogPanes(id).first)
        for dismissal in moved.dismiss {
            switch dismissal {
            case .askDismiss(let ref): remote.onReplicaAskDismiss?(id, ref)
            case .pickDismiss(let ref): remote.onReplicaPickDismiss?(id, ref)
            default: continue
            }
        }
        for request in moved.show { showRelayedHere(request, session: id, remote: remote) }
    }

    /// showRelayedHere shows an ask or pick of relayed session `id` in its server window here, refusing it to the far host
    /// when it cannot be shown.
    func showRelayedHere(_ request: PresentationFrame.Body, session id: Foundation.UUID, remote: RemoteWindow) {
        switch request {
        case .askRequest(let ask):
            guard remote.onReplicaAsk?(id, ask) != true else { return }
            remote.answerPresentation(id, .askRejected(PresentationAskRef(id: ask.id, owner: ask.owner, offer: ask.offer)))
        case .pickRequest(let pick):
            guard remote.onReplicaPick?(id, pick) != true else { return }
            remote.answerPresentation(id, .pickRejected(PresentationPickRef(id: pick.id, owner: pick.owner, offer: pick.offer)))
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

    private func redirect(_ window: Foundation.UUID, command: (String) throws -> [String]) -> ControlResponse {
        let found: RelayHost
        switch relayHost(window) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.reason)
        case .success(let host): found = host
        }
        guard let argv = try? command(found.host) else { return ControlResponse(ok: false, error: "no command reaches the window's host") }
        var result = ControlResult()
        result.relay = ControlRelayCommand(argv: argv, window: window.uuidString)
        return ControlResponse(ok: false, result: result, error: "served by the window's host")
    }

    /// endRelayed ends what window `id`'s viewers reach its host through, once it is hidden, closed or gone: the work
    /// handed to them, taken back here or refused to the far host, which may still count this host its presenter, and
    /// their presentation streams; a relayed attach, job or page ends at its next check.
    func endRelayed(_ id: Foundation.UUID) {
        let remote = NativeApp.shells.first { $0.windowID == id }?.serverRemote
        for (session, outcome) in relayedWork.withdraw(window: id) {
            guard let remote else { continue }
            switch outcome {
            case .send(let answer): remote.answerPresentation(session, answer)
            case .show(let request): showRelayedHere(request, session: session, remote: remote)
            }
        }
        dropOrphanedPresentationStreams()
    }
}
