import Foundation

/// RelayedPresentationState folds what a far host sends on a relayed session's presentation stream (#763), so the host
/// relaying it serves the session through its own hub: a late viewer's snapshot, and the deltas its viewers are sent.
/// Lead devices are kept apart, since the hub merges them with its own viewers' leads.
public struct RelayedPresentationState: Sendable {
    private var state = PresentationSnapshot(status: nil, hud: nil)
    private var hudAt: Date?
    private var progress: [UUID: (report: PresentationProgress, at: Date)] = [:]
    public private(set) var leadDevices: [UUID: PresentationDevice] = [:]

    public init() {}

    /// statusSince is when the far host's status last changed, in epoch seconds, from its snapshot or status frame.
    public var statusSince: Double? { state.statusSince }

    /// take folds `body` and returns what this host's viewers are sent for it; a snapshot, which a reconnect to the far
    /// host brings, goes out as the deltas from what they were sent before. `statusSince` is a status frame's stamp.
    public mutating func take(_ body: PresentationFrame.Body, now: Date = Date(), statusSince: Double? = nil) -> [PresentationFrame.Body] {
        switch body {
        case .snapshot(let snapshot): return replace(with: snapshot, now: now)
        case .status(let status): (state.status, state.statusSince) = (status, statusSince)
        case .context(let context): state.context = context
        case .info(let info): state.info = info
        case .hud(let hud): (state.hud, hudAt) = (hud, now)
        case .mail(let mail): state.mail = mail
        case .companions(let companions): state.companions = companions
        case .name(let name): state.name = name
        case .layout(let layout): state.layout = layout
        case .progress(let report): progress[report.pane] = report.state == nil ? nil : (report, now)
        case .respawn(let respawns): state.respawns = Self.merged(respawns, into: state.respawns)
        case .leadDevices(let devices):
            leadDevices = devices.devices
            return []
        case .notify, .message: break
        default: return []
        }
        return [body]
    }

    /// snapshot is what a viewer joining now starts from, the HUD's and progress reports' lifetimes counted down to `now`.
    public func snapshot(now: Date = Date()) -> PresentationSnapshot {
        var snapshot = state
        if var hud = snapshot.hud, let at = hudAt {
            hud.remaining = hud.remaining.map { max(0, $0 - now.timeIntervalSince(at)) }
            snapshot.hud = hud
        }
        let reports = progress.values.compactMap { entry -> PresentationProgress? in
            var report = entry.report
            report.remaining -= now.timeIntervalSince(entry.at)
            return report.remaining > 0 ? report : nil
        }
        snapshot.progress = reports.isEmpty ? nil : reports.sorted { $0.pane.uuidString < $1.pane.uuidString }
        return snapshot
    }

    private mutating func replace(with snapshot: PresentationSnapshot, now: Date) -> [PresentationFrame.Body] {
        var deltas: [PresentationFrame.Body] = []
        if snapshot.status != state.status { deltas.append(.status(snapshot.status)) }
        if snapshot.hud.map(Self.shown) != state.hud.map(Self.shown) { deltas.append(.hud(snapshot.hud)) }
        if snapshot.context != state.context { deltas.append(.context(snapshot.context)) }
        if snapshot.info != state.info { deltas.append(.info(snapshot.info)) }
        if let mail = snapshot.mail, mail != state.mail { deltas.append(.mail(mail)) }
        if let companions = snapshot.companions, companions != state.companions { deltas.append(.companions(companions)) }
        if let name = snapshot.name, name != state.name { deltas.append(.name(name)) }
        if let layout = snapshot.layout, layout != state.layout { deltas.append(.layout(layout)) }
        if let respawns = snapshot.respawns, respawns != state.respawns { deltas.append(.respawn(respawns)) }
        let reports = Dictionary((snapshot.progress ?? []).map { ($0.pane, $0) }) { $1 }
        for pane in progress.keys.sorted(by: { $0.uuidString < $1.uuidString }) where reports[pane] == nil {
            deltas.append(.progress(PresentationProgress(pane: pane, state: nil, percent: nil, remaining: 0)))
        }
        for report in reports.values.sorted(by: { $0.pane.uuidString < $1.pane.uuidString })
        where progress[report.pane].map({ ($0.report.state, $0.report.percent) != (report.state, report.percent) }) ?? true {
            deltas.append(.progress(report))
        }
        progress = reports.filter { $0.value.state != nil }.mapValues { ($0, now) }
        state = PresentationSnapshot(status: snapshot.status, hud: snapshot.hud, context: snapshot.context, layout: snapshot.layout,
                                     respawns: snapshot.respawns, info: snapshot.info, mail: snapshot.mail,
                                     companions: snapshot.companions, name: snapshot.name)
        state.statusSince = snapshot.statusSince
        hudAt = now
        leadDevices = snapshot.leadDevices?.devices ?? [:]
        return deltas
    }

