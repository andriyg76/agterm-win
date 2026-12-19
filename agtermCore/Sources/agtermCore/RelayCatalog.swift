import Foundation

/// RelayCatalog serves a server window this host shows to other hosts (#763) as if it were one of its own: viewers get
/// the snapshot its mirror holds of the far host's window, renumbered in this host's epoch, and their operations run in
/// the server window. Its hubs outlive the mirror, which `bind` swaps when the window closes and opens again.
/// The mirror's store is not projected: `OriginCatalogProjection` drops rows attached from another host and this host's
/// zmx evidence knows none of the far host's panes.
@MainActor
public final class RelayCatalog {
    /// directoryPrefix marks a relayed pane's endpoint, whose executable is this host's agtermctl: its hidden `attach`
    /// answers zmx's attach CLI for a `ZMX_DIR` so marked, so a viewer attaches through this host, never the far one.
    public nonisolated static let directoryPrefix = "agterm-relay:"

    /// window is the relayed window `endpoint` names, nil for any other endpoint.
    public nonisolated static func window(of endpoint: ControlZmxEndpoint?) -> UUID? {
        window(ofDirectory: endpoint?.socketDirectory)
    }

    /// window(ofDirectory:) is the relayed window a `ZMX_DIR` value names, nil for any other value.
    public nonisolated static func window(ofDirectory directory: String?) -> UUID? {
        guard let directory, directory.hasPrefix(directoryPrefix) else { return nil }
        return UUID(uuidString: String(directory.dropFirst(directoryPrefix.count)))
    }

    /// pane is the far host's daemon `catalog` lists as `name`, its portable name or the one a Windows host's agterm-sh
    /// hashes that to (`ZmxSupport.hostDaemonName`), with the endpoint serving it.
    public nonisolated static func pane(named name: String, in catalog: CatalogSnapshot) -> (daemon: String, endpoint: ControlZmxEndpoint)? {
        let names = { (daemon: String) in daemon == name || ZmxSupport.hostDaemonName(daemon, opaque: true) == name }
        for row in catalog.workspaces.flatMap(\.sessions) {
            if let pane = row.panes.first(where: { names($0.daemon) }) { return (pane.daemon, pane.endpoint) }
            if let scratch = row.fields.scratch?.pane, names(scratch.daemon) { return (scratch.daemon, scratch.endpoint) }
        }
        return nil
    }

    public let window: UUID
    /// agtermctl is the path of this host's agtermctl that viewers' attach lines run.
    public let agtermctl: String
    public let book = CatalogOperationBook()
    public private(set) var mirror: RemoteCatalogMirror?
    public private(set) lazy var hub = CatalogHub(epoch: epoch, staleTimeout: staleTimeout) { [unowned self] in snapshot() }
    public private(set) lazy var publisher = CatalogPublisher(hub: hub, schedule: schedule)
    /// activityHub adds each row's context and status from the mirror's store, which its presentation streams keep:
    /// the mirror's own stream carries none, since an activity subscription would number the far catalog in an epoch
    /// its operations are refused in.
    public private(set) lazy var activityHub = CatalogHub(epoch: epoch + ".activity", staleTimeout: staleTimeout) { [unowned self] in
        activitySnapshot()
    }
    public private(set) lazy var activityPublisher = CatalogPublisher(hub: activityHub, whileWatched: true, schedule: schedule)

    private let epoch: String
    private let staleTimeout: TimeInterval
    private let shape: CatalogProjection
    private let versions: CatalogVersions
    private let schedule: (@escaping @MainActor () -> Void) -> Void
    private var last: CatalogSnapshot?
    private var catchUps: [(position: CatalogPosition, continuation: CheckedContinuation<Void, Never>)] = []

    /// `shape` resolves the status glyphs of the activity catalog as this host's own windows do.
    public init(window: UUID, agtermctl: String = "agtermctl", epoch: String, staleTimeout: TimeInterval, shape: CatalogProjection,
                versions: CatalogVersions,
                schedule: @escaping (@escaping @MainActor () -> Void) -> Void = { work in Task { @MainActor in work() } }) {
        self.window = window
        self.agtermctl = agtermctl
        self.epoch = epoch
        self.staleTimeout = staleTimeout
        var shape = shape
        shape.activity = true
        self.shape = shape
        self.versions = versions
        self.schedule = schedule
    }

