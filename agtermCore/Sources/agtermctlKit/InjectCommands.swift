import ArgumentParser
import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#endif

/// InjectCommands is the #871 prototype's agtermctl side: `inject accept` runs on agterm-server's host at the far end of
/// a terminal's transport, `inject push` runs on the terminal's host and pushes its windows through that transport.
struct InjectCommands: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inject",
        abstract: "Show this terminal's sessions in an agterm-server's catalog over a connection it opens (prototype, #871).",
        shouldDisplay: false,
        subcommands: [Accept.self, Push.self])

    struct Accept: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Carry a terminal's inject frames between stdin/stdout and this host's agterm-server.")

        @OptionGroup var options: BasicOptions

        func run() throws {
            let socket = try SocketClient(path: options.socketPath()).connect()
            defer { UnixSocket.closeSocket(socket) }
            UnixSocket.setTimeouts(socket, read: 0, write: 0)
            let bridge = StreamBridge(socket: socket, input: STDIN_FILENO, output: STDOUT_FILENO)
            try bridge.open(ControlRequest(cmd: .injectAccept))
            bridge.pump()
        }
    }

    struct Push: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Push this terminal's windows to an agterm-server through TRANSPORT, a command whose stdin and stdout reach `agtermctl inject accept` there.",
            discussion: "Example: agtermctl inject push -- ssh build-box agtermctl inject accept")

        @OptionGroup var options: BasicOptions

        @Option(help: "The id the server keeps this terminal's rows under; the same id gets the same rows back.")
        var id: String?

        @Option(help: "The name the server shows before each workspace; this host's name by default.")
        var host: String?

        @Option(help: "Seconds between catalog reads.")
        var interval: Double = 2

        @Argument(parsing: .captureForPassthrough, help: "The transport command.")
        var transport: [String] = []

        func run() throws {
            let argv = transport.first == "--" ? Array(transport.dropFirst()) : transport
            guard !argv.isEmpty else { throw ValidationError("name the transport command after --") }
            let name = host ?? ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "PC"
            let pusherID = id ?? InjectPusher.defaultID(name)
            guard InjectRelay.isPusherID(pusherID) else { throw ValidationError("--id takes letters, digits, - and _") }
            let pusher = InjectPusher(socket: options.socketPath(), id: pusherID, host: name, interval: interval)
            throw ExitCode(pusher.run(transport: argv))
        }
    }
}

/// InjectPusher runs one push: the transport process, the terminal's catalog read every `interval`, and a pane console
/// for each stream the server opens.
final class InjectPusher: @unchecked Sendable {
    let socket: String
    let id: String
    let host: String
    let interval: TimeInterval

    private let lock = NSLock()
    private var input: FileHandle?
    private var workspaces: [CatalogWorkspace] = []
    private var consoles: [Int: InjectPaneConsole] = [:]
    /// unacked is each stream's data the server has not yet acknowledged; a console's reader waits on `credit` while
    /// its stream is at the window, so a viewer that stops reading holds back only its own pane.
    private var unacked: [Int: Int] = [:]
    private let credit = NSCondition()
    private var lastHeard = Date()
    private let welcomed = DispatchSemaphore(value: 0)
    private var refusal: String?

    init(socket: String, id: String, host: String, interval: TimeInterval) {
        self.socket = socket
        self.id = id
        self.host = host
        self.interval = interval
    }

    static func defaultID(_ host: String) -> String {
        let cleaned = host.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return cleaned.isEmpty ? "terminal" : String(cleaned.prefix(64))
    }