    // a HUD's remaining lifetime is resampled on every frame, so it is no change by itself
    private static func shown(_ hud: PresentationHud) -> PresentationHud {
        var hud = hud
        hud.remaining = nil
        return hud
    }

    // a respawn frame names one daemon and leaves the others as they were
    private static func merged(_ respawns: PresentationRespawns, into current: PresentationRespawns?) -> PresentationRespawns {
        guard let current, current.epoch == respawns.epoch else { return respawns }
        return PresentationRespawns(epoch: respawns.epoch, generations: current.generations.merging(respawns.generations) { $1 })
    }
}

/// RelayedWork places the work a relayed session's far host hands this host (#763): an ask, pick, overlay or page goes to
/// the viewer of this host's hub leading its pane when that viewer can take it, and otherwise stays here.
/// The far host sees only this host, so a hand-down keeps its job id and page token while owner and offer are this
/// hub's, and an answer going up carries the far host's again. Asks and picks move as the lead moves; an overlay or a
/// page stays where it was handed until it closes.
@MainActor
public final class RelayedWork {
    public enum Place: Equatable, Sendable {
        case host
        case viewer(Int)
    }

    /// Upstream is what a frame about relayed work leads to: a frame for the far host, or a request this host shows.
    public enum Upstream: Equatable, Sendable {
        case send(PresentationFrame.Body)
        case show(PresentationFrame.Body)
    }

    struct Item {
        let session: UUID
        let window: UUID
        /// request is the far host's, as it sent it.
        let request: PresentationFrame.Body
        let receivedAt: Date
        var place = Place.host
        /// offer is this hub's numbering of the hand-over to the viewer holding it.
        var offer: Int?
        /// refusedBy are the viewers that refused it, which it never goes back to.
        var refusedBy: Set<Int> = []
    }

    private let hub: PresentationHub
    private let now: () -> Date
    private var items: [String: Item] = [:]

    public init(hub: PresentationHub, now: @escaping () -> Date = Date.init) {
        self.hub = hub
        self.now = now
    }

    /// handDown places `request` of `session`, from relayed window `window`: sent to the leading viewer of its pane, or of
    /// `primary` for session-wide work, else `.host` for this host to show.
    @discardableResult
    public func handDown(_ request: PresentationFrame.Body, session: UUID, window: UUID, primary: UUID?) -> Place {
        guard let key = Self.key(request) else { return .host }
        var item = Item(session: session, window: window, request: request, receivedAt: now())
        if case .viewer(let owner) = target(item, primary: primary), send(&item, to: owner) {
            items[key] = item
            return item.place
        }
        if Self.moves(request) { items[key] = item }
        return .host
    }