    public var hubs: [CatalogHub] { [hub, activityHub] }

    /// isServable is whether the bound mirror holds a catalog viewers can take: connected, and not a relay itself.
    public var isServable: Bool { Self.isServable(mirror) }

    public static func isServable(_ mirror: RemoteCatalogMirror?) -> Bool {
        guard let mirror, mirror.state == .connected, let catalog = mirror.catalog else { return false }
        return catalog.relay != true
    }

    /// bind attaches the server window's mirror, adopting the receipts its store saved into this epoch, or detaches it.
    public func bind(_ mirror: RemoteCatalogMirror?) {
        self.mirror = mirror
        guard let mirror else { return }
        mirrorMoved()
        mirror.store?.catalogOperations?.adopt(epoch: hub.epoch, rev: hub.rev)
    }

    /// mirrorMoved republishes after the mirror took a revision, and wakes the operations waiting for it.
    public func mirrorMoved() {
        publisher.publish()
        activityPublisher.publish()
        let catalog = mirror?.catalog
        catchUps.removeAll { waiter in
            guard catalog.map({ $0.epoch != waiter.position.epoch || $0.rev >= waiter.position.rev }) ?? true else { return false }
            waiter.continuation.resume()
            return true
        }
    }

    /// caughtUp waits until the mirror reached `position` of the far catalog, left its epoch, or `seconds` passed.
    func caughtUp(to position: CatalogPosition, within seconds: TimeInterval = 5) async {
        if let catalog = mirror?.catalog, catalog.epoch != position.epoch || catalog.rev >= position.rev { return }
        await withCheckedContinuation { continuation in
            catchUps.append((position, continuation))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard let self, let index = self.catchUps.firstIndex(where: { $0.position == position }) else { return }
                self.catchUps.remove(at: index).continuation.resume()
            }
        }
    }

    /// relayed is `snapshot`, the far host's window, as this host serves it: under `window`, marked a relay, and with
    /// every endpoint replaced, so a viewer never learns how this host reaches the far one.
    public nonisolated static func relayed(_ snapshot: CatalogSnapshot, window: UUID, agtermctl: String = "agtermctl") -> CatalogSnapshot {
        let endpoint = ControlZmxEndpoint(executable: agtermctl, socketDirectory: directoryPrefix + window.uuidString)
        var relayed = snapshot
        relayed.catalogID = window
        relayed.relay = true
        for workspace in relayed.workspaces.indices {
            for session in relayed.workspaces[workspace].sessions.indices {
                var row = relayed.workspaces[workspace].sessions[session]
                for pane in row.panes.indices { row.panes[pane].endpoint = endpoint }
                row.fields.scratch?.pane.endpoint = endpoint
                row.fields.page?.endpoint = endpoint
                // the far host's activity reaches viewers only through `activityHub`
                (row.fields.context, row.fields.status, row.fields.statusSince, row.fields.question) = (nil, nil, nil, nil)
                relayed.workspaces[workspace].sessions[session] = row
            }
        }
        return relayed
    }

    private func snapshot() -> CatalogSnapshot {
        if let catalog = mirror?.catalog, catalog.relay != true { last = Self.relayed(catalog, window: window, agtermctl: agtermctl) }
        var snapshot = last ?? CatalogSnapshot(epoch: epoch, rev: 0, catalogID: window, versions: versions, workspaces: [], relay: true)
        snapshot.versions = versions
        return snapshot
    }

    private func activitySnapshot() -> CatalogSnapshot {
        var snapshot = snapshot()
        guard let store = mirror?.store else { return snapshot }
        for workspace in snapshot.workspaces.indices {
            for index in snapshot.workspaces[workspace].sessions.indices {
                let row = snapshot.workspaces[workspace].sessions[index]
                guard let session = store.session(withID: row.id) else { continue }
                let projected = shape.session(session, scratch: nil).fields
                snapshot.workspaces[workspace].sessions[index].fields.context = session.effectiveContext
                snapshot.workspaces[workspace].sessions[index].fields.status = projected.status
                snapshot.workspaces[workspace].sessions[index].fields.statusSince = projected.statusSince
            }
        }
        return snapshot
    }

    /// operation is the host that runs one viewer's operation in the server window through `run`, an ordinary request
    /// there, which sends it to the far host.
    public func operation(run: @escaping @MainActor (ControlRequest) async -> ControlResponse) -> some CatalogOperationHost {
        RelayCatalogOperation(catalog: self, run: run)
    }
}