    func run(transport argv: [String]) -> Int32 {
        let process = Process()
        process.executableURL = RelayRun.executable(argv[0])
        process.arguments = Array(argv.dropFirst())
        let toTransport = Pipe(), fromTransport = Pipe()
        process.standardInput = toTransport
        process.standardOutput = fromTransport
        do { try process.run() } catch {
            StandardError.write("agtermctl: could not start \(argv[0]): \(error)\n")
            return 255
        }
        lock.withLock { input = toTransport.fileHandleForWriting }
        let reading = fromTransport.fileHandleForReading
        Thread { [self] in
            var reader = InjectLineReader()
            while true {
                let chunk = reading.availableData
                guard !chunk.isEmpty, let lines = reader.append(chunk) else { break }
                for line in lines where !line.isEmpty {
                    if let frame = InjectFrame.decode(line) { handle(frame) }
                }
            }
            welcomed.signal()
        }.start()

        send(.hello(id: id, host: host, version: InjectFrame.version))
        guard welcomed.wait(timeout: .now() + 30) == .success, process.isRunning, lock.withLock({ refusal }) == nil else {
            StandardError.write("agtermctl: the server did not take the push: \(lock.withLock { refusal } ?? "no answer")\n")
            process.terminate()
            return 1
        }
        StandardError.write("agtermctl: pushing to the server as \(host) (\(id))\n")
        Thread { [self] in
            // a transport that hangs without closing: the server pings every interval, so silence means it is gone
            while process.isRunning {
                Thread.sleep(forTimeInterval: 1)
                if Date().timeIntervalSince(lock.withLock({ lastHeard })) > InjectFrame.silenceLimit {
                    StandardError.write("agtermctl: the server went silent; ending the transport\n")
                    process.terminate()
                    return
                }
            }
        }.start()
        var sent: [CatalogWorkspace]?
        var lastPing = Date()
        while process.isRunning {
            if let current = InjectCatalogRead.workspaces(socket: socket), current != sent {
                lock.withLock { workspaces = current }
                if send(.catalog(current)) { sent = current }
            }
            if Date().timeIntervalSince(lastPing) >= 10 {
                send(.ping)
                lastPing = Date()
            }
            Thread.sleep(forTimeInterval: interval)
        }
        for console in lock.withLock({ Array(consoles.values) }) { console.close() }
        StandardError.write("agtermctl: the transport ended (\(process.terminationStatus))\n")
        return 1
    }

    @discardableResult
    func send(_ frame: InjectFrame) -> Bool {
        lock.withLock {
            guard let input else { return false }
            do {
                try input.write(contentsOf: frame.line)
                return true
            } catch {
                self.input = nil
                return false
            }
        }
    }

    private func handle(_ frame: InjectFrame) {
        lock.withLock { lastHeard = Date() }
        switch frame {
        case .welcome: welcomed.signal()
        case .refused(let reason):
            lock.withLock { refusal = reason }
            welcomed.signal()
        case .ping: send(.pong)
        case .open(let stream, let daemon, let columns, let rows, let lead):
            open(stream, daemon: daemon, columns: columns, rows: rows, lead: lead.flatMap(ZmxLeadAttachment.init(assignments:)))
        case .data(let stream, let bytes): lock.withLock { consoles[stream] }?.write(bytes)
        case .resize(let stream, let columns, let rows): lock.withLock { consoles[stream] }?.resize(columns: columns, rows: rows)
        case .close(let stream, _):
            lock.withLock { consoles.removeValue(forKey: stream) }?.close()
            settle(stream, acked: nil)
        case .ack(let stream, let bytes): settle(stream, acked: bytes)
        case .pong, .hello, .catalog, .lost: break
        }
    }

    /// settle takes `acked` bytes off a stream's unacknowledged data, or forgets the stream for nil, and wakes its reader.
    private func settle(_ stream: Int, acked: Int?) {
        credit.lock()
        if let acked { unacked[stream].map { unacked[stream] = max(0, $0 - acked) } } else { unacked.removeValue(forKey: stream) }
        credit.broadcast()
        credit.unlock()
    }

    /// sendData sends a console's output once its stream is under the window; false once the stream is gone.
    private func sendData(_ stream: Int, _ bytes: Data) -> Bool {
        credit.lock()
        while let pending = unacked[stream], pending >= InjectFrame.window { credit.wait() }
        guard unacked[stream] != nil else {
            credit.unlock()
            return false
        }
        unacked[stream, default: 0] += bytes.count
        credit.unlock()
        return send(.data(stream: stream, bytes: bytes))
    }

