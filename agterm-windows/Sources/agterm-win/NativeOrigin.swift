import AgtermWinKit
import Foundation
import agtermCore

/// NativeOrigin serves agterm-win's local windows to a Mac's remote window, as agterm-linux b1445afb's `LinuxOriginCatalog`
/// does: `version`'s `macCatalog`, `catalog.subscribe` streams and catalog operations. Every pane of an open window starts
/// with it, so the Linux host's `prepareOriginPanes`, which starts panes GTK never realized, has no counterpart.
@MainActor
final class NativeOrigin: CatalogStreamHost {
    static let shared = NativeOrigin()

    var catalogStreams: [CatalogStream] = []
    var catalogHeartbeat: Task<Void, Never>?
    var catalogHelloDeadline: TimeInterval { 5 }
    var catalogHubs: [CatalogHub] { catalogs.values.map(\.hub) }

    private var catalogs: [Foundation.UUID: OriginCatalog] = [:]
    private var evidence = CatalogPaneEvidence()
    private var evidenceLoop: Task<Void, Never>?
    private let epoch = Foundation.UUID().uuidString

    var versions: CatalogVersions {
        CatalogVersions(server: NativeApp.version, protocolVersion: PresentationCodec.version, catalog: CatalogCodec.version,
                        live: NativeApp.zmx.decision.active == .live)
    }

    private var hostName: String { ProcessInfo.processInfo.hostName }

    private func origin(_ window: String?) -> Result<(id: Foundation.UUID, store: AppStore), OriginCatalogRefusal> {
        NativeApp.book.originCatalogStore(window: window, liveActive: versions.live == true, servers: NativeApp.remoteNames) { id in
            NativeApp.shells.first { $0.windowID == id && $0.serverName == nil }?.localStore
        }
    }

    func catalogSubscription(for hello: CatalogHello) -> CatalogSubscription {
        switch origin(hello.window) {
        case .failure(let refusal): .refuse(reason: refusal.message(host: hostName), final: refusal.final)
        case .success(let origin): .serve(catalog(origin.id, store: origin.store).hub, versions)
        }
    }

    func catalogViewersChanged() {
        guard !catalogStreams.isEmpty, evidenceLoop == nil else { return }
        // the pane evidence follows daemons that start or end outside any operation, as the Linux host's heartbeat refreshes it
        evidenceLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, !self.catalogStreams.isEmpty else { break }
                _ = await self.refreshEvidence()
            }
            self?.evidenceLoop = nil
        }
    }

    private func catalog(_ id: Foundation.UUID, store: AppStore) -> OriginCatalog {
        let catalog = catalogs[id] ?? {
            let shape = CatalogProjection(endpoint: NativeApp.zmxClient.endpoint) { pane in
                let count = MessageBus.shared.pending(for: pane)
                return count > 0 ? count : nil
            }
            let options = OriginCatalog.Options(epoch: epoch, staleTimeout: 30, shape: shape, versions: versions,
                                                recent: { window in
                (NativeApp.shells.first { $0.windowID == window }?.localRecent.list ?? []).map(ControlRecentItem.init)
            })
            let created = OriginCatalog(window: id, options: options)
            created.projection.evidence = evidence
            catalogs[id] = created
            return created
        }()
        if catalog.store !== store { catalog.bind(store) }
        return catalog
    }

    /// windowClosed refuses the closed window's viewers without ending their retries, since the window can open again.
    func windowClosed(_ id: Foundation.UUID) {
        guard let catalog = catalogs[id] else { return }
        catalog.bind(nil)
        for stream in catalogStreams where stream.serves(catalog.hub) { stream.refuse(reason: "the origin window is closed", final: false) }
    }

    /// refreshEvidence joins `zmx list` with every window's claims, off the main actor for the list.
    @discardableResult
    func refreshEvidence() async -> Bool {
        nonisolated(unsafe) let client = NativeApp.zmxClient!
        let observed = await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: client.listSessions()) }
        }
        guard let observed else { return false }
        let walk = NativeApp.zmxClaims
        let evidence = CatalogPaneEvidence(inventory: ZmxInventory.join(observed: observed, claims: walk.claims, inventoryComplete: walk.complete))
        self.evidence = evidence
        for catalog in catalogs.values where catalog.projection.evidence != evidence { catalog.projection.evidence = evidence }
        return true
    }

    /// subscribe answers `catalog.subscribe` on `client`, then keeps the connection as a catalog stream; false when it
    /// refused, and the caller closes the connection.
    nonisolated func subscribe(_ client: Int32, reply: (ControlResponse) -> Bool) -> Bool {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var response = ControlResponse(ok: false, error: "internal")
        Task { @MainActor in
            if versions.live != true {
                response = ControlResponse(ok: false, error: "Live sessions are required to serve a remote window")
            } else {
                let listed = await refreshEvidence()
                response = ControlResponse(ok: listed, error: listed ? nil : "could not list live sessions")
            }
            answer.signal()
        }
        answer.wait()
        guard reply(response), response.ok else { return false }
        Task { @MainActor in adoptCatalogStream(descriptor: client) }
        return true
    }

    /// request runs `catalog.op` and every request carrying an operation id through its window's receipt book; nil for
    /// any other request.
    func request(_ request: ControlRequest) async -> ControlResponse? {
        guard request.args?.opID != nil || request.cmd == .catalogOp else { return nil }
        let origin: (id: Foundation.UUID, store: AppStore)
        switch self.origin(request.args?.window) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message(host: hostName))
        case .success(let found): origin = found
        }
        await refreshEvidence()
        let catalog = catalog(origin.id, store: origin.store)
        let window = origin.id
        let host = catalog.operation(store: { NativeApp.shells.first { $0.windowID == window }?.localStore }) { request in
            var plain = request
            if [.sessionNew, .sessionCompanionNew, .sessionCompanionDuplicate].contains(request.cmd) {
                var args = plain.args ?? ControlArgs()
                args.noSelect = true
                plain.args = args
            }
            return await NativeApp.handle(plain)
        }
        if request.cmd == .catalogOp {
            guard let id = request.target, CatalogReceipt.isValidOpID(id) else {
                return ControlResponse(ok: false, error: "catalog.op requires an operation id")
            }
            guard (request.args?.epoch == nil) == (request.args?.rev == nil) else {
                return ControlResponse(ok: false, error: "catalog.op takes epoch and rev together")
            }
            let position = request.args?.epoch.flatMap { epoch in request.args?.rev.map { CatalogPosition(epoch: epoch, rev: $0) } }
            return catalog.book.lookup(id, sent: position, host: host)
        }
        guard let opID = request.args?.opID else { return nil }
        let response = await catalog.book.serve(request, opID: opID, host: host)
        await refreshEvidence()
        return response
    }
}