    /// upstream is what a frame viewer `sender` sent about relayed work of `session` leads to; nil when it names none of
    /// that viewer's work. A viewer refusing an ask or a pick gives it to this host.
    public func upstream(_ body: PresentationFrame.Body, session: UUID, from sender: Int) -> Upstream? {
        guard let key = Self.key(body), var item = items[key], item.session == session, item.place == .viewer(sender) else { return nil }
        let far = Self.farOwner(item.request)
        switch body {
        case .askResolve(var answer):
            guard answer.offer == item.offer else { return nil }
            (answer.owner, answer.offer) = (far.owner, far.offer)
            items[key] = nil
            return .send(.askResolve(answer))
        case .pickResolve(var answer):
            guard answer.offer == item.offer else { return nil }
            (answer.owner, answer.offer) = (far.owner, far.offer)
            items[key] = nil
            return .send(.pickResolve(answer))
        case .askRejected(let ref):
            guard ref.offer == item.offer else { return nil }
            return refused(&item, key: key, by: sender)
        case .pickRejected(let ref):
            guard ref.offer == item.offer else { return nil }
            return refused(&item, key: key, by: sender)
        case .overlayRejected, .overlayClosed:
            items[key] = nil
            return .send(body)
        case .pageState(var state):
            state.offer = far.offer
            return .send(.pageState(state))
        case .pageResult(var result):
            result.offer = far.offer
            return .send(.pageResult(result))
        case .pageRejected(var change):
            change.offer = far.offer
            items[key] = nil
            return .send(.pageRejected(change))
        case .pageClosed(var change):
            change.offer = far.offer
            items[key] = nil
            return .send(.pageClosed(change))
        default: return nil
        }
    }

    private func refused(_ item: inout Item, key: String, by viewer: Int) -> Upstream {
        item.refusedBy.insert(viewer)
        (item.place, item.offer) = (.host, nil)
        items[key] = item
        return .show(item.request)
    }

    /// downstream hands the far host's follow-up about relayed work of `session` to the viewer holding it; false when
    /// this host holds it, or it names no relayed work, and the caller applies it here.
    public func downstream(_ body: PresentationFrame.Body, session: UUID) -> Bool {
        guard let key = Self.key(body), let item = items[key], item.session == session else { return false }
        guard case .viewer(let owner) = item.place else {
            if Self.dismisses(body) { items[key] = nil }
            return false
        }
        if Self.dismisses(body) { items[key] = nil }
        switch body {
        case .askDismiss, .pickDismiss, .pageClose:
            hub.send(Self.rewritten(body, owner: owner, offer: item.offer), toOwner: owner)
        case .overlayClose, .overlayResize, .jobProgress, .pageCommand:
            hub.send(body, toOwner: owner)
        default: return false
        }
        return true
    }

    /// answeredHere drops an ask or pick this host answered or refused itself, or could not show (its request), which no
    /// longer moves.
    public func answeredHere(_ body: PresentationFrame.Body, session: UUID) {
        guard let key = Self.key(body), items[key]?.session == session, items[key]?.place == .host else { return }
        switch body {
        case .askResolve, .askRejected, .askRequest, .pickResolve, .pickRejected, .pickRequest: items[key] = nil
        default: return
        }
    }

    /// ownerLost takes back what viewer `owner` of `session` held once its stream ended: an ask or pick for this host to
    /// show, an overlay or page refused to the far host, which places it again.
    public func ownerLost(session: UUID, owner: Int) -> [Upstream] {
        var out: [Upstream] = []
        for (key, item) in items where item.session == session && item.place == .viewer(owner) {
            switch item.request {
            case .overlayRequest(let overlay):
                items[key] = nil
                out.append(.send(.overlayRejected(PresentationOverlayChange(job: overlay.job))))
            case .pageRequest(let page):
                items[key] = nil
                out.append(.send(.pageRejected(PresentationPageChange(page: page.page, reason: PresentationPageChange.channelLost,
                                                                      offer: page.offer))))
            default:
                items[key]?.place = .host
                items[key]?.offer = nil
                out.append(.show(item.request))
            }
        }
        return out
    }

    /// reconcile moves `session`'s asks and picks to where their pane's lead now is. It sends what moves to or away from
    /// a viewer, and returns the far host's dismissals of what this host shows and the requests it shows instead.
    public func reconcile(session: UUID, primary: UUID?) -> (dismiss: [PresentationFrame.Body], show: [PresentationFrame.Body]) {
        var dismiss: [PresentationFrame.Body] = []
        var show: [PresentationFrame.Body] = []
        for (key, current) in items where current.session == session && Self.moves(current.request) {
            var item = current
            let target = target(item, primary: primary)
            guard target != item.place else { continue }
            switch item.place {
            case .viewer(let owner): hub.send(Self.rewritten(Self.dismissal(of: item.request), owner: owner, offer: item.offer), toOwner: owner)
            case .host: dismiss.append(Self.dismissal(of: item.request))
            }
            (item.place, item.offer) = (.host, nil)
            let handed = if case .viewer(let owner) = target { send(&item, to: owner) } else { false }
            if !handed { show.append(item.request) }
            items[key] = item
        }
        return (dismiss, show)
    }

