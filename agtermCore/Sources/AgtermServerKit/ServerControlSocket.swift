import Foundation
import agtermCore

/// ServerControlSocket serves agterm-server's control socket: one newline-delimited request and one reply per
/// connection, handled inline on a single accept thread but for the waiting commands, as the Mac app serves its own. A streaming command's
/// connection goes on to the adopter once its reply is written.
public final class ServerControlSocket: @unchecked Sendable {
    public typealias Handler = @Sendable (ControlRequest) async -> ControlResponse
    /// Adopter is handed a streaming command's connection with its reply and whether the reply was written; true
    /// means it now owns the descriptor.
    public typealias Adopter = @Sendable (_ conn: Int32, _ request: ControlRequest, _ response: ControlResponse,
                                          _ written: Bool) -> Bool

    static let streamingCommands: Set<Command> = [.zmxPresent, .catalogSubscribe, .sessionOverlayJobRun,
                                                   .sessionOverlayPageServe]
    /// waitingCommands read files or wait for a viewer, so each is answered from a thread of its own.
    static let waitingCommands: Set<Command> = [.reviewOpen, .reviewShow, .reviewNote, .reviewSubmit, .reviewMove, .reviewLater, .sessionOverlayClose,
                                                .sessionOverlayOpenFile, .sessionOverlayDiff, .sessionOverlayFollow, .sessionOverlaySearch,
                                                .sessionOverlayChanges, .sessionOverlayFiles, .sessionOverlayWrap, .sessionOverlayExpand]

    static let readTimeoutSeconds = 5
    static let writeTimeoutSeconds = 5
    /// Bounds a whole request read, since the receive timeout bounds each `read` alone.
    static let readDeadlineSeconds = 10

    private let path: String
    private let handler: Handler
    private let adopter: Adopter?
    /// replied runs on the accept thread after each reply is written, before the next connection: `server.stop` stops
    /// there, so its caller has the answer before the socket goes.
    private let replied: (@Sendable (ControlRequest, ControlResponse) -> Void)?
    private let lock = NSLock()
    private var loop: ControlAcceptLoop?

    public init(path: String, handler: @escaping Handler, adopter: Adopter? = nil,
                replied: (@Sendable (ControlRequest, ControlResponse) -> Void)? = nil) {
        self.path = path
        self.handler = handler
        self.adopter = adopter
        self.replied = replied
    }

    /// start binds the socket, mode 0600, and starts accepting. The caller holds the state-directory lock, which
    /// is what makes removing a stale file at the path safe.
    public func start() throws {
        let fd = try UnixSocket.listening(path: path)
        guard let loop = ControlAcceptLoop(listenFD: fd) else {
            UnixSocket.closeSocket(fd)
            try? FileManager.default.removeItem(atPath: path)
            throw UnixSocket.Failure.system("accept loop setup failed")
        }
        lock.withLock { self.loop = loop }
        let handler = handler, adopter = adopter, replied = replied
        let thread = Thread {
            while let conn = loop.next() { Self.serve(conn, handler: handler, adopter: adopter, replied: replied) }
            loop.finish()
        }
        thread.name = "agterm-server.control.accept"
        thread.start()
    }

    /// stop ends the accept loop and removes the socket file.
    public func stop() {
        let loop = lock.withLock { () -> ControlAcceptLoop? in
            defer { self.loop = nil }
            return self.loop
        }
        guard let loop else { return }
        loop.stop()
        try? FileManager.default.removeItem(atPath: path)
    }

    static func serve(_ conn: Int32, handler: @escaping Handler, adopter: Adopter? = nil,
                      replied: (@Sendable (ControlRequest, ControlResponse) -> Void)? = nil) {
        var handedOff = false
        defer { if !handedOff { UnixSocket.closeSocket(conn) } }
        #if canImport(Darwin)
        var noSigPipe: Int32 = 1
        setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        #endif
        UnixSocket.setTimeouts(conn, read: readTimeoutSeconds, write: writeTimeoutSeconds)

        guard let line = readLine(conn) else {
            _ = write(conn, ControlResponse(ok: false, error: "request too large or read failed"))
            return
        }
        let request: ControlRequest
        do {
            request = try JSONDecoder().decode(ControlRequest.self, from: line).localPaths
        } catch {
            _ = write(conn, ControlResponse(ok: false, error: ControlWire.invalidRequestMessage(error)))
            return
        }
        #if os(Windows)
        if let refusal = WindowsProcessList.workerRefusal(request, client: conn) {
            _ = write(conn, refusal)
            return
        }
        #endif
        PerfCounters.tally(.controlRequests)
        let read = PerfCounters.now()
        let run: @Sendable () async -> ControlResponse = {
            PerfCounters.record(.controlQueued, since: read)
            let began = PerfCounters.now()
            let response = await handler(request)
            PerfCounters.record(.controlRun, since: began)
            return response
        }
        if waitingCommands.contains(request.cmd) {
            handedOff = true
            let answer: @Sendable () -> Void = {
                defer { UnixSocket.closeSocket(conn) }
                _ = write(conn, runBlocking(run))
            }
            return Thread(block: answer).start()
        }
        let response = runBlocking(run)
        let replying = PerfCounters.now()
        let written = write(conn, response)
        PerfCounters.record(.controlReply, since: replying)
        if streamingCommands.contains(request.cmd), let adopter { handedOff = adopter(conn, request, response, written) }
        replied?(request, response)
    }

    /// readLine reads up to the first newline; nil on EOF before any byte, a read error, the size cap or the
    /// overall deadline.
    static func readLine(_ conn: Int32) -> Data? {
        var buffer = Data()
        var byte: UInt8 = 0
        let deadline = DispatchTime.now() + .seconds(readDeadlineSeconds)
        while true {
            if DispatchTime.now() > deadline { return nil }
            let count = UnixSocket.read(conn, &byte, 1)
            if count == 0 { return buffer.isEmpty ? nil : buffer }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if byte == UInt8(ascii: "\n") { return buffer }
            buffer.append(byte)
            if buffer.count > ControlWire.maxRequestLineBytes { return nil }
        }
    }

    /// write sends `response` as one line. A client that hung up fails it with EPIPE instead of SIGPIPE.
    static func write(_ conn: Int32, _ response: ControlResponse) -> Bool {
        guard var data = try? JSONEncoder().encode(response) else { return false }
        data.append(UInt8(ascii: "\n"))
        return data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let count = UnixSocket.write(conn, base + offset, data.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    /// runBlocking runs `body` on a fresh task and blocks the accept thread until it finishes.
    static func runBlocking<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        // above the default: a same-priority task waits behind every task already queued on the shared pool
        Task(priority: .high) {
            box.value = await body()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }

    private final class ResultBox<T>: @unchecked Sendable {
        var value: T?
    }
}
