import Foundation
import AgtermWinKit
import agtermCore

/// RemoteCommandPool keeps warm shells on a server host, so a short control command is a line written to one rather than
/// a transport process of its own (#895): on Windows every `wsl.exe` start costs ~300 ms, a console host and a Defender
/// scan, and a server window runs one per action. A command takes a free shell; with none free it starts one for itself
/// and one more in the background for the next command, up to `limit` per host; a shell back from a command goes
/// to the pool again, unless the pool already keeps `spares` free ones, and then it is closed.
///
/// Only a command in the plain `… /bin/sh -c LINE` shape is pooled (a `wsl`, `docker exec` or `cmd` remote); ssh's
/// quoted command runs as a process of its own as before. A free shell is closed after `idle` seconds, and all of them end with the app.
final class RemoteCommandPool: @unchecked Sendable {
    static let shared = RemoteCommandPool()
    static let limit = 4
    /// spares is how many free shells a host keeps: a shell coming back to a pool that already has them is closed.
    static let spares = 3
    /// idle is how long a free shell waits for a command: past it the shell is closed, as one left behind by a closed
    /// window would keep its WSL distribution or container running.
    static let idle: Double = 60
    /// connectWait bounds starting a shell for a command that has no deadline of its own: the command itself then
    /// runs as long as it takes, as the process it replaces did.
    static let connectWait: Double = 20

    enum Outcome {
        /// ran is the command's result, from a pooled shell.
        case ran(status: Int32, stdout: String, stderr: String)
        /// unpooled means nothing was sent: the caller runs the command as a process of its own.
        case unpooled
    }

    private let lock = NSLock()
    private var free: [String: [PooledShell]] = [:]
    private var live: [String: Int] = [:]

    /// run sends `argv`'s line to a free shell of `host`; blocking, so callers run it off the main thread.
    func run(host: RemoteHost, argv: [String], deadline: Double? = nil) -> Outcome {
        // a running connect's commands end with it, which a pooled shell would outlive; its window's later ones are free
        guard host.attempt?.over ?? true, let (shell, line) = PooledCommand.split(argv) else { return .unpooled }
        // one deadline over taking a shell, starting one and the command itself; none, and the command waits as a
        // process would, while taking and starting a shell stay bounded below
        let until = deadline.map { Date().addingTimeInterval($0) }
        func left() -> Double { until?.timeIntervalSinceNow ?? .infinity }
        let key = shell.joined(separator: "\u{1F}")
        // a shell started while the host's server window can ask may ask the user what ssh asks (#588)
        let prepared = AskpassAccess.shared.prepared(shell, host: host.name)
        let shellLine = RemoteHost.commandLine(prepared.argv)
        var taken = take(key, within: left)
        if taken == nil {
            guard left() > 0, reserve(key) else { return .unpooled }
            taken = PooledShell.start(shellLine, name: host.name, environment: prepared.environment, wait: min(Self.connectWait, left()))
            if taken == nil { release(key); return .unpooled }
            // the next command finds one waiting
            if reserve(key) {
                Thread { [self] in
                    if let spare = PooledShell.start(shellLine, name: host.name, environment: prepared.environment) { give(key, spare) } else { release(key) }
                }.start()
            }
        }
        guard let pooled = taken else { return .unpooled }
        guard left() > 0 else { give(key, pooled); return .unpooled }
        switch pooled.run(line, deadline: left()) {
        case .unsent:
            pooled.stop(); release(key)
            return .unpooled
        case .lost(let reason):
            // the line went out, so it may have run: it is not sent again
            pooled.stop(); release(key)
            log(.warn, "remote pool: a shell on \(host.name) ended mid-command: \(reason)")
            return .ran(status: -1, stdout: "", stderr: "\(host.name): \(reason)")
        case .done(let status, let stdout, let stderr):
            give(key, pooled)
            return .ran(status: status, stdout: stdout, stderr: stderr)
        }
    }

    private func take(_ key: String, within left: () -> Double) -> PooledShell? {
        lock.lock(); defer { lock.unlock() }
        while var shells = free[key], !shells.isEmpty {
            let shell = shells.removeLast()
            free[key] = shells
            lock.unlock()
            // a shell that sat in the pool answers the shell itself before a command goes to it
            let answers = left() > 0 && shell.ping(seconds: min(3, left()))
            lock.lock()
            if answers { return shell }
            shell.stop()
            live[key, default: 1] -= 1
        }
        return nil
    }