    /// withdraw takes back the work of relayed window `window` once it is no longer served while the far host may still
    /// hold this host as its presenter: a viewer holding some is told it ended, its asks and picks come back for this host
    /// to show, and its overlays and pages are refused to the far host. What this host shows already stays.
    public func withdraw(window: UUID) -> [(session: UUID, outcome: Upstream)] {
        var out: [(session: UUID, outcome: Upstream)] = []
        for (key, item) in items where item.window == window {
            items[key] = nil
            guard case .viewer(let owner) = item.place else { continue }
            switch item.request {
            case .overlayRequest(let overlay):
                hub.send(.overlayClose(PresentationOverlayChange(job: overlay.job)), toOwner: owner)
                out.append((item.session, .send(.overlayRejected(PresentationOverlayChange(job: overlay.job)))))
            case .pageRequest(let page):
                hub.send(Self.rewritten(.pageClose(PresentationPageChange(page: page.page)), owner: owner, offer: item.offer), toOwner: owner)
                out.append((item.session, .send(.pageRejected(PresentationPageChange(page: page.page, reason: PresentationPageChange.channelLost,
                                                                                     offer: page.offer)))))
            default:
                hub.send(Self.rewritten(Self.dismissal(of: item.request), owner: owner, offer: item.offer), toOwner: owner)
                out.append((item.session, .show(item.request)))
            }
        }
        return out
    }

    /// end drops the work of `session`, or of relayed window `window`, once the far host's stream or the window is gone;
    /// a viewer holding some is told it ended. What this host shows is the caller's to take down.
    public func end(session: UUID? = nil, window: UUID? = nil) {
        for (key, item) in items where item.session == session || item.window == window {
            items[key] = nil
            guard case .viewer(let owner) = item.place else { continue }
            let ending: PresentationFrame.Body = switch item.request {
            case .overlayRequest(let overlay): .overlayClose(PresentationOverlayChange(job: overlay.job))
            case .pageRequest(let page): .pageClose(PresentationPageChange(page: page.page))
            default: Self.dismissal(of: item.request)
            }
            hub.send(Self.rewritten(ending, owner: owner, offer: item.offer), toOwner: owner)
        }
    }

    /// window is the relayed window whose far host serves overlay job `job` a viewer holds.
    public func window(ofJob job: String) -> UUID? {
        items.values.first { item in
            guard case .overlayRequest(let overlay) = item.request, case .viewer = item.place else { return false }
            return overlay.job == job
        }?.window
    }

    /// window is the relayed window whose far host serves the page a viewer holds under `token`.
    public func window(ofPageToken token: String) -> UUID? {
        items.values.first { item in
            guard case .pageRequest(let page) = item.request, case .viewer = item.place else { return false }
            return page.token == token
        }?.window
    }

    private func target(_ item: Item, primary: UUID?) -> Place {
        guard let pane = Self.pane(of: item.request) ?? primary,
              let owner = hub.leadClaimant(session: item.session, pane: pane, eligible: { !item.refusedBy.contains($0) }),
              accepts(item.request, owner: owner) else { return .host }
        return .viewer(owner)
    }

    private func accepts(_ request: PresentationFrame.Body, owner: Int) -> Bool {
        switch request {
        case .askRequest(let ask):
            return (!ask.needsFormSupport || hub.supports(PresentationHub.askFormKind, owner: owner))
                && (!ask.needsOtherSupport || hub.supports(PresentationHub.askOtherKind, owner: owner))
        case .pickRequest:
            return hub.takes(.pick, owner: owner) && PresentationHub.pickKinds.allSatisfy { hub.supports($0, owner: owner) }
        case .overlayRequest(let overlay):
            return hub.takes(.overlay, owner: owner) && (overlay.token == nil || hub.supports(PresentationHub.jobTokenKind, owner: owner))
        case .pageRequest(let page): return hub.presenterShows(page.needs, owner: owner)
        default: return false
        }
    }

