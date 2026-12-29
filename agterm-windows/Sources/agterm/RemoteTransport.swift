import AgtermWinKit
import Foundation
import agtermCore

/// The catalog stream and short commands of a remote window. agtermCore hands over each invocation whole, the remote's
/// own command first, and this runs it as a hidden Windows process.
@MainActor
final class RemoteTransport: RemotePresentationTransport {
    let host: RemoteHost
    /// pause is the window's hold on new logins, which every command of this transport honours; nil for a stream of its own.
    let pause: LoginPause?

    init(host: RemoteHost, pause: LoginPause? = nil) {
        self.host = host
        self.pause = pause
    }

    func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
              onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
        let link = RemoteLink()
        guard let pause else {
            launch(link, argv, login: nil, onLine: onLine, onClose: onClose)
            return link
        }
        Task { @MainActor in
            guard let login = await pause.take() else { return onClose(RemotePresentationConnection.agentRefusedReason) }
            if link.stopped { return login.done() }
            launch(link, argv, login: login, onLine: onLine, onClose: onClose)
        }
        return link
    }

    /// launch starts `argv` on `link`; the stream's login is through at its first line or its close.
    private func launch(_ link: RemoteLink, _ argv: [String], login: LoginPause.Login?, onLine: @escaping @MainActor (Data) -> Void,
                        onClose: @escaping @MainActor (String) -> Void) {
        let pause = pause
        let line: @MainActor (Data) -> Void = { data in
            login?.done()
            onLine(data)
        }
        let closed: @MainActor (String) -> Void = { reason in
            login?.done()
            if reason == RemotePresentationConnection.agentRefusedReason { pause?.hold() }
            onClose(reason)
        }
        do {
            try link.start(host.start(argv, captureErrors: true), onLine: line, onClose: closed)
        } catch {
            login?.done()
            let reason = "\(argv.first ?? "the remote command") did not start: \(error)"
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose(reason) } }
        }
    }

    /// runner answers RemoteCatalogClient's short commands off the main thread.
    var runner: RemoteCatalogClient.Runner {
        let host = host, pause = pause
        return { argv in
            // an ssh command is a login of its own on Windows, with no master to share, so it takes its turn; wsl and docker
            // ones share warm shells and have none to wait for
            var login: LoginPause.Login?
            if let pause {
                guard let taken = await pause.take() else { return (-1, "") }
                login = taken
            }
            defer { login?.done() }
            let result: (status: Int32, stdout: String, stderr: String) = await withCheckedContinuation { continuation in
                Thread {
                    let result = (try? host.run(argv)) ?? (status: -1, stdout: "", stderr: "")
                    if result.status != 0 {
                        log(.warn, "remote command \(argv.first ?? "") on \(host.name) exited \(result.status): \(RemoteLink.lastLines(result.stderr))")
                    }
                    continuation.resume(returning: result)
                }.start()
            }
            if RemoteLink.refusedByAgent(status: result.status, stderr: result.stderr) { pause?.hold() }
            return (result.status, result.stdout)
        }
    }
}

/// LoginPause holds a server window's new ssh logins after the SSH agent refused one (umputun/agterm#1257), the part a
/// Mac's `SshConnectionPool` pause plays: a confirming agent (1Password, Windows' ssh-agent with confirm keys, Pageant)
/// would otherwise prompt again on every catalog retry and stream launch. Links already up keep working.
///
/// It also lets one login through at a time (umputun/agterm#1299): a confirming agent cancels its prompt on a second
/// signing request and refuses the login. A login waits for the one before it, then checks the hold, so a refusal stops
/// the rest before they reach the agent. Windows OpenSSH has no ControlMaster to share, so every command and stream of
/// the window logs in (#864).
@MainActor
final class LoginPause {
    private(set) var paused = false
    var onChange: () -> Void = {}
    /// logsIn is whether the remote's commands log in at all; a distribution's or a container's do not and wait for no turn.
    private let logsIn: () -> Bool
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    /// turnLimit bounds a login that never reports through, so it cannot hold the rest for good. An SSH server drops a client
    /// that has not logged in within two minutes (sshd's LoginGraceTime), so by then no agent is still asking for it.
    static let turnLimit: Duration = .seconds(120)

    init(logsIn: @escaping () -> Bool = { true }) {
        self.logsIn = logsIn
    }

    /// Login is one login's turn; done passes it on, once. One with no owner is no login and holds nobody.
    @MainActor
    final class Login {
        private weak var owner: LoginPause?
        init(_ owner: LoginPause?) { self.owner = owner }
        func done() {
            guard let owner else { return }
            self.owner = nil
            owner.pass()
        }
    }

    /// take waits for this login's turn: nil while the hold is on.
    func take() async -> Login? {
        guard logsIn() else { return paused ? nil : Login(nil) }
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        if paused {
            pass()
            return nil
        }
        let login = Login(self)
        Task { @MainActor in
            try? await Task.sleep(for: Self.turnLimit)
            login.done()
        }
        return login
    }

    /// restarts are the window's restarts waiting for their reply, whose panes attach without a turn (`RestartLogins`).
    var restarts = RestartLogins()

    /// takeOnceAllowed is take for a pane, which has nobody to retry it: while the hold is on it waits for the user's Retry.
    /// A pane being restarted (`pane`, read when the attach starts) takes no turn, and a hold still stops it.
    func takeOnceAllowed(_ pane: RestartLogins.Pane? = nil) async -> Login {
        while true {
            if let pane, restarts.skipsTurn(pane, paused: paused) { return Login(nil) }
            if let login = await take() { return login }
            if paused { await withCheckedContinuation { held.append($0) } }
        }
    }

