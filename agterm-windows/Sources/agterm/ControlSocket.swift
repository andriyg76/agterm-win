import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// ControlSocket serves agtermctl on `ControlResolve.socketPath`, an AF_UNIX socket as on a Mac: one JSON request line and one
/// response line per connection, except `catalog.subscribe`, whose connection stays open as a catalog stream. Accepting and
/// reading run on a thread of their own; each request runs on the main actor, so a slow server operation holds the next
/// connection, never the window.
final class ControlSocket: @unchecked Sendable {
    let path: String
    private let listener: Int32
    /// bound is the identity of the socket file this run bound (volume and file index), which tells it from one bound
    /// since: a creation time would not, since NTFS gives a file made again under a removed one's name its creation time
    private let bound: FileIdentity?
    private let lock = NSLock()
    private var closed = false

    private init(path: String, listener: Int32) {
        self.path = path
        self.listener = listener
        bound = Self.open(path, access: DWORD(FILE_READ_ATTRIBUTES)).flatMap { handle in
            defer { CloseHandle(handle) }
            return Self.identity(handle)
        }
    }

    typealias Handler = @MainActor (ControlRequest) async -> ControlResponse

    /// start listens at `path` and answers each request with `handle`; nil, logged, when the socket cannot be bound.
    static func start(path: String, version: String, handle: @escaping Handler) -> ControlSocket? {
        let listener: Int32
        do {
            listener = try UnixSocket.listening(path: path)
        } catch {
            log(.error, "control: cannot listen at \(path): \(error)")
            return nil
        }
        log("control: listening at \(path)")
        let socket = ControlSocket(path: path, listener: listener)
        let box = HandlerBox(handle: handle)
        Thread.detachNewThread { socket.serve(box) }
        return socket
    }

    private struct HandlerBox: @unchecked Sendable {
        let handle: Handler
    }

    private final class ReplyBox: @unchecked Sendable {
        var response = ControlResponse(ok: false, error: "no response")
    }

    private func serve(_ box: HandlerBox) {
        while true {
            let client = Int32(bitPattern: UInt32(truncatingIfNeeded: accept(SOCKET(UInt32(bitPattern: listener)), nil, nil)))
            guard client != -1 else {
                if !lock.withLock({ closed }) { log(.error, "control: accept failed: WSA error \(WSAGetLastError())") }
                return
            }
            // a client that connects and sends nothing would hold every later one
            var timeout: DWORD = 5000
            setsockopt(SOCKET(UInt32(bitPattern: client)), SOL_SOCKET, SO_RCVTIMEO, withUnsafeBytes(of: &timeout) { $0.baseAddress!.assumingMemoryBound(to: CChar.self) },
                       Int32(MemoryLayout<DWORD>.size))
            switch handle(client, box: box) {
            case .answered: UnixSocket.closeSocket(client)
            // zmx.reset quits only once its reply is out
            case .resetConfirmed:
                UnixSocket.closeSocket(client)
                Task { @MainActor in NativeApp.terminateIfResetPending() }
            case .streaming: break
            }
        }
    }

    /// close stops listening at quit and removes the socket file when it is still the one this run bound. Every install
    /// meets on one path (ControlResolve.socketPath), and another install's agterm may have bound it since: its file stays.
    /// The check and the removal go through one handle, so a file bound between them is never the one removed.
    func close() {
        guard lock.withLock({ () -> Bool in defer { closed = true }; return !closed }) else { return }
        UnixSocket.closeSocket(listener)
        guard let bound else { return }
        guard let handle = Self.open(path, access: DWORD(DELETE) | DWORD(FILE_READ_ATTRIBUTES)) else { return }
        defer { CloseHandle(handle) }
        guard Self.identity(handle) == bound else {
            log("control: \(path) was bound again since, so it stays")
            return
        }
        var disposition = FILE_DISPOSITION_INFO()
        withUnsafeMutableBytes(of: &disposition) { $0[0] = 1 }
        if SetFileInformationByHandle(handle, FileDispositionInfo, &disposition, DWORD(MemoryLayout<FILE_DISPOSITION_INFO>.size)) {
            log("control: removed \(path)")
        } else {
            log(.warn, "control: could not remove \(path): error \(GetLastError())")
        }
    }

    struct FileIdentity: Equatable {
        let volume: DWORD, high: DWORD, low: DWORD
    }

