import Foundation
import agtermCore

/// ServerInject is agterm-server's side of the #871 prototype: terminals that connect with `inject.accept` push their
/// workspaces, which the catalog lists after the server's own, and viewers' attaches of those panes, which the server's
/// agtermctl opens with `inject.attach`, travel to the pushing terminal over its connection.
///
/// Every connection runs on threads of its own; `changed` is told when the listed workspaces moved, `offline` which
/// sessions lost their terminal.
final class ServerInject: @unchecked Sendable {
    /// offlineKeep is how long a terminal's workspaces stay listed after its connection is lost.
    static let offlineKeep: TimeInterval = 30 * 60

    private final class Connection: @unchecked Sendable {
        let fd: Int32
        private let lock = NSLock()
        private var open = true

        init(fd: Int32) { self.fd = fd }

        var isOpen: Bool { lock.withLock { open } }

        /// send writes `frame` as one line; false once the connection failed or was closed.
        @discardableResult
        func send(_ frame: InjectFrame) -> Bool {
            let data = frame.line
            return lock.withLock {
                guard open else { return false }
                let sent = data.withUnsafeBytes { raw -> Bool in
                    guard let base = raw.baseAddress else { return true }
                    var offset = 0
                    while offset < data.count {
                        let count = UnixSocket.write(fd, base + offset, data.count - offset)
                        guard count > 0 else { return false }
                        offset += count
                    }
                    return true
                }
                if !sent { open = false }
                return sent
            }
        }

        func close() {
            let wasOpen = lock.withLock { () -> Bool in
                defer { open = false }
                return open
            }
            if wasOpen { UnixSocket.shutdown(fd) }
        }

