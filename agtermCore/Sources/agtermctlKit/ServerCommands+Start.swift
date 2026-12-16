#if os(macOS)
import ArgumentParser
import Foundation
import agtermCore

extension Server {
    struct Probe: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Ask a host which system and architecture it has, and whether agterm-server is released for it.",
            discussion: """
            Runs `server install`'s first step and changes nothing on the host: prints its system and architecture, and \
            the agterm-server release it takes, or why there is none. For a host that takes a release it adds what runs and is installed there and `setup`: each setup step's \
            state and the one action to take next. Exits 0 when the host answered, whether or not a release exists, and 1 when it could not be \
            asked or its answer did not parse.
            """)
        @Argument(help: "The host, as ssh would take it: host, user@host, or an alias from ~/.ssh/config; or a \(RemoteCommands.fileName) name.")
        var destination: String
        @Option(name: .short, help: ArgumentHelp("Port to connect to on the remote host.", valueName: "port"))
        var port: Int?
        @Option(name: .short, help: ArgumentHelp("Identity file for public key authentication. Repeat to offer several.",
                                                 valueName: "file"))
        var identity: [String] = []
        @Option(name: .customShort("J"), help: ArgumentHelp("Jump host, as ssh -J takes it.", valueName: "host"))
        var jump: String?
        @Option(name: .customShort("F"), help: ArgumentHelp("Per-user ssh configuration file.", valueName: "file"))
        var config: String?
        @Flag(name: .long, help: "Print the result as JSON.")
        var json = false

        func run() throws {
            RemoteCommands.useConfigured()
            let connection = TerminfoInstall.Connection(destination: destination, port: port, identities: identity, jump: jump,
                                                        config: config)
            let platform = try ServerProbe.platform(connection, capture: Server.capture)
            var state: (facts: RemoteHostState.Facts, action: RemoteHostState.Action)?
            if RemoteHostProbe.server(for: platform, host: destination).architecture != nil {
                let facts = try ServerProbe.facts(connection, capture: Server.capture)
                let shipped = try? ServerInstaller(effects: .live).releaseInfo().version
                state = (facts, RemoteHostState.action(facts, host: destination, shipped: shipped, policy: .ask))
            }
            let setup = ServerProbe.setup(connection, platform: platform, state: state, capture: Server.capture)
            print(ServerProbe.report(host: destination, platform: platform, state: state, setup: setup, json: json))
        }
    }

    static func capture(_ argv: [String]) throws -> (succeeded: Bool, output: Data) {
        let answer: (outcome: ForegroundSpawn.Outcome, output: Data)
        do {
            answer = try ForegroundSpawn.capture(argv, environment: ProcessInfo.processInfo.environment)
        } catch let failure as ForegroundSpawn.Failure {
            throw SocketClientError("could not start \(argv[0]): \(failure.operation) failed with \(String(cString: strerror(failure.errno)))")
        }
        return (answer.outcome == .exited(0), answer.output)
    }
}

extension Server {
    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start what serves a host's sessions: its installed agterm-server, or its own terminal.",
            discussion: """
            Runs `server probe`'s steps, then the one an attach would take: nothing when the host's terminal or agterm-server \
            already answers, otherwise starts the installed agterm-server (its systemd user service, or a detached process \
            where systemd is not pid 1). Where agterm-linux is installed but not running, --start-server starts agterm-server \
            and --wait-terminal SECONDS waits for agterm-linux instead. \
            Asks nothing: a step that needs one of these flags, or an installed server of another version, exits 5 naming \
            it. Exits 0 when the host serves, and 1 on failure or when nothing is installed (`server install` installs).
            """)
        @Argument(help: "The host, as ssh would take it: host, user@host, or an alias from ~/.ssh/config; or a \(RemoteCommands.fileName) name.")
        var destination: String
        @Option(name: .short, help: ArgumentHelp("Port to connect to on the remote host.", valueName: "port"))
        var port: Int?
        @Option(name: .short, help: ArgumentHelp("Identity file for public key authentication. Repeat to offer several.",
                                                 valueName: "file"))
        var identity: [String] = []
        @Option(name: .customShort("J"), help: ArgumentHelp("Jump host, as ssh -J takes it.", valueName: "host"))
        var jump: String?
        @Option(name: .customShort("F"), help: ArgumentHelp("Per-user ssh configuration file.", valueName: "file"))
        var config: String?
        @Flag(name: .customLong("start-server"), help: "Start the installed agterm-server where agterm-linux is installed but not running.")
        var startServer = false
        @Option(name: .customLong("wait-terminal"),
                help: ArgumentHelp("Wait up to SECONDS for agterm-linux to answer instead of starting agterm-server.", valueName: "seconds"))
        var waitTerminal: Int?

        func validate() throws {
            if let waitTerminal, waitTerminal < 1 { throw ValidationError("--wait-terminal takes a positive number of seconds") }
            if startServer, waitTerminal != nil { throw ValidationError("--start-server and --wait-terminal exclude each other") }
        }

        func run() throws {
            RemoteCommands.useConfigured()
            let connection = TerminfoInstall.Connection(destination: destination, port: port, identities: identity, jump: jump,
                                                        config: config)
            let starter = ServerStarter(
                capture: Server.capture,
                run: { argv in
                    switch try ForegroundSpawn.run(argv, input: .nothing, environment: ProcessInfo.processInfo.environment) {
                    case .exited(let code): code
                    case .signaled: 1
                    }
                },
                say: { print($0) },
                refuse: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
            let code = try starter.start(connection, shipped: try? ServerInstaller(effects: .live).releaseInfo().version,
                                         options: .init(startServer: startServer, waitTerminal: waitTerminal))
            if code != 0 { throw ExitCode(code) }
        }
    }
}
#endif