    /// open attaches a pane this terminal pushed, never anything else, in a console of its own.
    private func open(_ stream: Int, daemon: String, columns: Int, rows: Int, lead: ZmxLeadAttachment?) {
        guard let pane = lock.withLock({ InjectRelay.pane(daemon, in: workspaces) }) else {
            send(.close(stream: stream, reason: "\(host) does not list that pane"))
            return
        }
        credit.lock()
        unacked[stream] = 0
        credit.unlock()
        do {
            let console = try InjectPaneConsole(endpoint: pane.endpoint, daemon: daemon, columns: columns, rows: rows, lead: lead,
                                                onOutput: { [weak self] bytes in _ = self?.sendData(stream, bytes) },
                                                onExit: { [weak self] in
                guard let self, lock.withLock({ consoles.removeValue(forKey: stream) }) != nil else { return }
                settle(stream, acked: nil)
                send(.close(stream: stream, reason: nil))
            })
            lock.withLock { consoles[stream] = console }
        } catch {
            settle(stream, acked: nil)
            send(.close(stream: stream, reason: "\(host) could not attach the pane: \(error)"))
        }
    }
}

/// InjectCatalogRead reads the terminal's windows once, as an all-windows viewer: every window it lists, its snapshot's
/// workspaces in the listed order.
enum InjectCatalogRead {
    nonisolated(unsafe) private static var lastNote = ""

    /// note says on stderr why a read gave nothing, once per change, so a push that lists nothing explains itself.
    private static func note(_ text: String) -> [CatalogWorkspace]? {
        if text != lastNote { StandardError.write("agtermctl: reading this terminal's windows: \(text)\n") }
        lastNote = text
        return nil
    }

    static func workspaces(socket path: String) -> [CatalogWorkspace]? {
        let fd: Int32
        do { fd = try SocketClient(path: path, callTimeout: 5).connect() } catch { return note("cannot connect: \(error)") }
        defer { UnixSocket.closeSocket(fd) }
        UnixSocket.setTimeouts(fd, read: 5, write: 5)
        guard var request = try? JSONEncoder().encode(ControlRequest(cmd: .catalogSubscribe)) else { return nil }
        request.append(UInt8(ascii: "\n"))
        guard StreamBridge.sendAll(fd, request) else { return note("the request was not sent") }
        var reader = InjectLineReader()
        var pending: [Data] = []
        func next() -> Data? {
            while pending.isEmpty {
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                let count = buffer.withUnsafeMutableBytes { UnixSocket.read(fd, $0.baseAddress!, $0.count) }
                guard count > 0, let lines = reader.append(Data(buffer[0..<count])) else { return nil }
                pending += lines
            }
            return pending.removeFirst()
        }
        guard let reply = next() else { return note("no reply to catalog.subscribe") }
        guard (try? JSONDecoder().decode(ControlResponse.self, from: reply))?.ok == true else {
            return note("catalog.subscribe refused: \(String(decoding: reply.prefix(300), as: UTF8.self))")
        }
        guard let hello = try? CatalogCodec.encode(.hello(CatalogHello(version: CatalogCodec.version, windows: true))),
              StreamBridge.sendAll(fd, hello) else { return note("the hello was not sent") }
        var order: [Foundation.UUID]?
        var snapshots: [Foundation.UUID: CatalogSnapshot] = [:]
        var chunks: [Foundation.UUID: [Int: String]] = [:]
        var kinds: [String] = []
        while let line = next() {
            guard let frame = try? JSONDecoder().decode(CatalogFrame.self, from: line) else {
                kinds.append("undecodable")
                continue
            }
            kinds.append(String(describing: frame).prefix(40).description)
            switch frame {
            case .windows(let entries):
                order = entries.map(\.id)
                for entry in entries {
                    guard let wrapped = try? CatalogCodec.encode(.window(entry.id, .hello(CatalogHello(version: CatalogCodec.version)))),
                          StreamBridge.sendAll(fd, wrapped) else { return note("a window hello was not sent") }
                }
            case .window(let id, .snapshot(let snapshot)): snapshots[id] = snapshot
            case .window(let id, .chunk(let index, let data)): chunks[id, default: [:]][index] = data
            case .window(let id, .commit(_, _, let count)):
                let parts = (0..<count).compactMap { chunks[id]?[$0] }
                guard parts.count == count, let json = Data(base64Encoded: parts.joined()),
                      let snapshot = try? JSONDecoder().decode(CatalogSnapshot.self, from: json) else { return note("a chunked snapshot did not decode") }
                snapshots[id] = snapshot
            case .refused(let reason, _): return note("refused: \(reason)")
            case .window(let id, .refused(let reason, _)): return note("window \(id) refused: \(reason)")
            default: break
            }
            if let order, order.allSatisfy({ snapshots[$0] != nil }) {
                let workspaces = order.flatMap { snapshots[$0]?.workspaces ?? [] }
                _ = note("\(order.count) window(s), \(workspaces.count) workspace(s), \(workspaces.flatMap(\.sessions).count) session(s)")
                return workspaces
            }
        }
        return note("the stream ended after \(kinds.prefix(8).joined(separator: ", "))")
    }
}

