import Foundation
import agtermCore

/// ServerInject is agterm-server's side of the #871 prototype: terminals that connect with `inject.accept` push their
/// workspaces, which the catalog lists after the server's own, and viewers' attaches of those panes, which the server's
/// agtermctl opens with `inject.attach`, travel to the pushing terminal over its connection.
///
/// Every connection runs on threads of its own; `changed` is told when the listed workspaces moved.
final class ServerInject: @unchecked Sendable {
    /// offlineKeep is how long a terminal's workspaces stay listed after its connection is lost.
    static let offlineKeep: TimeInterval = 30 * 60

    private final class Connection: @unchecked Sendable {
        let fd: Int32
        private let lock = NSLock()
        private var open = true

        init(fd: Int32) { self.fd = fd }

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

        /// lines reads frames until the connection ends, a line is no frame, or `handle` returns false.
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

    private struct Stream {
        let pusher: String
        let viewer: Connection
    }

    private let lock = NSLock()
    private var pushers: [String: Pusher] = [:]
    private var streams: [Int: Stream] = [:]
    private var nextStream = 1
    /// agtermctl is the server's own agtermctl, which injected panes' endpoints name.
    let agtermctl: String
    let log: @Sendable (String) -> Void
    var changed: @Sendable () -> Void = {}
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
                                     agtermctl: agtermctl)
            }
        }
    }

    /// acceptPusher serves one terminal's connection until it ends: `hello` first, then its catalog and its streams' bytes.
    func acceptPusher(_ fd: Int32) {
        UnixSocket.setTimeouts(fd, read: 0, write: 30)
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
                    return true
                }
                return handle(frame, from: id, connection: connection)
            }
            if let id = pusherID { lost(id) }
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
        case .data(let stream, _), .close(let stream, _):
            guard let viewer = lock.withLock({ streams[stream].flatMap { $0.pusher == id ? $0.viewer : nil } }) else { return true }
            viewer.send(frame)
            if case .close = frame {
                lock.withLock { _ = streams.removeValue(forKey: stream) }
                viewer.close()
            }
        case .ping: connection.send(.pong)
        case .pong, .welcome, .resize, .open, .hello, .refused: break
        }
        return true
    }

    /// lost keeps a terminal's workspaces, offline, and ends every attach that went through its connection.
    private func lost(_ id: String) {
        let viewers: [Connection] = lock.withLock {
            pushers[id]?.connection = nil
            pushers[id]?.lostAt = now()
            let ended = streams.filter { $0.value.pusher == id }
            for key in ended.keys { streams.removeValue(forKey: key) }
            return ended.values.map(\.viewer)
        }
        for viewer in viewers {
            viewer.send(.close(stream: 0, reason: "the terminal's connection to this server was lost"))
            viewer.close()
        }
        log("inject: \(id) disconnected; its workspaces stay listed offline")
        changed()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.offlineKeep + 1) { [weak self] in self?.changed() }
    }

    /// refusal is why an `inject.attach` of `name` on pusher `id` cannot be carried, nil when it can.
    func attachRefusal(pusher id: String?, daemon name: String?) -> String? {
        guard let id, InjectRelay.isPusherID(id) else { return "inject.attach requires the pushing terminal's id" }
        guard let name, !name.isEmpty else { return "inject.attach requires a daemon" }
        return lock.withLock {
            guard let pusher = pushers[id] else { return "no terminal \(id) pushes to this server" }
            guard pusher.connection != nil else { return "\(pusher.host) is offline" }
            return InjectRelay.daemon(named: name, in: pusher.workspaces) == nil ? "\(pusher.host) does not list that pane" : nil
        }
    }

    /// attach carries one viewer's attach over its pusher's connection until either side ends it. The viewer speaks
    /// the same frames, its stream number left 0.
    func attach(_ fd: Int32, pusher id: String, daemon name: String, columns: Int, rows: Int) {
        UnixSocket.setTimeouts(fd, read: 0, write: 30)
        let viewer = Connection(fd: fd)
        let opened: (stream: Int, pusher: Connection, daemon: String)? = lock.withLock {
            guard let pusher = pushers[id], let connection = pusher.connection,
                  let daemon = InjectRelay.daemon(named: name, in: pusher.workspaces) else { return nil }
            let stream = nextStream
            nextStream += 1
            streams[stream] = Stream(pusher: id, viewer: viewer)
            return (stream, connection, daemon)
        }
        guard let opened else {
            viewer.send(.close(stream: 0, reason: "the pane is no longer listed"))
            viewer.close()
            UnixSocket.closeSocket(fd)
            return
        }
        opened.pusher.send(.open(stream: opened.stream, daemon: opened.daemon, columns: columns, rows: rows))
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