    /// open opens the file at `path` itself, a socket's reparse point not followed; nil when there is none.
    private static func open(_ path: String, access: DWORD) -> HANDLE? {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    private static func identity(_ handle: HANDLE) -> FileIdentity? {
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &info) else { return nil }
        return FileIdentity(volume: info.dwVolumeSerialNumber, high: info.nFileIndexHigh, low: info.nFileIndexLow)
    }

    private enum Outcome {
        case answered, resetConfirmed
        /// streaming is a `catalog.subscribe` whose connection a catalog stream now owns.
        case streaming
    }

    /// handle answers one request.
    private func handle(_ client: Int32, box: HandlerBox) -> Outcome {
        guard let line = Self.readLine(client) else { return .answered }
        let reply = ReplyBox()
        var resetConfirmed = false
        do {
            let request = try JSONDecoder().decode(ControlRequest.self, from: line).localPaths
            if request.cmd == .catalogSubscribe {
                let adopted = NativeOrigin.subscribe(client) { Self.send($0, to: client) }
                log(.outcome(adopted), "control: catalog.subscribe \(adopted ? "streaming" : "refused")")
                return adopted ? .streaming : .answered
            }
            if request.cmd == .zmxPresent {
                let adopted = NativeOrigin.present(client, target: request.target) { Self.send($0, to: client) }
                log(.outcome(adopted), "control: zmx.present \(adopted ? "streaming" : "refused")")
                return adopted ? .streaming : .answered
            }
            if request.cmd == .sessionOverlayJobRun {
                let adopted = NativeOrigin.runJob(client, target: request.target, token: request.args?.token) { Self.send($0, to: client) }
                log(.outcome(adopted), "control: session.overlay.job.run \(adopted ? "streaming" : "refused")")
                return adopted ? .streaming : .answered
            }
            if request.cmd == .sessionOverlayPageServe {
                let adopted = NativeOrigin.servePage(client, token: request.target) { Self.send($0, to: client) }
                log(.outcome(adopted), "control: session.overlay.page.serve \(adopted ? "streaming" : "refused")")
                return adopted ? .streaming : .answered
            }
            if let refusal = WindowsProcessList.workerRefusal(request, client: client) {
                reply.response = refusal
                _ = Self.send(reply.response, to: client)
                return .answered
            }
            PerfCounters.tally(.controlRequests)
            let read = PerfCounters.now()
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                PerfCounters.record(.controlQueued, since: read)
                let began = PerfCounters.now()
                // the counters and the log level answer for themselves, before the dispatcher, which knows nothing of them
                switch request.cmd {
                case .debugCounters: reply.response = NativeApp.perfCounters(request)
                case .logLevel: reply.response = LogState.answer(request)
                default: reply.response = await box.handle(request)
                }
                PerfCounters.record(.controlRun, since: began)
                log(request.logLevel(reply.response), "control: \(request.cmd.rawValue) \(reply.response.ok ? "ok" : reply.response.error ?? "failed")")
                done.signal()
            }
            done.wait()
            resetConfirmed = request.cmd == .zmxReset && reply.response.ok
        } catch let error as DecodingError {
            reply.response = ControlResponse(ok: false, error: "invalid request: \(Self.context(of: error))")
        } catch {
            reply.response = ControlResponse(ok: false, error: "invalid request: \(error)")
        }
        let replying = PerfCounters.now()
        _ = Self.send(reply.response, to: client)
        PerfCounters.record(.controlReply, since: replying)
        return resetConfirmed ? .resetConfirmed : .answered
    }

    /// send writes `response` as one line; false when it could not be written whole.
    private static func send(_ response: ControlResponse, to client: Int32) -> Bool {
        guard var data = try? JSONEncoder().encode(response) else { return false }
        data.append(UInt8(ascii: "\n"))
        return data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = UnixSocket.write(client, raw.baseAddress! + offset, raw.count - offset)
                if sent <= 0 { return false }
                offset += sent
            }
            return true
        }
    }

    private static func context(of error: DecodingError) -> String {
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .keyNotFound(_, let context), .dataCorrupted(let context):
            context.debugDescription
        @unknown default:
            "\(error)"
        }
    }

    /// readLine reads the request up to its newline, nil past the shared request cap or when the client hangs up first.
    private static func readLine(_ client: Int32) -> Data? {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { UnixSocket.read(client, $0.baseAddress!, $0.count) }
            guard count > 0 else { return nil }
            if let end = chunk[0..<count].firstIndex(of: UInt8(ascii: "\n")) {
                line.append(contentsOf: chunk[0..<end])
                return line
            }
            line.append(contentsOf: chunk[0..<count])
            if line.count > ControlWire.maxRequestLineBytes { return nil }
        }
    }
}