/// InjectAttach is a viewer's attach of an injected pane: the server's agtermctl, run by the viewer's attach line with
/// `ZMX_DIR` naming the pushing terminal, carries this console's bytes to the server and the pane's back.
enum InjectAttach {
    static func run(pusher: String, daemon: String, socket: String, fallback: [String]) -> Int32 {
        let console = InjectViewerConsole()
        let size = console.size()
        var args = ControlArgs()
        args.window = pusher
        (args.width, args.height) = (size.columns, size.rows)
        let environment = ProcessInfo.processInfo.environment
        let lead = [ZmxLeadAttachment.nonceVariable, ZmxLeadAttachment.claimVariable, ZmxLeadAttachment.reclaimVariable]
            .compactMap { name in environment[name].map { "\(name)=\($0)" } }
        if !lead.isEmpty { args.relay = ControlRelayRequest(kind: .attach, lead: lead) }
        let fd: Int32
        do {
            fd = try SocketClient(path: socket, callTimeout: 10).connect()
            let bridge = StreamBridge(socket: fd, input: -1, output: -1)
            try bridge.open(ControlRequest(cmd: .injectAttach, target: daemon, args: args))
        } catch {
            StandardError.write("agtermctl: \(error)\n")
            if InjectFrame.isOfflineRefusal(String(describing: error)) { return InjectFrame.lostStatus }
            return RelayRun.runFallback(fallback) ?? 1
        }
        UnixSocket.setTimeouts(fd, read: 0, write: 0)
        defer { UnixSocket.closeSocket(fd) }
        let sendLock = NSLock()
        let send: @Sendable (InjectFrame) -> Bool = { frame in
            sendLock.withLock { StreamBridge.sendAll(fd, frame.line) }
        }
        console.enterRaw()
        defer { console.leaveRaw() }
        Thread {
            while true {
                let bytes = console.read()
                guard !bytes.isEmpty, send(.data(stream: 0, bytes: bytes)) else { break }
            }
            _ = send(.close(stream: 0, reason: nil))
            UnixSocket.shutdown(fd)
        }.start()
        Thread {
            var last = size
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                let now = console.size()
                guard now != last else { continue }
                last = now
                guard send(.resize(stream: 0, columns: now.columns, rows: now.rows)) else { return }
            }
        }.start()
        var reader = InjectLineReader()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var reason: String?
        var status: Int32 = 0
        reading: while true {
            let count = buffer.withUnsafeMutableBytes { UnixSocket.read(fd, $0.baseAddress!, $0.count) }
            guard count > 0, let lines = reader.append(Data(buffer[0..<count])) else { break }
            for line in lines where !line.isEmpty {
                switch InjectFrame.decode(line) {
                case .data(_, let bytes)?: console.write(bytes)
                case .close(_, let why)?:
                    reason = why
                    break reading
                case .lost(_, let why)?:
                    (reason, status) = (why, InjectFrame.lostStatus)
                    break reading
                default: continue
                }
            }
        }
        console.leaveRaw()
        if let reason { StandardError.write("agterm: \(reason)\n") }
        return status
    }
}

/// InjectViewerConsole is the attaching agtermctl's own terminal: raw while attached, its size polled.
final class InjectViewerConsole: @unchecked Sendable {
    struct Size: Equatable {
        var columns: Int
        var rows: Int
    }

    private var restored = true
    #if os(Windows)
    private let input = GetStdHandle(STD_INPUT_HANDLE)
    private let output = GetStdHandle(STD_OUTPUT_HANDLE)
    private var inputMode: DWORD = 0
    private var outputMode: DWORD = 0
    private var hadInputMode = false
    private var hadOutputMode = false

    func size() -> Size {
        var info = CONSOLE_SCREEN_BUFFER_INFO()
        guard GetConsoleScreenBufferInfo(output, &info) else { return Size(columns: 80, rows: 24) }
        return Size(columns: Int(info.srWindow.Right - info.srWindow.Left) + 1, rows: Int(info.srWindow.Bottom - info.srWindow.Top) + 1)
    }

