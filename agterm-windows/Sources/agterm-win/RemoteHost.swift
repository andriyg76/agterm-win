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

    /// inspect asks the remote what runs and what is installed there (`RemoteHostState`): its terminal or agterm-server
    /// answering, and which server is installed. The Mac has no such step, since a Mac user installs and starts the server
    /// once and agterm-win does it on demand.
    /// `afterContainer` runs once a docker record's container is up, which can take an image pull; the probe's deadline
    /// starts there.
    func inspect(afterContainer: () -> Void = {}) -> WSLServerInspection {
        if let refusal = ensureContainer() { return WSLServerInspection(health: .cannotServe(refusal), detail: refusal) }
        afterContainer()
        let ping = runLine(":")
        guard ping.status == 0 else {
            if let windows = inspectWindows() { return windows }
            let detail = ping.stderr.isEmpty ? "exit \(ping.status)" : ping.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return WSLServerInspection(health: .distributionUnreachable(detail), detail: detail)
        }
        RemoteWindowsHosts.current.set(nil, for: name)
        let answer = runLine(RemoteHostState.posixScript)
        guard RemoteHostState.answered(Data(answer.stdout.utf8)) else { return unanswered(answer.stderr) }
        let facts = RemoteHostState.facts(output: Data(answer.stdout.utf8), target: .linux(architecture: ""), definedRemote: true)
        return WSLServerInspection(health: WSLServerHealth(facts: facts, label: name), detail: "\(facts)")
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
            log("remote \(name): container: \(error)")
            return "\(error)"
        }
    }

    /// inspectWindows probes a remote that runs no `/bin/sh`: on Windows it registers the cmd transport for the name, whose
    /// lines then reach the host's agterm-server, and reads only the server's facts, the host's terminal being this
    /// agterm-win. nil when the remote is not Windows either.
    private func inspectWindows() -> WSLServerInspection? {
        let connection = TerminfoInstall.Connection(destination: name)
        guard let platform = try? RemoteHostProbe.run(connection, capture: capture),
              case .windows(let architecture)? = RemoteHostProbe.server(for: platform, host: name).target else { return nil }
        RemoteWindowsHosts.current.set(.init(shell: platform.shell, target: .server), for: name)
        let target = ServerInstall.Target.windows(architecture: architecture)
        let answer = (try? RemoteHostState.factsCommand(connection, target: target, shell: platform.shell)).flatMap { try? run($0) }
        guard let answer, RemoteHostState.answered(Data(answer.stdout.utf8)) else { return unanswered(answer?.stderr ?? "") }
        let facts = RemoteHostState.facts(output: Data(answer.stdout.utf8), target: target, definedRemote: true, serverOnly: true)
        return WSLServerInspection(health: WSLServerHealth(facts: facts, label: name), detail: "\(platform.system) \(facts)")
    }

    /// unanswered refuses an attach whose facts read failed: installing then could replace a server of another version
    /// without the version question (#498).
    private func unanswered(_ stderr: String) -> WSLServerInspection {
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = "could not read what runs on \(name)" + (detail.isEmpty ? "" : ": \(detail)")
        return WSLServerInspection(health: .cannotServe(reason), detail: reason)
    }

    private func capture(_ argv: [String]) throws -> (succeeded: Bool, output: Data) {
        let result = try run(argv)
        return (result.status == 0, Data(result.stdout.utf8))
    }

    /// windows is the cmd transport `inspect` registered for this remote, nil for a POSIX one.
    var windows: RemoteWindowsHosts.Reach? { RemoteWindowsHosts.current.reach(for: name) }

    /// userManager probes the distribution's systemd user manager: answering on its bus, running without one, or not up.
    /// The probe's own codes are 0, 4 and 3; anything else is wsl.exe failing to run the distribution (-1 when it is not
    /// registered, 1 when WSL itself is missing).
    func userManager() -> UserManagerState {
        if windows != nil { return .ready }
        return UserManagerState(probeExit: runLine(UserManagerState.probeLine).status)
    }

    /// healUserManager asks the installed agterm-server to get the sockets a mount over the runtime dir hides back.
    func healUserManager() -> UserManagerState {
        WSLServerEnsure.healedState(exitCode: runLine("\"$HOME/.local/bin/agterm-server\" heal-user-manager >/dev/null 2>&1").status)
    }

    /// startService starts the installed server through its installer's `--start`: the systemd user unit, or a detached
    /// process where systemd is not pid 1. The installer waits until the server answers.
    func startService() -> (ok: Bool, message: String) {
        let start: (status: Int32, stdout: String, stderr: String)
        if let windows {
            let command = try? ServerInstall.startCommand(TerminfoInstall.Connection(destination: name),
                                                          target: .windows(architecture: ""), shell: windows.shell)
            start = command.flatMap { try? run($0) } ?? (status: -1, stdout: "", stderr: "could not start agterm-server-win")
        } else {
            start = runLine(ServerInstall.posixStartLine + " 2>&1")
        }
        guard start.status == 0 else {
            let text = start.stdout.isEmpty ? start.stderr : start.stdout
            return (false, text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (true, "")
    }

    func tree() throws -> ControlRemoteTree {
        var result = try run(RemoteSession.treeCommand(host: name))
        // a remote no server window has inspected yet is reached as a POSIX one, which a Windows host fails
        if result.status != 0, windows == nil, inspectWindows() != nil { result = try run(RemoteSession.treeCommand(host: name)) }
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
        Self.commandLine(try RemoteSession.attachCommand(host: name, endpoint: endpoint, daemon: daemon, lead: lead))
    }

    static func commandLine(_ argv: [String]) -> String { argv.map(WindowsCommandLine.quoted).joined(separator: " ") }

    /// start runs `argv`, with `input` on its stdin when given.
    func start(_ argv: [String], input: URL? = nil, captureErrors: Bool) throws -> HiddenProcess {
        let line = Self.commandLine(argv)
        let process = try HiddenProcess(commandLine: line, input: input, captureErrors: captureErrors, endsWithApp: true)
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
    func run(_ argv: [String], input: URL? = nil, deadline: Double? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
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

    var reason: String? { lock.withLock { ended } }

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
