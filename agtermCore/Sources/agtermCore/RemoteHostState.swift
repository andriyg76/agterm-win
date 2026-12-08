import Foundation

/// RemoteHostState is the probe's second half (plan sections 3 and 4): what runs on a probed host, what is installed
/// there, and the step a client takes before it attaches. One command in the found shell prints every fact.
public enum RemoteHostState {
    /// Running is what answered `agtermctl version`: a terminal serving its windows (`macCatalog`), agterm-server
    /// (`versions`), an agterm that cannot serve, or nothing.
    public enum Running: Equatable, Sendable {
        case terminal(version: String)
        case server(version: String)
        case cannotServe(version: String?)
        case nothing
    }

    public struct Facts: Equatable, Sendable {
        public let running: Running
        /// installedServer is the installed agterm-server's `--version`, nil when none is installed.
        public let installedServer: String?
        /// terminalInstalled is whether the host's own terminal (agterm-linux, agterm-win) can be started there.
        public let terminalInstalled: Bool

        public init(running: Running, installedServer: String?, terminalInstalled: Bool) {
            self.running = running
            self.installedServer = installedServer
            self.terminalInstalled = terminalInstalled
        }
    }

    public enum Action: Equatable, Sendable {
        case attach
        /// askVersion: the installed server is another version than the client ships, and the policy asks.
        case askVersion(installed: String, shipped: String, defaultUpdate: Bool?, running: Bool)
        case install(reason: String)
        case startServer
        /// startTerminal: agterm-win is installed on a Windows host and not running; starting it is asked first.
        case startTerminal
        /// startServerOrWait: agterm-linux is installed and not running; the user picks the server or waits for it.
        case startServerOrWait
        case refuse(String)
    }

    static let terminalMarker = "agterm-probe-terminal"
    static let serverMarker = "agterm-probe-server"
    static let replyMarker = "agterm-probe-reply"
    static let serverReplyMarker = "agterm-probe-server-reply"
    static let endMarker = "agterm-probe-end"

    /// posixScript prints each fact after its marker: agterm-linux on PATH, the installed server's version, `version`
    /// from the bare agtermctl (agterm-linux's `/usr/bin` one comes first, so the terminal wins) and from the server's own.
    public static let posixScript = #"lib="$HOME/.local/lib/agterm-server"; PATH="$PATH:$HOME/.local/bin"; "#
        + #"echo \#(terminalMarker); command -v agterm-linux 2>/dev/null; "#
        + #"echo \#(serverMarker); "$lib/agterm-server" --version 2>/dev/null; "#
        + #"echo \#(replyMarker); agtermctl version --json 2>/dev/null; "#
        + #"echo \#(serverReplyMarker); "$lib/agtermctl" version --json 2>/dev/null; echo \#(endMarker)"#

    /// windowsLine is the same for cmd, with no quote anywhere (`ServerInstall.windowsUnpackLine` says why): `where`
    /// and a missing exe write only to stderr, the bare agtermctl defaults to agterm-win's socket, and `set` names the
    /// server's for the rest of the line.
    static var windowsLine: String {
        "cd /d \(ServerInstall.windowsHome)" + #" & echo \#(terminalMarker) & where agterm-win.exe 2>nul & "#
            + #"echo \#(serverMarker) & .local\lib\agterm-server\agterm-server-win.exe --version 2>nul & "#
            + #"echo \#(replyMarker) & agtermctl.exe version --json 2>nul & "#
            + #"echo \#(serverReplyMarker) & "# + ServerInstall.windowsVersionLine + #" 2>nul & echo \#(endMarker)"#
    }

    /// factsCommand is the one command that prints every fact in the probed `shell`.
    public static func factsCommand(_ connection: TerminfoInstall.Connection, target: ServerInstall.Target,
                                    shell: RemoteHostProbe.Shell, ssh: String = "ssh",
                                    remotes: RemoteCommands = .current) throws -> [String] {
        guard case .windows = target else {
            return try ServerInstall.posixCommand(connection, ssh: ssh, remotes: remotes, script: posixScript)
        }
        return try ServerInstall.windowsCommand(connection, shell: shell, ssh: ssh, remotes: remotes, line: windowsLine)
    }

