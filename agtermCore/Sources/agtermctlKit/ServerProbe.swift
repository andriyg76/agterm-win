import Foundation
import agtermCore

/// ServerProbe is `server install`'s first step on every platform: `RemoteHostProbe` through the caller's own spawn,
/// with each refusal worded as the command's error.
enum ServerProbe {
    /// target is the release asset a host takes and the shell its install lines run in, or the reason it takes none.
    static func target(_ connection: TerminfoInstall.Connection, capture: RemoteHostProbe.Capture) throws
        -> (target: ServerInstall.Target, shell: RemoteHostProbe.Shell) {
        let platform = try self.platform(connection, capture: capture)
        let server = RemoteHostProbe.server(for: platform, host: connection.destination)
        guard let target = server.target else {
            if case .unavailable(let reason) = server { throw SocketClientError(reason) }
            throw SocketClientError("no agterm-server release for \(connection.destination)")
        }
        return (target, platform.shell)
    }

    /// facts asks the host what runs and what is installed there, in its probed shell.
    static func facts(_ connection: TerminfoInstall.Connection, target: ServerInstall.Target, shell: RemoteHostProbe.Shell,
                      capture: RemoteHostProbe.Capture) throws -> RemoteHostState.Facts {
        let answer = try capture(try RemoteHostState.factsCommand(connection, target: target, shell: shell))
        guard RemoteHostState.answered(answer.output) else {
            throw SocketClientError("\(connection.destination) did not say what runs there")
        }
        return RemoteHostState.facts(output: answer.output, target: target,
                                     definedRemote: RemoteCommands.current.command(for: connection.destination) != nil)
    }
}

extension ServerProbe {
    /// report is `server probe`'s output: the platform, what agterm-server offers it, and for a host that takes one what
    /// runs and is installed there and the step before an attach, human or JSON.
    static func report(host: String, platform: RemoteHostProbe.Platform, state: (facts: RemoteHostState.Facts, action: RemoteHostState.Action)?,
                       setup: RemoteSetup.Report? = nil, json: Bool) -> String {
        let server = RemoteHostProbe.server(for: platform, host: host)
        if json {
            var object: [String: Any] = ["host": host, "shell": platform.shell.rawValue, "system": platform.system,
                                         "architecture": platform.architecture]
            switch server {
            case .linux(let architecture): object["server"] = ["available": true, "asset": "linux-\(architecture)"]
            case .windows(let architecture): object["server"] = ["available": true, "asset": "windows-\(architecture)"]
            case .unavailable(let reason): object["server"] = ["available": false, "reason": reason]
            }
            if let state {
                var running: [String: Any] = ["kind": kind(state.facts.running)]
                if let version = version(state.facts.running) { running["version"] = version }
                object["running"] = running
                if let installed = state.facts.installedServer { object["installedServer"] = installed }
                object["terminalInstalled"] = state.facts.terminalInstalled
                object["action"] = actionObject(state.action)
            }
            if let setup { object["setup"] = setup.json }
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        let verdict = switch server {
        case .linux(let architecture): "agterm-server: linux-\(architecture)"
        case .windows(let architecture): "agterm-server: windows-\(architecture)"
        case .unavailable(let reason): "agterm-server: none: \(reason)"
        }
        var lines = ["shell: \(platform.shell.rawValue)", "system: \(platform.system)", "architecture: \(platform.architecture)", verdict]
        if let state {
            lines.append("running: " + kind(state.facts.running) + (version(state.facts.running).map { " \($0)" } ?? ""))
            lines.append("installed server: \(state.facts.installedServer ?? "none")")
            lines.append("terminal installed: \(state.facts.terminalInstalled ? "yes" : "no")")
            lines.append("action: \(describe(state.action))")
        }
        if let setup {
            lines.append("setup: next \(setup.next.rawValue)")
            lines += setup.steps.map { step in
                "  \(step.id.rawValue): " + ([step.state.rawValue, step.reason, step.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func kind(_ running: RemoteHostState.Running) -> String {
        switch running {
        case .terminal: "terminal"
        case .server: "server"
        case .cannotServe: "cannot-serve"
        case .nothing: "nothing"
        }
    }

    private static func version(_ running: RemoteHostState.Running) -> String? {
        switch running {
        case .terminal(let version), .server(let version): version.isEmpty ? nil : version
        case .cannotServe(let version): version
        case .nothing: nil
        }
    }

    private static func actionObject(_ action: RemoteHostState.Action) -> [String: Any] {
        switch action {
        case .attach: ["step": "attach"]
        case .askVersion(let installed, let shipped, _, let running):
            ["step": "ask-version", "installed": installed, "shipped": shipped, "running": running]
        case .install(let reason): ["step": "install", "reason": reason]
        case .startServer: ["step": "start-server"]
        case .startTerminal: ["step": "start-terminal"]
        case .startServerOrWait: ["step": "start-server-or-wait"]
        case .refuse(let reason): ["step": "refuse", "reason": reason]
        }
    }

    static func describe(_ action: RemoteHostState.Action) -> String {
        switch action {
        case .attach: "attach"
        case .askVersion(let installed, let shipped, _, _): "ask: agterm-server \(installed) is installed, this build ships \(shipped)"
        case .install(let reason): "install: \(reason)"
        case .startServer: "start agterm-server"
        case .startTerminal: "ask: start agterm-win"
        case .startServerOrWait: "ask: start agterm-server, or wait for agterm-linux"
        case .refuse(let reason): "refuse: \(reason)"
        }
    }

    /// setup runs the rest of a host's setup check: its user manager on a POSIX host, then the steps.
    static func setup(_ connection: TerminfoInstall.Connection, platform: RemoteHostProbe.Platform,
                      state: (facts: RemoteHostState.Facts, action: RemoteHostState.Action)?, capture: RemoteHostProbe.Capture) -> RemoteSetup.Report {
        let server = RemoteHostProbe.server(for: platform, host: connection.destination)
        var manager: UserManagerState?
        if case .linux? = server.target, state != nil {
            manager = (try? capture(try UserManagerState.probeCommand(connection))).map { UserManagerState(probeOutput: $0.output) } ?? .unreachable
        }
        return RemoteSetup.report(server: server, facts: state?.facts, action: state?.action, userManager: manager)
    }

    /// platform runs the probe, with its failures worded as the command's errors.
    static func platform(_ connection: TerminfoInstall.Connection, capture: RemoteHostProbe.Capture) throws -> RemoteHostProbe.Platform {
        let host = connection.destination
        do {
            return try RemoteHostProbe.run(connection, capture: capture)
        } catch RemoteHostProbe.Failure.unknownShell(let printed) {
            throw SocketClientError("could not tell which shell \(host) runs commands in; agterm speaks sh and cmd"
                + (printed.isEmpty ? "" : ": \(printed)"))
        } catch RemoteHostProbe.Failure.unreadablePlatform(let printed) {
            throw SocketClientError("could not read \(host)'s system and architecture" + (printed.isEmpty ? "" : ": \(printed)"))
        }
    }
}