    private func give(_ key: String, _ shell: PooledShell) {
        lock.lock()
        guard free[key, default: []].count < Self.spares else {
            live[key, default: 1] -= 1
            lock.unlock()
            shell.stop()
            return
        }
        shell.freeSince = DispatchTime.now()
        free[key, default: []].append(shell)
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.idle + 1) { [self] in retire(key) }
    }

    /// retire closes `key`'s shells that have been free for `idle` seconds.
    private func retire(_ key: String) {
        let limit = DispatchTime.now() - Self.idle
        lock.lock()
        let shells = free[key, default: []]
        let old = shells.filter { $0.freeSince <= limit }
        free[key] = shells.filter { $0.freeSince > limit }
        live[key, default: 0] -= old.count
        lock.unlock()
        old.forEach { $0.stop() }
    }

    /// reserve counts a shell about to start against the host's limit; false when the host has its limit.
    private func reserve(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard live[key, default: 0] < Self.limit else { return false }
        live[key, default: 0] += 1
        return true
    }

    private func release(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        live[key, default: 1] -= 1
    }
}

/// PooledShell is one warm `/bin/sh -s` on a server host. Each command is one line on its stdin; its stdout comes back
/// followed by a marker line with the exit status, then its stderr (kept in a file on the host) line by line, each
/// with a leading space, then an end marker.
final class PooledShell: @unchecked Sendable {
    enum Result {
        case unsent
        case lost(String)
        case done(status: Int32, stdout: String, stderr: String)
    }

    private let process: HiddenProcess
    /// freeSince is when the shell went into the pool; the pool's lock guards it.
    var freeSince = DispatchTime.now()
    private let lock = NSLock()
    private let arrived = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var ended = false

    private init(_ process: HiddenProcess) {
        self.process = process
        Thread { [self] in
            while true {
                let chunk = process.read()
                lock.lock()
                if chunk.isEmpty { ended = true } else { buffer.append(chunk) }
                lock.unlock()
                arrived.signal()
                if chunk.isEmpty { break }
            }
        }.start()
    }

    var alive: Bool {
        lock.lock(); defer { lock.unlock() }
        return !ended && process.isRunning
    }

    /// start opens the shell and waits for it to answer, so a host that cannot serve one is known before a command goes.
    static func start(_ commandLine: String, name: String, environment: [String: String]? = nil, wait: Double = 20) -> PooledShell? {
        guard let process = try? HiddenProcess(commandLine: commandLine, captureErrors: false, environment: environment, endsWithApp: true) else {
            return nil
        }
        let shell = PooledShell(process)
        let token = Self.token()
        // the stderr file lives as long as the shell
        shell.send("E=$(mktemp 2>/dev/null) || E=/tmp/agterm-pool-$$; trap 'rm -f \"$E\"' EXIT; echo \(token)")
        guard case .some = shell.wait(for: Data("\(token)\n".utf8), seconds: wait) else {
            log(.warn, "remote pool: no shell on \(name)")
            shell.stop()
            return nil
        }
        shell.consume(through: Data("\(token)\n".utf8))
        log("remote pool: a shell on \(name) is ready")
        return shell
    }

    /// ping is true when the shell answers its own `echo` within a few seconds.
    func ping(seconds: Double = 3) -> Bool {
        guard alive else { return false }
        let token = Self.token()
        send(PooledCommand.ping(token: token))
        let marker = Data("\(token)\n".utf8)
        guard wait(for: marker, seconds: seconds) != nil else { return false }
        consume(through: marker)
        return true
    }

    func run(_ line: String, deadline: Double) -> Result {
        guard alive else { return .unsent }
        let token = Self.token()
        send(PooledCommand.request(line, token: token))
        let end = Data("\n\(token).\n".utf8)
        guard wait(for: end, seconds: deadline) != nil else {
            // with no deadline only the shell's end stops the wait
            return .lost(alive && deadline.isFinite ? "no answer within \(Int(deadline)) s" : "the shell ended")
        }
        lock.lock()
        let reply = buffer
        lock.unlock()
        consume(through: end)
        guard let done = PooledCommand.parse(reply, token: token) else { return .lost("an unreadable reply") }
        return .done(status: done.status, stdout: done.stdout, stderr: done.stderr)
    }

    func stop() {
        process.closeInput()
        if process.isRunning { process.terminate() }
    }

    private func send(_ line: String) {
        process.write(Data((line + "\n").utf8))
    }

    /// wait returns once `marker` is in what arrived, or nil past `seconds` or when the shell ends.
    private func wait(for marker: Data, seconds: Double) -> Data? {
        let until: DispatchTime = seconds.isFinite ? .now() + seconds : .distantFuture
        while true {
            lock.lock()
            let found = buffer.range(of: marker) != nil, gone = ended
            lock.unlock()
            if found { return marker }
            if gone || arrived.wait(timeout: until) == .timedOut {
                lock.lock(); defer { lock.unlock() }
                return buffer.range(of: marker) != nil ? marker : nil
            }
        }
    }

    private func consume(through marker: Data) {
        lock.lock(); defer { lock.unlock() }
        if let range = buffer.range(of: marker) { buffer.removeSubrange(buffer.startIndex..<range.upperBound) }
    }

    private static func token() -> String { "agterm-pool-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
}