    /// answered is whether `output` holds the facts command's whole answer: a failed or cut-off read says nothing about
    /// what is installed, so it must never read as an empty host (#498).
    public static func answered(_ output: Data) -> Bool {
        RemoteCommands.outputText(output).split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == endMarker }
    }

    /// facts reads `factsCommand`'s output. A defined remote on Windows is a container, which has no desktop session to
    /// start agterm-win in. `serverOnly` reads only the server's answer, for agterm-win's server window, whose host's
    /// terminal is that agterm-win itself.
    public static func facts(output: Data, target: ServerInstall.Target, definedRemote: Bool, serverOnly: Bool = false) -> Facts {
        var sections: [String: [String]] = [:]
        var current: String?
        let markers = [terminalMarker, serverMarker, replyMarker, serverReplyMarker, endMarker]
        for raw in RemoteCommands.outputText(output).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if markers.contains(line) {
                current = line
            } else if let current, !line.isEmpty {
                sections[current, default: []].append(line)
            }
        }
        let terminal = running(sections[replyMarker] ?? [])
        let server = running(sections[serverReplyMarker] ?? [])
        let running: Running = switch (terminal, server) {
        case _ where serverOnly: server
        case (.terminal, _): terminal
        case (_, .server): server
        case (.nothing, _): server
        default: terminal
        }
        let installed = sections[serverMarker]?.first { !$0.contains(" ") }
        let windowsContainer = definedRemote && { if case .windows = target { true } else { false } }()
        return Facts(running: running, installedServer: installed,
                     terminalInstalled: !windowsContainer && !(sections[terminalMarker] ?? []).isEmpty)
    }

    static func running(_ lines: [String]) -> Running {
        guard let line = lines.first(where: { $0.hasPrefix("{") }),
              let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8)), response.ok,
              let result = response.result else { return .nothing }
        let app = result.app?.version
        if result.macCatalog != nil { return .terminal(version: app ?? "") }
        if let server = result.versions?.server, !server.isEmpty { return .server(version: server) }
        return .cannotServe(version: app)
    }

    /// action is the step before an attach to `host`: section 3's table, the version rules of #333, and section 4's asks.
    /// `shipped` is nil for a build with no server release, which then compares no versions.
    public static func action(_ facts: Facts, host: String, target: ServerInstall.Target, shipped: String?,
                              policy: ServerUpdatePolicy) -> Action {
        switch facts.running {
        case .terminal:
            return .attach
        case .server(let version):
            return differing(installed: version, shipped: shipped, policy: policy, running: true) ?? .attach
        case .cannotServe(let version):
            return .refuse(RemoteCatalogMirror.versionRefusal(host: host, versions: nil,
                                                             app: version.map { AppIdentity(version: $0) }) ?? "")
        case .nothing:
            if facts.terminalInstalled, case .windows = target { return .startTerminal }
            if facts.terminalInstalled { return .startServerOrWait }
            guard let installed = facts.installedServer else { return .install(reason: "agterm-server is not installed on \(host)") }
            return differing(installed: installed, shipped: shipped, policy: policy, running: false) ?? .startServer
        }
    }

    private static func differing(installed: String, shipped: String?, policy: ServerUpdatePolicy, running: Bool) -> Action? {
        guard let shipped else { return nil }
        switch ServerVersionDifference.resolve(installed: installed, shipped: shipped, policy: policy) {
        case .same: return nil
        case .replace: return .install(reason: "agterm-server \(installed) is installed; updating to \(shipped)")
        case .keep: return running ? .attach : .startServer
        case .ask(let defaultUpdate): return .askVersion(installed: installed, shipped: shipped, defaultUpdate: defaultUpdate, running: running)
        }
    }
}