        /// lines reads frames until the connection ends or goes silent past its read timeout, a line is no frame, or
        /// `handle` returns false.
        func lines(_ handle: (InjectFrame) -> Bool) {
            var reader = InjectLineReader()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = buffer.withUnsafeMutableBytes { UnixSocket.read(fd, $0.baseAddress!, $0.count) }
                guard count > 0 else { return }
                guard let lines = reader.append(Data(buffer[0..<count])) else { return }
                for line in lines where !line.isEmpty {
                    guard let frame = InjectFrame.decode(line), handle(frame) else { return }
                }
            }
        }
    }

    private struct Pusher {
        let id: String
        var host: String
        var connection: Connection?
        var workspaces: [CatalogWorkspace] = []
        var lostAt: Date?
    }

    /// Stream is one viewer's attach. Its frames are written on a queue of its own, so a viewer that stops reading
    /// holds only its own stream, whose terminal stops sending once `pending` reaches the window.
    private struct Stream {
        let pusher: String
        let viewer: Connection
        let queue: DispatchQueue
        var pending = 0
    }

    private let lock = NSLock()
    private var pushers: [String: Pusher] = [:]
    private var streams: [Int: Stream] = [:]
    private var nextStream = 1
    /// agtermctl is the server's own agtermctl, which injected panes' endpoints name.
    let agtermctl: String
    /// socket is this server's control socket, which injected panes' endpoints carry to that agtermctl.
    var socket: String?
    let log: @Sendable (String) -> Void
    var changed: @Sendable () -> Void = {}
    var offline: @Sendable (Set<UUID>) -> Void = { _ in }
    var now: @Sendable () -> Date = Date.init

    /// siblingAgtermctl is the agtermctl installed beside this agterm-server, which viewers' attach lines run.
    static var siblingAgtermctl: String {
        #if os(Windows)
        let name = "agtermctl.exe"
        #else
        let name = "agtermctl"
        #endif
        guard let executable = Bundle.main.executableURL else { return name }
        let url = executable.deletingLastPathComponent().appendingPathComponent(name)
        return url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    init(agtermctl: String, log: @escaping @Sendable (String) -> Void) {
        self.agtermctl = agtermctl
        self.log = log
    }

    /// workspaces is every pushed workspace as the catalog lists it, a terminal kept past `offlineKeep` dropped.
    var workspaces: [CatalogWorkspace] {
        lock.withLock {
            let now = now()
            pushers = pushers.filter { $0.value.lostAt.map { now.timeIntervalSince($0) < Self.offlineKeep } ?? true }
            return pushers.values.sorted { $0.id < $1.id }.flatMap { pusher in
                InjectRelay.injected(pusher.workspaces, pusher: pusher.id, host: pusher.host, offline: pusher.connection == nil,
                                     agtermctl: agtermctl, socket: socket)
            }
        }
    }

    /// Owner is the terminal a pushed session or workspace belongs to.
    struct Owner: Equatable {
        let host: String
        let online: Bool
    }

    /// owner is the terminal that pushed the session or workspace `id`, nil for one the server owns.
    func owner(of id: UUID) -> Owner? {
        lock.withLock {
            for pusher in pushers.values {
                let listed = pusher.workspaces.contains { $0.id == id || $0.sessions.contains { $0.id == id } }
                if listed { return Owner(host: pusher.host, online: pusher.connection != nil) }
            }
            return nil
        }
    }

    /// refusal is why `request` cannot act on a pushed row, nil for a request that names none. Operations on injected
    /// rows are the terminal's (#875); the prototype refuses them by name rather than as unknown ids.
    func refusal(for request: ControlRequest) -> String? {
        switch request.cmd {
        case .zmxPresent, .injectAccept, .injectAttach, .catalogSubscribe, .catalogOp, .tree, .version: return nil
        default: break
        }
        // a session created in, next to or under a pushed row would be the terminal's too: refused by name, not created
        let args = request.args
        let named = [request.target, args?.window, args?.workspace, args?.after, args?.before, args?.parent]
            + (args?.targets ?? []).map(Optional.some)
        for id in named.compactMap({ $0.flatMap(UUID.init(uuidString:)) }) {
            if let owner = owner(of: id) {
                return "this belongs to \(owner.host), which shows it here; change it on \(owner.host)"
            }
        }
        return nil
    }

    /// acceptPusher serves one terminal's connection until it ends or goes silent: `hello` first, then its catalog
    /// and its streams' bytes, with a ping every `pingInterval`.
    func acceptPusher(_ fd: Int32) {
        UnixSocket.setTimeouts(fd, read: Int(InjectFrame.silenceLimit), write: Int(InjectFrame.silenceLimit))
        let connection = Connection(fd: fd)
        Thread { [self] in
            defer {
                connection.close()
                UnixSocket.closeSocket(fd)
            }
            var pusherID: String?
            connection.lines { frame in
                guard let id = pusherID else {
                    guard case .hello(let id, let host, _) = frame, InjectRelay.isPusherID(id) else {
                        connection.send(.refused(reason: "an inject connection starts with hello and a valid id"))
                        return false
                    }
                    if let refusal = register(id: id, host: host, connection: connection) {
                        connection.send(.refused(reason: refusal))
                        return false
                    }
                    pusherID = id
                    connection.send(.welcome(version: InjectFrame.version))
                    log("inject: \(host) (\(id)) connected")
                    ping(connection)
                    return true
                }
                return handle(frame, from: id, connection: connection)
            }
            if let id = pusherID { lost(id) }
        }.start()
    }

    private func ping(_ connection: Connection) {
        Thread {
            while connection.isOpen {
                Thread.sleep(forTimeInterval: InjectFrame.pingInterval)
                guard connection.send(.ping) else { return }
            }
        }.start()
    }

    private func register(id: String, host: String, connection: Connection) -> String? {
        let refusal: String? = lock.withLock {
            if pushers[id]?.connection != nil { return "a terminal with id \(id) is already pushing here" }
            var pusher = pushers[id] ?? Pusher(id: id, host: host)
            pusher.host = host
            pusher.connection = connection
            pusher.lostAt = nil
            pushers[id] = pusher
            return nil
        }
        if refusal == nil { changed() }
        return refusal
    }

    private func handle(_ frame: InjectFrame, from id: String, connection: Connection) -> Bool {
        switch frame {
        case .catalog(let workspaces):
            lock.withLock { pushers[id]?.workspaces = workspaces }
            changed()
        case .data(let number, let bytes):
            let stream: Stream? = lock.withLock {
                guard var stream = streams[number], stream.pusher == id else { return nil }
                stream.pending += bytes.count
                streams[number] = stream
                return stream
            }
            guard let stream else { return true }
            // a terminal that ignores the window is held to it: the stream ends rather than grow without end
            guard stream.pending <= 4 * InjectFrame.window else {
                endStream(number, reason: "the terminal sent past its window")
                return true
            }
            stream.queue.async { [self] in
                guard stream.viewer.send(frame) else {
                    endStream(number, reason: nil)
                    return
                }
                lock.withLock { streams[number]?.pending -= bytes.count }
                connection.send(.ack(stream: number, bytes: bytes.count))
            }
        case .close(let number, let reason):
            guard let stream = lock.withLock({ streams[number].flatMap { $0.pusher == id ? $0 : nil } }) else { return true }
            lock.withLock { _ = streams.removeValue(forKey: number) }
            stream.queue.async {
                stream.viewer.send(.close(stream: 0, reason: reason))
                stream.viewer.close()
            }
        case .ping: connection.send(.pong)
        case .pong, .welcome, .resize, .open, .hello, .refused, .ack, .lost: break
        }
        return true
    }

    /// endStream ends a stream the server gave up on, telling the terminal so it stops reading the pane.
    private func endStream(_ number: Int, reason: String?) {
        let ended: (Stream, Connection?)? = lock.withLock {
            guard let stream = streams.removeValue(forKey: number) else { return nil }
            return (stream, pushers[stream.pusher]?.connection)
        }
        guard let (stream, connection) = ended else { return }
        connection?.send(.close(stream: number, reason: nil))
        stream.queue.async {
            if let reason { stream.viewer.send(.close(stream: 0, reason: reason)) }
            stream.viewer.close()
        }
    }

    /// lost keeps a terminal's workspaces, offline, and ends every attach that went through its connection.
    private func lost(_ id: String) {
        let (ended, sessions): ([Stream], Set<UUID>) = lock.withLock {
            pushers[id]?.connection = nil
            pushers[id]?.lostAt = now()
            let ended = streams.filter { $0.value.pusher == id }
            for key in ended.keys { streams.removeValue(forKey: key) }
            let sessions = Set((pushers[id]?.workspaces ?? []).flatMap { $0.sessions.map(\.id) })
            return (Array(ended.values), sessions)
        }
        for stream in ended {
            stream.queue.async {
                stream.viewer.send(.lost(stream: 0, reason: "the terminal's connection to this server was lost"))
                stream.viewer.close()
            }
        }
        log("inject: \(id) disconnected; its workspaces stay listed offline")
        offline(sessions)
        changed()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.offlineKeep + 1) { [weak self] in self?.changed() }
    }

    /// refusal is why an `inject.attach` of `name` on pusher `id` cannot be carried, nil when it can.
    func attachRefusal(pusher id: String?, daemon name: String?) -> String? {
        guard let id, InjectRelay.isPusherID(id) else { return "inject.attach requires the pushing terminal's id" }
        guard let name, !name.isEmpty else { return "inject.attach requires a daemon" }
        return lock.withLock {
            guard let pusher = pushers[id] else { return "no terminal \(id) pushes to this server" }
            guard pusher.connection != nil else { return InjectFrame.offlineRefusal(host: pusher.host) }
            return InjectRelay.daemon(named: name, in: pusher.workspaces) == nil ? "\(pusher.host) does not list that pane" : nil
        }
    }

    /// attach carries one viewer's attach over its pusher's connection until either side ends it. The viewer speaks
    /// the same frames, its stream number left 0.
    func attach(_ fd: Int32, pusher id: String, daemon name: String, columns: Int, rows: Int, lead: [String]? = nil) {
        UnixSocket.setTimeouts(fd, read: 0, write: Int(InjectFrame.silenceLimit))
        let viewer = Connection(fd: fd)
        let opened: (stream: Int, pusher: Connection, daemon: String)? = lock.withLock {
            guard let pusher = pushers[id], let connection = pusher.connection,
                  let daemon = InjectRelay.daemon(named: name, in: pusher.workspaces) else { return nil }
            let stream = nextStream
            nextStream += 1
            streams[stream] = Stream(pusher: id, viewer: viewer, queue: DispatchQueue(label: "inject.stream.\(stream)"))
            return (stream, connection, daemon)
        }
        guard let opened else {
            viewer.send(.close(stream: 0, reason: "the pane is no longer listed"))
            viewer.close()
            UnixSocket.closeSocket(fd)
            return
        }
        opened.pusher.send(.open(stream: opened.stream, daemon: opened.daemon, columns: columns, rows: rows, lead: lead))
        Thread { [self] in
            defer { UnixSocket.closeSocket(fd) }
            viewer.lines { frame in
                switch frame {
                case .data(_, let bytes): return opened.pusher.send(.data(stream: opened.stream, bytes: bytes))
                case .resize(_, let columns, let rows):
                    return opened.pusher.send(.resize(stream: opened.stream, columns: columns, rows: rows))
                case .close: return false
                default: return true
                }
            }
            let open = lock.withLock { streams.removeValue(forKey: opened.stream) != nil }
            if open { opened.pusher.send(.close(stream: opened.stream, reason: nil)) }
            viewer.close()
        }.start()
    }
}
