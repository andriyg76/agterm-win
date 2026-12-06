import Foundation
import AgtermWinKit
import agtermCore

/// WSLServerInspection is the outcome of probing a remote before the catalog connects.
struct WSLServerInspection: Equatable {
    var health: WSLServerHealth
    /// detail carries probe stderr or install context for logs and notices.
    var detail: String
}

/// An agterm-server on a `remote.properties` remote, such as a WSL distribution. Every command is agtermCore's own argv
/// for the name, its defined command first, run here as one Windows command line.
struct RemoteHost {
    let name: String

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
    func inspect() -> WSLServerInspection {
        let ping = runLine(":")
        guard ping.status == 0 else {
            let detail = ping.stderr.isEmpty ? "exit \(ping.status)" : ping.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return WSLServerInspection(health: .distributionUnreachable(detail), detail: detail)
        }
        let answer = runLine(RemoteHostState.posixScript)
        let facts = RemoteHostState.facts(output: Data(answer.stdout.utf8), target: .linux(architecture: ""), definedRemote: true)
        return WSLServerInspection(health: WSLServerHealth(facts: facts, label: name), detail: "\(facts)")
    }

    /// userManager probes the distribution's systemd user manager: answering on its bus, running without one, or not up.
    /// The probe's own codes are 0, 4 and 3; anything else is wsl.exe failing to run the distribution (-1 when it is not
    /// registered, 1 when WSL itself is missing).
    func userManager() -> UserManagerState {
        // where systemd is not pid 1 (a container) there is no manager to wait for: the start runs the server detached
        let probe = runLine("[ \"$(cat /proc/1/comm 2>/dev/null)\" = systemd ] || exit 0; "
            + "systemctl --user show-environment >/dev/null 2>&1 && exit 0; pgrep -u \"$(id -u)\" -x systemd >/dev/null && exit 4; exit 3")
        switch probe.status {
        case 0: return .ready
        case 4: return .busHidden
        case 3: return .notRunning
        default: return .unreachable
        }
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
        Self.commandLine(try RemoteSession.attachCommand(host: name, endpoint: endpoint, daemon: daemon, lead: lead))
    }

    static func commandLine(_ argv: [String]) -> String { argv.map(WindowsCommandLine.quoted).joined(separator: " ") }

    /// start runs `argv`, with `input` on its stdin when given.
    func start(_ argv: [String], input: URL? = nil, captureErrors: Bool) throws -> HiddenProcess {
        try HiddenProcess(commandLine: Self.commandLine(argv), input: input, captureErrors: captureErrors)
    }

    /// runLine runs one shell line through the remote's command without throwing; probe steps use this so every failure
    /// carries stderr.
    func runLine(_ line: String) -> (status: Int32, stdout: String, stderr: String) {
        guard let prefix = RemoteCommands.current.command(for: name) else {
            return (-1, "", "\(name) is not defined in \(RemoteCommands.fileName)")
        }
        return (try? run(prefix + ["/bin/sh", "-c", line])) ?? (status: -1, stdout: "", stderr: "\(prefix[0]) did not start")
    }

    /// run runs `argv` to completion, with `input` on its stdin, and returns what it printed.
    func run(_ argv: [String], input: URL? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = try start(argv, input: input, captureErrors: true)
        process.closeInput()
        let data = process.readToEnd()
        let stderr = process.readErrorsToEnd()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self), RemoteCommands.outputText(stderr))
    }
}
