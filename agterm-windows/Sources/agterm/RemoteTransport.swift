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
        if pause?.paused == true {
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose(RemotePresentationConnection.agentRefusedReason) } }
            return link
        }
        let pause = pause
        let closed: @MainActor (String) -> Void = { reason in
            if reason == RemotePresentationConnection.agentRefusedReason { pause?.hold() }
            onClose(reason)
        }
        do {
            try link.start(host.start(argv, captureErrors: true), onLine: onLine, onClose: closed)
        } catch {
            let reason = "\(argv.first ?? "the remote command") did not start: \(error)"
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose(reason) } }
        }
        return link
    }

    /// runner answers RemoteCatalogClient's short commands off the main thread.
    var runner: RemoteCatalogClient.Runner {
        let host = host, pause = pause
        return { argv in
            // an ssh command is a login of its own on Windows, with no master to share; wsl and docker ones share warm shells
            if pause?.paused == true { return (-1, "") }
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
@MainActor
final class LoginPause {
    private(set) var paused = false
    var onChange: () -> Void = {}

    func hold() {
        guard !paused else { return }
        paused = true
        log(.warn, "remote logins paused: the SSH agent refused one")
        onChange()
    }

    func resume() {
        guard paused else { return }
        paused = false
        onChange()
    }
}

final class RemoteLink: RemotePresentationLink {
    private var process: HiddenProcess?
    private var errors: ErrorTail?

    /// ErrorTail keeps the last bytes the child wrote to stderr; draining it keeps a chatty child from blocking on a full pipe.
    private final class ErrorTail: @unchecked Sendable {
        static let limit = 4096
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        /// stopped is set by `stop`, whose termination is no failure to log
        var stopped = false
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
        let errors = ErrorTail()
        self.errors = errors
        Thread {
            while true {
                let chunk = process.readErrors()
                if chunk.isEmpty { break }
                errors.data.append(chunk)
                if errors.data.count > ErrorTail.limit { errors.data = errors.data.suffix(ErrorTail.limit) }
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
        process?.write(line)
    }

    func stop() {
        errors?.stopped = true
        process?.closeInput()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}
