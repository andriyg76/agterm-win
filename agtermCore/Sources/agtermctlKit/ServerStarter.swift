import Foundation
import agtermCore

/// ServerStarter is `server start`: the step `RemoteHostState.action` chooses for a host, run for the CLI, which asks
/// nothing. A step that would ask names the flag that answers it and exits `ServerInstall.refusedExitCode`.
struct ServerStarter {
    struct Options {
        var startServer = false
        var waitTerminal: Int?
        var startTerminal = false
    }

    static let terminalStartWait = 30

    var capture: RemoteHostProbe.Capture
    /// run runs one argv with this terminal's stdout and returns its exit status.
    var run: (_ argv: [String]) throws -> Int32
    var say: (String) -> Void
    var refuse: (String) -> Void
    var sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    var now: () -> Date = { Date() }

    func start(_ connection: TerminfoInstall.Connection, shipped: String?, options: Options) throws -> Int32 {
        let host = connection.destination
        let (target, shell) = try ServerProbe.target(connection, capture: capture)
        let facts = try ServerProbe.facts(connection, target: target, shell: shell, capture: capture)
        let startServer = { () throws -> Int32 in
            guard facts.installedServer != nil else {
                throw SocketClientError("agterm-server is not installed on \(host); run `agtermctl server install \(host)`")
            }
            say("starting agterm-server on \(host)")
            let status = try run(try ServerInstall.startCommand(connection, target: target, shell: shell))
            guard status == 0 else { throw SocketClientError("starting agterm-server on \(host) failed: exit \(status)") }
            return 0
        }
        switch RemoteHostState.action(facts, host: host, target: target, shipped: shipped, policy: .ask) {
        case .attach:
            say("\(host) already runs " + Self.running(facts.running))
            return 0
        case .startServer:
            return try startServer()
        case .askVersion(let installed, let shipped, _, let running):
            if !running, options.startServer { return try startServer() }
            refuse("agterm-server \(installed) is installed on \(host); this build ships \(shipped). Run `agtermctl server install \(host)`"
                + (running ? "" : ", or pass --start-server to start the installed one"))
            return ServerInstall.refusedExitCode
        case .install(let reason):
            throw SocketClientError("\(reason); run `agtermctl server install \(host)`")
        case .startServerOrWait:
            if options.startServer { return try startServer() }
            if let seconds = options.waitTerminal { return try waitForTerminal(connection, target: target, shell: shell, seconds: seconds) }
            refuse("agterm-linux is installed on \(host) but not running; pass --start-server to start agterm-server, "
                + "or --wait-terminal SECONDS to wait for agterm-linux")
            return ServerInstall.refusedExitCode
        case .startTerminal:
            guard options.startTerminal else {
                refuse("agterm-win is installed on \(host) but not running; pass --start to start it in the logged-on user's session")
                return ServerInstall.refusedExitCode
            }
            say("starting agterm-win on \(host)")
            let status = try run(try ServerInstall.terminalStartCommand(connection, shell: shell))
            guard status == 0 else { throw SocketClientError("starting agterm-win on \(host) failed: exit \(status)") }
            return try waitForTerminal(connection, target: target, shell: shell, seconds: Self.terminalStartWait)
        case .refuse(let reason):
            throw SocketClientError(reason)
        }
    }

    private func waitForTerminal(_ connection: TerminfoInstall.Connection, target: ServerInstall.Target, shell: RemoteHostProbe.Shell,
                                 seconds: Int) throws -> Int32 {
        let host = connection.destination
        say("waiting up to \(seconds) s for the terminal on \(host)")
        let deadline = now().addingTimeInterval(TimeInterval(seconds))
        while true {
            let facts = try ServerProbe.facts(connection, target: target, shell: shell, capture: capture)
            if case .terminal = facts.running {
                say("\(host) runs " + Self.running(facts.running))
                return 0
            }
            guard now() < deadline else {
                throw SocketClientError("the terminal on \(host) did not answer within \(seconds) s; is a user logged on there?")
            }
            sleep(1)
        }
    }

    static func running(_ running: RemoteHostState.Running) -> String {
        switch running {
        case .terminal(let version): "its terminal" + (version.isEmpty ? "" : " (agterm \(version))")
        case .server(let version): "agterm-server \(version)"
        case .cannotServe(let version): "agterm \(version ?? "")"
        case .nothing: "nothing"
        }
    }
}