    private func send(_ item: inout Item, to owner: Int) -> Bool {
        let offer = hub.newOffer(toOwner: owner)
        var body = Self.rewritten(item.request, owner: owner, offer: offer)
        if case .askRequest(var ask) = body {
            let elapsed = now().timeIntervalSince(item.receivedAt)
            ask.remaining = ask.remaining.map { max(0, $0 - elapsed) }
            body = .askRequest(ask)
        }
        guard hub.send(body, toOwner: owner) else { return false }
        (item.place, item.offer) = (.viewer(owner), offer)
        return true
    }

    private static func rewritten(_ body: PresentationFrame.Body, owner: Int, offer: Int?) -> PresentationFrame.Body {
        switch body {
        case .askRequest(var ask):
            (ask.owner, ask.offer) = (owner, offer)
            return .askRequest(ask)
        case .askDismiss(var ref):
            (ref.owner, ref.offer) = (owner, offer)
            return .askDismiss(ref)
        case .pickRequest(var pick):
            (pick.owner, pick.offer) = (owner, offer)
            return .pickRequest(pick)
        case .pickDismiss(var ref):
            (ref.owner, ref.offer) = (owner, offer)
            return .pickDismiss(ref)
        case .pageRequest(var page):
            page.offer = offer
            return .pageRequest(page)
        case .pageClose(var change):
            change.offer = offer
            return .pageClose(change)
        default: return body
        }
    }

    /// dismissal is the far host's own dismissal of an ask or pick it handed this host.
    private static func dismissal(of request: PresentationFrame.Body) -> PresentationFrame.Body {
        switch request {
        case .askRequest(let ask): .askDismiss(PresentationAskRef(id: ask.id, owner: ask.owner, offer: ask.offer))
        case .pickRequest(let pick): .pickDismiss(PresentationPickRef(id: pick.id, owner: pick.owner, offer: pick.offer))
        default: request
        }
    }

    private static func farOwner(_ request: PresentationFrame.Body) -> (owner: Int, offer: Int?) {
        switch request {
        case .askRequest(let ask): (ask.owner, ask.offer)
        case .pickRequest(let pick): (pick.owner, pick.offer)
        case .pageRequest(let page): (0, page.offer)
        default: (0, nil)
        }
    }

    private static func moves(_ request: PresentationFrame.Body) -> Bool {
        switch request {
        case .askRequest, .pickRequest: true
        default: false
        }
    }

    private static func dismisses(_ body: PresentationFrame.Body) -> Bool {
        switch body {
        case .askDismiss, .pickDismiss: true
        default: false
        }
    }

    private static func pane(of request: PresentationFrame.Body) -> UUID? {
        switch request {
        case .askRequest(let ask): ask.pane?.identity
        case .overlayRequest(let overlay): overlay.pane?.identity
        case .pageRequest(let page): page.pane?.identity
        default: nil
        }
    }

    static func key(_ body: PresentationFrame.Body) -> String? {
        switch body {
        case .askRequest(let ask): "ask:" + ask.id
        case .askResolve(let answer): "ask:" + answer.id
        case .askRejected(let ref), .askDismiss(let ref): "ask:" + ref.id
        case .pickRequest(let pick): "pick:" + pick.id
        case .pickResolve(let answer): "pick:" + answer.id
        case .pickRejected(let ref), .pickDismiss(let ref): "pick:" + ref.id
        case .overlayRequest(let overlay): "overlay:" + overlay.job
        case .overlayRejected(let change), .overlayClosed(let change), .overlayClose(let change), .overlayResize(let change):
            "overlay:" + change.job
        case .jobProgress(let progress): "overlay:" + progress.job
        case .pageRequest(let page): "page:" + page.page
        case .pageRejected(let change), .pageClosed(let change), .pageClose(let change): "page:" + change.page
        case .pageCommand(let command): "page:" + command.page
        case .pageState(let state): "page:" + state.page
        case .pageResult(let result): "page:" + result.page
        default: nil
        }
    }
}