    private func pass() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    /// cancelled is the hold's reason when the user cancelled an ssh question or refused a host key (#588), nil for the
    /// SSH agent's refusal; the notice and a held pane's cover name it.
    private(set) var cancelled: String?

    func hold(cancelled reason: String? = nil) {
        guard !paused else { return }
        paused = true
        cancelled = reason
        log(.warn, "remote logins paused: " + (reason ?? "the SSH agent refused one"))
        onChange()
    }

    func resume() {
        guard paused else { return }
        paused = false
        cancelled = nil
        let panes = held
        held = []
        for pane in panes { pane.resume() }
        onChange()
    }
}

final class RemoteLink: RemotePresentationLink {
    private var process: HiddenProcess?
    /// stopped is a link stopped before its login's turn came, which then never starts.
    private(set) var stopped = false
    /// early holds what was sent before the process started, as a link may wait for its login's turn.
    private var early: [Data] = []
    private var errors: ErrorTail?

    /// ErrorTail keeps the last bytes the child wrote to stderr; draining it keeps a chatty child from blocking on a full pipe.
    private final class ErrorTail: @unchecked Sendable {
        static let limit = 4096
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        /// stopped is set by `stop`, whose termination is no failure to log
        var stopped = false
        /// login guards `sawOutput` and `watching`, which the stdout, stderr and grace threads share with the end decision
        let login = NSLock()
        /// sawOutput is set by the first frame of ours on stdout: the login completed, so `SshLoginEnd` no longer ends it
        var sawOutput = false
        /// watching are the ssh.exe pids a grace check already waits on
        var watching: Set<UInt32> = []
    }

    /// lastLines is a failed command's stderr for one log line: its last few lines, joined.
    /// refusedByAgent reads a finished command's exit status and stderr as agtermCore reads a Mac's ssh.
    nonisolated static func refusedByAgent(status: Int32, stderr: String) -> Bool {
        RemotePresentationConnection.refusedByAgent(exitStatus: status, stderr: stderr.split(whereSeparator: \.isNewline).map(String.init))
    }

    nonisolated static func lastLines(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? "(no stderr)" : lines.suffix(5).joined(separator: " | ")
    }

    func start(_ process: HiddenProcess, onLine: @escaping @MainActor (Data) -> Void,
               onClose: @escaping @MainActor (String) -> Void) {
        self.process = process
        for line in early { process.write(line) }
        early = []
        let errors = ErrorTail()
        self.errors = errors
        Thread {
            var lines = SshLoginEnd.Lines()
            while true {
                let chunk = process.readErrors()
                if chunk.isEmpty { break }
                errors.data.append(chunk)
                if errors.data.count > ErrorTail.limit { errors.data = errors.data.suffix(ErrorTail.limit) }
                // an ssh on an anonymous-pipe stderr may not exit after its fatal line (#588): the ssh.exe running as the
                // line comes is ended a grace later if it still runs, never one a wrapper started since to retry
                errors.login.lock()
                let fatal = SshLoginEnd.ends(lines: lines.take(RemoteCommands.outputText(chunk)), sawOutput: errors.sawOutput)
                errors.login.unlock()
                guard fatal else { continue }
                let root = UInt32(bitPattern: process.processID)
                errors.login.lock()
                let sshes = SshLoginEnd.failed(in: SshLoginEnd.tree(of: root, in: ForegroundCommand.snapshot())).subtracting(errors.watching)
                errors.watching.formUnion(sshes)
                errors.login.unlock()
                guard !sshes.isEmpty else { continue }
                let held = HiddenProcess.Held(sshes)
                DispatchQueue.global().asyncAfter(deadline: .now() + SshLoginEnd.grace) {
                    errors.login.lock()
                    defer { errors.login.unlock() }
                    errors.watching.subtract(sshes)
                    guard process.isRunning, !errors.sawOutput, !errors.stopped else { return }
                    let hung = SshLoginEnd.hung(held.running, in: ForegroundCommand.snapshot())
                    guard !hung.isEmpty else { return }
                    log(.warn, "remote stream: ssh wrote a fatal line before the login completed and did not exit; ending it")
                    held.end(hung)
                }
            }
            errors.done.signal()
        }.start()
        Thread {
            var buffer = Data()
            while true {
                let chunk = process.read()
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    let copy = Data(line.last == 0x0D ? line.dropLast() : line)
                    // our own frame, not a banner, is what shows the login completed
                    if SshLoginEnd.isProtocol(copy) {
                        errors.login.lock()
                        errors.sawOutput = true
                        errors.login.unlock()
                    }
                    DispatchQueue.main.async { MainActor.assumeIsolated { onLine(copy) } }
                }
            }
            process.waitUntilExit()
            let exited = "the remote command exited \(process.terminationStatus)"
            var refused = false
            if process.terminationStatus != 0, !errors.stopped {
                // a grandchild still holding stderr open must not hold the close
                let drained = errors.done.wait(timeout: .now() + 2) == .success
                let text = drained ? RemoteCommands.outputText(errors.data) : ""
                log(.warn, "remote stream: \(exited): \(drained ? Self.lastLines(text) : "(stderr still open)")")
                refused = Self.refusedByAgent(status: process.terminationStatus, stderr: text)
            }
            let reason = refused ? RemotePresentationConnection.agentRefusedReason : exited
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose(reason) } }
        }.start()
    }

    /// send writes `line` as given: agtermCore's codecs end every frame with its newline.
    func send(_ line: Data) {
        if let process { process.write(line) } else if !stopped { early.append(line) }
    }

    func stop() {
        stopped = true
        early = []
        errors?.login.lock()
        errors?.stopped = true
        errors?.login.unlock()
        process?.closeInput()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}