    func enterRaw() {
        hadInputMode = GetConsoleMode(input, &inputMode)
        hadOutputMode = GetConsoleMode(output, &outputMode)
        if hadInputMode { SetConsoleMode(input, DWORD(ENABLE_VIRTUAL_TERMINAL_INPUT)) }
        if hadOutputMode {
            SetConsoleMode(output, outputMode | DWORD(ENABLE_VIRTUAL_TERMINAL_PROCESSING) | DWORD(DISABLE_NEWLINE_AUTO_RETURN))
        }
        restored = false
    }

    func leaveRaw() {
        guard !restored else { return }
        restored = true
        if hadInputMode { SetConsoleMode(input, inputMode) }
        if hadOutputMode { SetConsoleMode(output, outputMode) }
    }

    func read() -> Data {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var count: DWORD = 0
        guard ReadFile(input, &buffer, DWORD(buffer.count), &count, nil), count > 0 else { return Data() }
        return Data(buffer[0..<Int(count)])
    }

    func write(_ bytes: Data) {
        bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                var written: DWORD = 0
                guard WriteFile(output, raw.baseAddress! + offset, DWORD(raw.count - offset), &written, nil), written > 0 else { return }
                offset += Int(written)
            }
        }
    }
    #else
    private var saved = termios()
    private var hadTermios = false

    func size() -> Size {
        var window = winsize()
        guard ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &window) == 0, window.ws_col > 0 else { return Size(columns: 80, rows: 24) }
        return Size(columns: Int(window.ws_col), rows: Int(window.ws_row))
    }

    func enterRaw() {
        hadTermios = tcgetattr(STDIN_FILENO, &saved) == 0
        guard hadTermios else { return }
        var raw = saved
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSANOW, &raw)
        restored = false
    }

    func leaveRaw() {
        guard !restored else { return }
        restored = true
        if hadTermios { tcsetattr(STDIN_FILENO, TCSANOW, &saved) }
    }

    func read() -> Data { FileHandle.standardInput.availableData }

    func write(_ bytes: Data) { FileHandle.standardOutput.write(bytes) }
    #endif
}

/// InjectPaneConsole attaches one of this terminal's panes for a stream: zmx's attach of `daemon` under a console of its
/// own, its output carried to the server.
final class InjectPaneConsole: @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    #if os(Windows)
    private let console: InjectPseudoConsole

    init(endpoint: ControlZmxEndpoint, daemon: String, columns: Int, rows: Int, lead: ZmxLeadAttachment?,
         onOutput: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable () -> Void) throws {
        var environment = ProcessInfo.processInfo.environment
        for (name, value) in [("ZMX_SESSION", ""), ("ZMX_SESSION_PREFIX", ""), ("ZMX_NO_DETACH_KEY", "1"),
                              ("ZMX_DIR", endpoint.socketDirectory)] {
            environment[name] = value
        }
        // the lead is the viewer's alone: never one this pusher inherited from a pane of its own
        for name in [ZmxLeadAttachment.nonceVariable, ZmxLeadAttachment.claimVariable, ZmxLeadAttachment.reclaimVariable] {
            environment.removeValue(forKey: name)
        }
        environment.merge(lead?.environment ?? [:]) { $1 }
        environment.removeValue(forKey: "AGTERM_STATE_DIR")
        let host = ZmxSupport.hostDaemonName(daemon, opaque: true)
        let line = [endpoint.executable, "attach", host].map(WindowsCommandLine.quoted).joined(separator: " ")
        console = try InjectPseudoConsole(commandLine: line, environment: environment, columns: Int16(clamping: columns),
                                          rows: Int16(clamping: rows), onOutput: onOutput, onExit: { _ in onExit() })
    }

    func write(_ bytes: Data) { console.write(bytes) }
    func resize(columns: Int, rows: Int) { console.resize(columns: Int16(clamping: columns), rows: Int16(clamping: rows)) }
    func close() { console.close() }
    #else
    init(endpoint: ControlZmxEndpoint, daemon: String, columns: Int, rows: Int, lead: ZmxLeadAttachment?,
         onOutput: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable () -> Void) throws {
        throw Failure(description: "the prototype pushes from Windows only")
    }

    func write(_ bytes: Data) {}
    func resize(columns: Int, rows: Int) {}
    func close() {}
    #endif
}