/// RelayCatalogOperation lends a relayed window's mirror store, hub and refusals to its receipt book for one operation.
@MainActor
final class RelayCatalogOperation: CatalogOperationHost {
    let catalog: RelayCatalog
    let run: @MainActor (ControlRequest) async -> ControlResponse

    init(catalog: RelayCatalog, run: @escaping @MainActor (ControlRequest) async -> ControlResponse) {
        self.catalog = catalog
        self.run = run
    }

    var operationStore: AppStore? { catalog.mirror?.store }
    var operationHub: CatalogHub { catalog.hub }

    /// operationRefusal refuses what the far host could not be asked for from here: a window not connected, rows outside
    /// its catalog, what a server window runs on this host alone, and panes or a scratch its catalog no longer shows.
    func operationRefusal(_ request: ControlRequest) -> String? {
        guard catalog.isServable, let far = catalog.mirror?.catalog, let store = operationStore else {
            return "the window's host is not connected"
        }
        guard RemoteOperation.structuralCommands.contains(request.cmd), !RemoteOperation.runsLocally(request, in: store) else {
            return "\(request.cmd.rawValue) is not relayed to the window's host"
        }
        if let refusal = OriginCatalogScope.refusal(request, in: far) { return refusal }
        guard let session = request.target.flatMap(UUID.init(uuidString:)).flatMap(far.session) else { return nil }
        if let expected = request.args?.panes, session.panes.map(\.identity.uuidString) != expected.map({ $0.uppercased() }) {
            return "the session's panes changed; take the catalog again"
        }
        if let expected = request.args?.scratch,
           (session.fields.scratch?.pane.identity.uuidString.lowercased() ?? "none") != expected.lowercased() {
            return "the session's scratch changed; take the catalog again"
        }
        return nil
    }

    /// runOperation runs the command in the server window without the viewer's receipt fields. A reply the far host
    /// lost is asked for again rather than taken as a refusal, since the operation may have run there, and an applied
    /// one returns once the mirror shows it, so the book numbers it.
    func runOperation(_ request: ControlRequest) async -> ControlResponse {
        var plain = request
        var args = plain.args ?? ControlArgs()
        (args.opID, args.epoch, args.rev, args.panes, args.scratch) = (nil, nil, nil, nil, nil)
        args.window = catalog.window.uuidString
        plain.args = args
        var response = await run(plain)
        if !response.ok, let lost = response.result?.receipt, lost.outcome == .unknown,
           let actions = catalog.mirror?.store?.remoteActions {
            response = Self.response(await actions.outcome(of: lost.opID), lost: response)
        }
        if response.ok, let receipt = response.result?.receipt, receipt.outcome == .applied, let rev = receipt.rev {
            await catalog.caughtUp(to: CatalogPosition(epoch: receipt.epoch, rev: rev))
        }
        return response
    }

    /// response is what the far host's receipt from a lookup answers; with none, still `lost`, which the book records
    /// as unknown.
    static func response(_ receipt: CatalogReceipt?, lost: ControlResponse) -> ControlResponse {
        guard let receipt else { return lost }
        var result = ControlResult()
        result.receipt = receipt
        switch receipt.outcome {
        case .applied, .noop: return ControlResponse(ok: true, result: result)
        case .refused: return ControlResponse(ok: false, error: receipt.error ?? "the window's host refused the operation")
        case .fenced: return ControlResponse(ok: false, error: "the window's host did not run the operation")
        case .unknown: return lost
        }
    }
}
