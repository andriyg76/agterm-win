import Foundation
import agtermCore

/// AgtermServer is one running agterm-server: it owns the state directory, the catalog, the headless store and
/// the control socket.
@MainActor
public final class AgtermServer {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case stateDirectoryHeld(String)
        case stateDirectoryUnavailable(String)
        case unreadableCatalog(String)
        case unrecoveredPendingCloses(String)

        public var description: String {
            switch self {
            case .stateDirectoryHeld(let path): "\(path) is in use by agterm-win or another agterm-server"
            case .stateDirectoryUnavailable(let reason): reason
            case .unreadableCatalog(let reason): "the saved catalog cannot be read, left untouched: \(reason)"
            case .unrecoveredPendingCloses(let reason): "the closes a previous run left pending cannot be finished: \(reason)"
            }
        }
    }

    public let configuration: ServerConfiguration
    public let store: AppStore
    public let catalog: CatalogRoot
    let actions: ServerActions
    let observer: PaneObserver
    private var lock: StateDirectoryLock?
    private var socket: ServerControlSocket?
    /// onStopRequest is what `server.stop` does once its reply is written: the program stops the server and exits.
    /// Without one `server.stop` is refused.
    public var onStopRequest: (@MainActor () -> Void)?
    /// agentHooks serves `agent.hook`, with `agent_hooks.conf` and the worker check on Windows only.
    var agentHooks = AgentHookEngine(configFile: nil, lineage: nil)

    private init(configuration: ServerConfiguration, store: AppStore, catalog: CatalogRoot, identity: AppIdentity,
                 panes: ServerPanes, events: ServerEvents, lock: StateDirectoryLock) {
        self.configuration = configuration
        self.store = store
        self.catalog = catalog
        self.lock = lock
        let push = PhonePush(book: PhonePushBook(stateDirectory: configuration.stateDirectory),
                             phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), hostName: catalog.name,
                             send: PhonePushRelay.sender { ServerLog.report("phone alert not sent: \($0)") })
        actions = ServerActions(store: store, catalog: catalog, identity: identity, panes: panes, events: events, phonePush: push)
        observer = PaneObserver(store: store, panes: panes)
        observer.onRespawn = { [weak actions] session, daemon in actions?.streams.noteRespawn(session: session, daemon: daemon) }
        observer.onApplied = { [weak actions] in actions?.streams.refreshCatalogs() }
        actions.streams.freshListing = { [weak observer] in await observer?.listing() }
        actions.streams.viewerAdopted = { [weak observer] in observer?.repace() }
        actions.paneExited = { [weak observer] session, identity in observer?.settleExited(session, identity: identity) }
        #if os(Windows)
        // each listing is a zmx.exe start and a Defender scan there (#894): none with no live pane, since a new one comes
        // with a request that wakes the observer; every second while a viewer is connected; otherwise slowly, though
        // inside `listingLife` while a phone may hold questions
        observer.pacing = { [weak store, weak actions] in
            guard let store, let actions else { return PaneObserver.interval }
            let live = store.workspaces.flatMap(\.sessions).contains { ($0.content == .terminal && !$0.ended) || $0.scratchDaemon != nil }
            guard live else { return nil }
            if !actions.streams.catalogStreams.isEmpty || !actions.streams.presentationStreams.isEmpty { return PaneObserver.interval }
            return actions.phonePaired() ? .seconds(3) : .seconds(15)
        }
        #endif
    }

    /// start takes the state directory, loads the catalog and the saved store and serves the control socket. A
    /// saved store that exists but does not read is an error rather than an empty catalog, which the next save
    /// would write over it.
    public static func start(configuration: ServerConfiguration, identity: AppIdentity,
                             environment: [String: String] = ProcessInfo.processInfo.environment,
                             runner: (any ZmxRunner)? = nil) throws -> AgtermServer {
        // the state files are written off the main actor: an fsync on a busy disk takes up to a second
        try start(configuration: configuration, identity: identity, environment: environment, runner: runner, writer: QueuedFileWriter())
    }

    /// start with the writer of the state files given, for a test that watches each write.
    static func start(configuration: ServerConfiguration, identity: AppIdentity, environment: [String: String] = ProcessInfo.processInfo.environment,
                      runner: (any ZmxRunner)?, writer: QueuedFileWriter) throws -> AgtermServer {
        let directory = URL(fileURLWithPath: configuration.stateDirectory, isDirectory: true)
        let lock: StateDirectoryLock
        switch StateDirectoryLock.acquire(directory: directory) {
        case .owned(let owned): lock = owned
        case .heldByAnother: throw Failure.stateDirectoryHeld(configuration.stateDirectory)
        case .unavailable(let reason): throw Failure.stateDirectoryUnavailable(reason)
        }
        let catalog = try CatalogRoot.load(directory: directory, name: configuration.catalogName)
        let runner = runner ?? ProcessZmxRunner(zmxPath: configuration.zmxPath, socketDirectory: configuration.zmxSocketDirectory,
                                                currentPlacement: ServerPlacement.healing(environment: environment), baseEnvironment: environment)
        let panes = ServerPanes(configuration: configuration, runner: runner, shellPath: configuration.loginShell,
                                catalogID: catalog.id, programVersion: identity.version, environment: environment)
        let persistence = PersistenceStore(directory: directory, writer: writer)
        let events = ServerEvents(window: catalog.id)
        let recentClosed = RecentClosedStore(directory: directory, writer: writer)
        // a pane exit closes its row with no served command, so the list cache is dropped where history changes
        var historyChanged: (() -> Void)?
        let store = AppStore(persistence: persistence, recentClosedStore: recentClosed, recentClosedDidChange: { historyChanged?() },
                             controlEventSink: { events.receive($0) }, paneFinalizer: { identities in
            MainActor.assumeIsolated { panes.end(identities) }
        }, daemonProbe: { pane in
            // a name missing from a readable table proves nothing: the listing, not `/proc`, says a daemon is gone
            let shell = MainActor.assumeIsolated { panes.daemonShells()?[ZmxSupport.daemonName(for: pane)].flatMap { panes.daemonShell($0) } }
            return shell.map { DaemonProbe.running(leader: $0) } ?? .unknown
        }, headless: true)
        let fresh = !FileManager.default.fileExists(atPath: directory.appendingPathComponent("workspaces.json").path)
        if !fresh {
            do {
                let snapshot = try persistence.loadChecked()
                store.restore(from: snapshot)
                ServerRestore.adoptCaptures(snapshot, into: store)
            } catch {
                throw Failure.unreadableCatalog("\(error)")
            }
        }
        let pendingCloses = PendingCloseJournal(directory: directory, writer: writer, catalog: persistence.fileURL)
        do {
            try pendingCloses.recover(into: store, panes: panes)
        } catch {
            throw Failure.unrecoveredPendingCloses("\(error)")
        }
        CatalogRoot.provision(store, fresh: fresh)
        store.save()

        let server = AgtermServer(configuration: configuration, store: store, catalog: catalog, identity: identity,
                                  panes: panes, events: events, lock: lock)
        server.actions.recentClosed = recentClosed
        historyChanged = { [weak server] in MainActor.assumeIsolated { server?.actions.recentItems = nil } }
        server.actions.pendingCloses = pendingCloses
        server.actions.stateWriter = writer
        #if os(Windows)
        ServerProfiles.detect(into: server.actions, environment: environment)
        if let home = ServerWindowsInstall.home(environment) {
            let file = ConfigPaths.agentHooksPath(configDirectory: ConfigPaths.configDirectory(setting: nil, stateDir: nil,
                                                                                               home: URL(fileURLWithPath: home)))
            AgentHooksConf.ensure(at: file)
            server.agentHooks = AgentHookEngine(configFile: { file }, lineage: WindowsProcessList.lineage)
        }
        #elseif os(Linux)
        ServerProfiles.detect(into: server.actions, environment: environment)
        #endif
        // an operation that committed in an earlier run is answered at a revision this run's viewers can reach
        store.catalogOperations?.adopt(epoch: server.actions.streams.catalogHub.epoch, rev: server.actions.streams.catalogHub.rev)
        let socket = ServerControlSocket(path: configuration.socketPath, handler: { [weak server] request in
            guard let server else { return ControlResponse(ok: false, error: "agterm-server is stopping") }
            return await server.handle(request)
        }, adopter: { [weak server] conn, request, response, written in
            ServerControlSocket.runBlocking { @MainActor in
                server?.actions.streams.adopt(conn, request: request, response: response, written: written) ?? false
            }
        }, replied: { [weak server] request, response in
            guard request.cmd == .serverStop, response.ok else { return }
            Task { @MainActor in server?.onStopRequest?() }
        })
        server.adopt(runner)
        try socket.start()
        server.socket = socket
        server.observer.start()
        return server
    }

    /// adoptReviews reads the reviews an earlier run left open and puts them back on their sessions. The process has one
    /// review registry, so this belongs to its one server, before the first request.
    public func adoptReviews() {
        ReviewRegistry.shared.load(from: URL(fileURLWithPath: configuration.stateDirectory, isDirectory: true)
            .appendingPathComponent("reviews", isDirectory: true))
        store.adoptReviews()
    }

    /// adopt applies one listing before the socket serves anything: a restarted server takes its surviving
    /// daemons back and settles the ones gone meanwhile. A listing that fails is retried; the observer keeps
    /// trying after that, and nothing is settled from a failed one.
    private func adopt(_ runner: any ZmxRunner) {
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.5) }
            let began = Date()
            guard let records = try? runner.list() else { continue }
            observer.apply(records, listedAt: began)
            return
        }
    }

    var zmx: any ZmxRunner { actions.panes.runner }

    func handle(_ request: ControlRequest) async -> ControlResponse {
        // a request may look at the panes, so the next listing is not held back
        observer.wake()
        switch request.cmd {
        case .debugCounters: return perfCounters(request)
        case .logLevel: return LogState.answer(request)
        case .serverClients:
            var result = ControlResult()
            result.clients = actions.streams.clients()
            return ControlResponse(ok: true, result: result)
        case .serverStop:
            guard onStopRequest != nil else { return ControlResponse(ok: false, error: "this agterm-server does not stop on request") }
            ServerLog.report("stopping: server.stop asked for it")
            return ControlResponse(ok: true)
        #if os(Windows)
        // its rules and worker check are Windows'; elsewhere the dispatcher refuses it, so the hook sets its fallback status
        case .agentHook:
            return await agentHooks.handle(request) { [weak self] in
                await self?.actions.serve($0) ?? ControlResponse(ok: false, error: "agterm-server is stopping")
            }
        #endif
        default: return await actions.serve(request)
        }
    }

    /// stop closes the socket, makes every close still inside its grace final, saves the store and gives up the
    /// state directory.
    public func stop() {
        guard lock != nil else { return }
        observer.stop()
        stopPerfCounters()
        socket?.stop()
        actions.streams.shutdown()
        socket = nil
        store.finalizeAllPendingCloses()
        actions.captureForegrounds()
        store.save()
        actions.pendingCloses?.record(store)
        if let writer = actions.stateWriter, !writer.drain(timeout: Self.stopWriteTimeout) {
            ServerLog.report("stopping with state writes still unfinished after \(Int(Self.stopWriteTimeout)) s; they are dropped")
            writer.close()
            // the write under way may still land: the folder stays locked until this process exits, so no other
            // server takes it and has its state written over
            if let lock { Self.heldUntilExit.append(lock) }
        }
        lock = nil
    }

    /// heldUntilExit keeps the lock of a server that stopped with a write still under way.
    nonisolated(unsafe) private static var heldUntilExit: [StateDirectoryLock] = []

    /// stopWriteTimeout bounds how long a stopping server waits for its queued state writes: well inside the 10 s
    /// `agterm-server update` waits for a detached server to exit before starting the new one, and systemd's 90 s.
    static let stopWriteTimeout: TimeInterval = 5
}
