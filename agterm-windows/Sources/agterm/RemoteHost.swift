import Foundation
import AgtermWinKit
import agtermCore

/// WSLServerInspection is the outcome of probing a remote before the catalog connects.
struct WSLServerInspection: Equatable {
    var health: WSLServerHealth
    /// detail carries probe stderr or install context for logs and notices.
    var detail: String
}

/// An agterm-server on a `remotes.conf` remote, such as a WSL distribution. Every command is agtermCore's own argv
/// for the name, its defined command first, run here as one Windows command line.
struct RemoteHost {
    let name: String
    /// attempt is the connection attempt this host's commands belong to; ending it ends them.
    var attempt: ConnectAttempt?

    enum Failure: Error, CustomStringConvertible {
        case command(String, Int32, String)
        case reply(String)

        var description: String {
            switch self {
            case .command(let what, let code, let stderr): "\(what) exited \(code): \(stderr)"
            case .reply(let message): message
            }
        }
    }

    /// inspect asks the remote what serves it: `version` first, as upstream's catalog client does, then for a POSIX host
    /// what runs and what is installed there (`RemoteHostState`). The Mac has no second step, since a Mac user installs and
    /// starts the server once and agterm-win does it on demand on a POSIX host.
    /// `afterContainer` runs once a docker record's container is up, which can take an image pull; the probe's deadline
    /// starts there.
    func inspect(afterContainer: () -> Void = {}) -> WSLServerInspection {
        if let refusal = ensureContainer() { return WSLServerInspection(health: .cannotServe(refusal), detail: refusal) }
        afterContainer()
        if let served = askVersion() { return served }
        let ping = runLine(":")
        guard ping.status == 0 else {
            if let reason = SshLoginEnd.reason(ping.stderr) {
                return WSLServerInspection(health: .cannotServe(reason), detail: ping.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let detail = (ping.stderr.isEmpty ? "exit \(ping.status)" : ping.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
                + "; a Windows host needs agterm-win or agterm-server running there and agterm-sh.exe as sshd's DefaultShell"
            return WSLServerInspection(health: .distributionUnreachable(detail), detail: detail)
        }
        let answer = runLine(RemoteHostState.posixScript)
        guard RemoteHostState.answered(Data(answer.stdout.utf8)) else { return unanswered(answer.stderr) }
        let facts = RemoteHostState.facts(output: Data(answer.stdout.utf8))
        return WSLServerInspection(health: WSLServerHealth(facts: facts, label: name), detail: "\(facts)")
    }

    /// askVersion is `.answered` for a host listing launch profiles, which only a Windows host does; nil for any other
    /// answer, or none, which the POSIX facts then read.
    private func askVersion() -> WSLServerInspection? {
        guard let argv = try? RemoteSession.controlCommand(host: name, arguments: ["version"]), let reply = try? run(argv),
              reply.status == 0, let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(reply.stdout.utf8)),
              response.ok, response.result?.profiles != nil else { return nil }
        return WSLServerInspection(health: .answered, detail: "answered version with launch profiles")
    }

    /// ensureContainer creates or starts a docker record's container from its `create` before anything runs in it, or
    /// with `recreate` replaces it; nil once it runs or the remote has no `create`, else why not.
    func ensureContainer(recreate: Bool = false) -> String? {
        do {
            let outcome = try RemoteCommands.current.ensureContainer(name, recreate: recreate) { argv in
                let result = try run(argv)
                return (result.status == 0, Data((result.stdout + result.stderr).utf8))
            }
            if let outcome { log("remote \(name): container \(outcome)") }
            return nil
        } catch {
            log(.warn, "remote \(name): container: \(error)")
            return "\(error)"
        }
    }

    /// unanswered refuses an attach whose facts read failed: installing then could replace a server of another version
    /// without the version question (#498).
    private func unanswered(_ stderr: String) -> WSLServerInspection {
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = "could not read what runs on \(name)" + (detail.isEmpty ? "" : ": \(detail)")
        return WSLServerInspection(health: .cannotServe(reason), detail: reason)
    }

    /// userManager probes the distribution's systemd user manager: answering on its bus, running without one, or not up.
    /// The probe's own codes are 0, 4 and 3; anything else is wsl.exe failing to run the distribution (-1 when it is not
    /// registered, 1 when WSL itself is missing).
    func userManager() -> UserManagerState {
        return UserManagerState(probeExit: runLine(UserManagerState.probeLine).status)
    }

    /// healUserManager asks the installed agterm-server to get the sockets a mount over the runtime dir hides back.
    func healUserManager() -> UserManagerState {
        WSLServerEnsure.healedState(exitCode: runLine("\"$HOME/.local/bin/agterm-server\" heal-user-manager >/dev/null 2>&1").status)
    }

    /// startService starts the installed server through its installer's `--start`: the systemd user unit, or a detached
    /// process where systemd is not pid 1. The installer waits until the server answers.
    func startService() -> (ok: Bool, message: String) {
        let start = runLine(ServerInstall.posixStartLine + " 2>&1")
        guard start.status == 0 else {
            let text = start.stdout.isEmpty ? start.stderr : start.stdout
            return (false, text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (true, "")
    }

    func tree() throws -> ControlRemoteTree {
        let result = try run(RemoteSession.treeCommand(host: name))
        guard result.status == 0 else { throw Failure.command("zmx tree", result.status, result.stderr) }
        let response = try JSONDecoder().decode(ControlResponse.self, from: Data(result.stdout.utf8))
        guard response.ok, let tree = response.result?.remote else {
            throw Failure.reply("zmx tree refused: \(response.error ?? "no remote tree in the reply")")
        }
        return tree
    }

    /// attachCommandLine is the Windows command line that attaches a ConPTY to `daemon` for the pane's lifetime; the
    /// remote's command runs in that ConPTY, which is the pty the attach needs.
    func attachCommandLine(endpoint: ControlZmxEndpoint, daemon: String, lead: ZmxLeadAttachment? = nil) throws -> String {
        let daemon = Self.testAttachesGone.take(daemon) ? ZmxSupport.daemonName(for: UUID()) : daemon
        // the pane's environment carries the askpass variables while the window can ask (NativeShell.sessionEnvironment)
        return Self.commandLine(AskpassAccess.shared.prepared(try RemoteSession.attachCommand(host: name, endpoint: endpoint, daemon: daemon,
                                                                                               lead: lead), host: name, inherited: [:]).argv)
    }

    /// testAttachesGone is `TestHook.attachesGone`: the first attach of each of the first n daemons finds none, which
    /// reaches `AttachGoneRetry`; their retries find them.
    private static let testAttachesGone = TestFirstAttaches(
        TestHooks.enabled(.attachesGone) ? ProcessInfo.processInfo.environment["AGTERM_WIN_TEST_ATTACHES_GONE"] : nil)

    static func commandLine(_ argv: [String]) -> String { argv.map(WindowsCommandLine.quoted).joined(separator: " ") }

    /// start runs `argv`, with `input` on its stdin when given.
    func start(_ argv: [String], input: URL? = nil, captureErrors: Bool) throws -> HiddenProcess {
        // with a server window open for this host, agtermCore's ssh may ask the user (#588)
        let prepared = AskpassAccess.shared.prepared(argv, host: name)
        let line = Self.commandLine(prepared.argv)
        let process = try HiddenProcess(commandLine: line, input: input, captureErrors: captureErrors, environment: prepared.environment,
                                        endsWithApp: true)
        if let attempt, !attempt.add(process, command: line) { process.terminate() }
        return process
    }

    /// runLine runs one shell line through the remote's command without throwing; probe steps use this so every failure
    /// carries stderr.
    func runLine(_ line: String) -> (status: Int32, stdout: String, stderr: String) {
        guard let argv = RemoteCommands.current.invocation(for: name, ["/bin/sh", "-c", line]) else {
            return (-1, "", "\(name) is not defined in \(RemoteCommands.fileName)")
        }
        return (try? run(argv)) ?? (status: -1, stdout: "", stderr: "\(argv[0]) did not start")
    }

    /// run runs `argv` to completion, with `input` on its stdin, and returns what it printed. Past `deadline` seconds the
    /// process is terminated and the run fails, as upstream's `remoteRunner.run(_:deadline:)` does.
    /// A short command with nothing on its stdin goes to a warm shell of the host's pool when its shape allows one (#895).
    func run(_ argv: [String], input: URL? = nil, deadline: Double? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
        let started = Date()
        if input == nil, case .ran(let status, let stdout, let stderr) = RemoteCommandPool.shared.run(host: self, argv: argv, deadline: deadline) {
            return (status, stdout, stderr)
        }
        // what the pool spent before it gave the command back counts against the deadline
        let deadline = deadline.map { $0 + started.timeIntervalSinceNow }
        if let deadline, deadline <= 0 { return (-1, "", "\(name) did not answer within the command's deadline") }
        let process = try start(argv, input: input, captureErrors: true)
        defer { attempt?.remove(process) }
        process.closeInput()
        guard let deadline else {
            let data = process.readToEnd()
            let stderr = process.readErrorsToEnd()
            process.waitUntilExit()
            if let ended = attempt?.reason {
                attempt?.note(RemoteCommands.outputText(stderr))
                return (-1, "", ended)
            }
            return (process.terminationStatus, String(decoding: data, as: UTF8.self), RemoteCommands.outputText(stderr))
        }
        let output = Captured()
        let readers = DispatchGroup()
        DispatchQueue.global().async(group: readers) { output.stdout = process.readToEnd() }
        DispatchQueue.global().async(group: readers) { output.stderr = process.readErrorsToEnd() }
        let finished = process.waitUntilExit(timeout: deadline)
        if !finished { process.terminate() }
        // a grandchild that inherited a pipe keeps it open past the termination; the run returns anyway
        _ = readers.wait(timeout: .now() + 2)
        let stderr = RemoteCommands.outputText(output.stderr)
        if let ended = attempt?.reason {
            attempt?.note(stderr)
            return (-1, "", ended)
        }
        guard finished else { return (-1, "", "\(name) did not answer within \(Int(deadline)) s" + (stderr.isEmpty ? "" : ": \(stderr)")) }
        return (process.terminationStatus, String(decoding: output.stdout, as: UTF8.self), stderr)
    }

    private final class Captured: @unchecked Sendable {
        var stdout = Data()
        var stderr = Data()
    }
}

/// ConnectAttempt is one server window's connect: the remote commands it runs, so Stop, the probe's deadline, Retry or the
/// window closing ends them, and `reason` says which.
final class ConnectAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var running: [(process: HiddenProcess, command: String)] = []
    private var ended: String?
    private var stalled: String?
    private var output = ""
    private var settled = false
    /// began is the performance counters' tick at the connect's start (#892), 0 while they are off.
    private let began = PerfCounters.now()

    var reason: String? { lock.withLock { ended } }

    /// over is true once the connect finished without being ended: a command of the window it opened then no longer
    /// belongs to it, and may run on a shell of the host's pool (#895).
    var over: Bool { lock.withLock { settled && ended == nil } }

    /// settle marks the connect finished; Stop, the probe's deadline and Retry no longer reach its window's commands.
    func settle() {
        let first = lock.withLock {
            defer { settled = true }
            return !settled && ended == nil
        }
        if first { PerfCounters.record(.connect, since: began) }
    }

    /// details are what the ended attempt was running and the last lines it printed on stderr, for the notice, the log
    /// and `window list`'s reason.
    var details: String {
        lock.withLock {
            // a probe's command line carries its whole script
            (stalled.map { "; running " + ($0.count > 160 ? String($0.prefix(160)) + "…" : $0) } ?? "") + "; stderr: " + RemoteLink.lastLines(output)
        }
    }

    /// add tracks `process`; false once the attempt ended, so the caller ends it too.
    func add(_ process: HiddenProcess, command: String) -> Bool {
        lock.withLock {
            guard ended == nil else { return false }
            running.append((process, command))
            return true
        }
    }

    func remove(_ process: HiddenProcess) {
        lock.withLock { running.removeAll { $0.process === process } }
    }

    /// note keeps the stderr of a command the end terminated.
    func note(_ stderr: String) {
        guard !stderr.isEmpty else { return }
        lock.withLock { output = stderr }
    }

    func end(_ reason: String) {
        let stopping: [HiddenProcess] = lock.withLock {
            guard ended == nil else { return [] }
            ended = reason
            stalled = running.last?.command
            return running.map(\.process)
        }
        stopping.forEach { $0.terminate() }
    }
}

private final class TestFirstAttaches: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private var seen: Set<String> = []
    init(_ value: String?) { left = value.flatMap(Int.init) ?? 0 }
    func take(_ daemon: String) -> Bool {
        lock.withLock {
            guard left > 0, seen.insert(daemon).inserted else { return false }
            left -= 1
            return true
        }
    }
}
