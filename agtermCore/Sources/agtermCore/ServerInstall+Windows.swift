import Foundation

/// agterm-win's additions to `ServerInstall`: its own releases, `--if-different`, and `remotes.conf` remotes.
extension ServerInstall {
    /// versionPattern is every server version a `SERVER_RELEASE` line may name: upstream's `x.y.z`, an agterm-win release's
    /// `x.y.z-agw`, a development build's `x.y.0-agw.g<commit>` or `x.y.0-agw.i<task>.g<commit>` (#903), and the older
    /// intermediate releases `x.y.z-agw.preN` and `x.y.z-agw.N`, which some installed servers still report.
    static let versionPattern = #"^\d+\.\d+\.\d+(-agw(\.(pre)?\d+|(\.i\d+)?\.g[0-9a-f]{7,40})?)?$"#

    /// isDevelopment is a development build's server, `x.y.0-agw[.i<task>].g<commit>`: no release carries it, so only the
    /// build it came with can install it (#903).
    public static func isDevelopment(version: String) -> Bool {
        version.range(of: #"^\d+\.\d+\.\d+-agw(\.i\d+)?\.g[0-9a-f]{7,40}$"#, options: .regularExpression) != nil
    }

    /// releaseTag is the tag whose release carries `version`'s tarballs: an older intermediate server release
    /// `x.y.z-agw.preN` (or `x.y.z-agw.N`) has its own `server-v` tag, and a full agterm-win release `vx.y.z` ships `x.y.z-agw`.
    /// A development build's version has no release; see `isDevelopment`.
    public static func releaseTag(version: String) -> String {
        if version.range(of: #"^\d+\.\d+\.\d+-agw\.(pre)?\d+$"#, options: .regularExpression) != nil { return "server-v\(version)" }
        return "v" + (version.hasSuffix("-agw") ? String(version.dropLast(4)) : version)
    }

    /// Release is a `SERVER_RELEASE` line, `<owner>/<repo> <version>`: the release whose tarballs a build vouches for;
    /// the version is one `versionPattern` takes.
    public struct Release: Equatable, Sendable {
        public let repository: String
        public let version: String

        public init?(_ text: String) {
            let fields = text.split(whereSeparator: \.isNewline).first?.split(separator: " ", omittingEmptySubsequences: true) ?? []
            guard fields.count == 2, fields[0].split(separator: "/").count == 2,
                  fields[1].range(of: versionPattern, options: .regularExpression) != nil else { return nil }
            repository = String(fields[0])
            version = String(fields[1])
        }
    }

    /// IfDifferent is `server install --if-different`: what to do with an installed server of another version (#333).
    public enum IfDifferent: String, CaseIterable, Sendable {
        case replace, keep, older
    }

    public enum Decision: Equatable, Sendable {
        case install
        case keep(installed: String)
        /// refuse is a server of another version with no `--if-different` to say what to do
        case refuse(String)
    }

    /// refusedExitCode is the command's exit for `Decision.refuse`; 1, 3 and 4 are the installer's.
    public static let refusedExitCode: Int32 = 5

    /// decision says whether to install over `installed`, the version the host's server reports, nil when it has none or
    /// does not answer.
    public static func decision(installed: String?, shipped: String, destination: String, ifDifferent: IfDifferent?) -> Decision {
        guard let installed else { return .install }
        let policy: ServerUpdatePolicy
        switch ifDifferent {
        case .replace: policy = .replace
        case .older: policy = .older
        case .keep, nil: policy = .ask
        }
        switch ServerVersionDifference.resolve(installed: installed, shipped: shipped, policy: policy) {
        case .same, .replace: return .install
        case .keep: return .keep(installed: installed)
        case .ask:
            guard ifDifferent == nil else { return .keep(installed: installed) }
            return .refuse("agterm-server \(installed) is installed on \(destination); this agterm-win ships \(shipped). "
                + "Pass --if-different replace, keep or older")
        }
    }

    /// installedVersion reads the server version from the host's `agtermctl version --json` reply, nil for anything else.
    public static func installedVersion(versionReply: Data) -> String? {
        guard let response = try? JSONDecoder().decode(ControlResponse.self, from: versionReply), response.ok else { return nil }
        let version = response.result?.versions?.server ?? response.result?.app?.version ?? ""
        return version.isEmpty ? nil : version
    }

    /// versionCommand reads the installed server's version, as `installedVersion` reads it.
    public static func versionCommand(_ connection: TerminfoInstall.Connection, remotes: RemoteCommands = .current) throws -> [String] {
        try RemoteSession.controlCommand(host: connection.destination, arguments: ["version"], remotes: remotes)
    }

    /// posixStartLine starts the installed server through its own installer, which knows systemd from a detached start.
    public static let posixStartLine = installerCommand + " --start"

    /// startCommand starts an installed server and waits for it to answer: `install.sh --start` (systemd, or a detached
    /// process where systemd is not pid 1).
    public static func startCommand(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                    remotes: RemoteCommands = .current) throws -> [String] {
        try command(connection, ssh: ssh, remotes: remotes, line: posixStartLine, script: posixStartLine)
    }

    /// posixCommand runs `script` under `/bin/sh -c`, for an ssh host's login shell or a defined remote's command.
    static func posixCommand(_ connection: TerminfoInstall.Connection, ssh: String, remotes: RemoteCommands,
                             script: String) throws -> [String] {
        try command(connection, ssh: ssh, remotes: remotes, line: "sh -c '\(script)'", script: script)
    }

    /// installerFailure names a failed installer run by its last printed line, which is the installer's own reason
    /// (its errors go last and to the same stream), so a caller showing one line shows why.
    public static func installerFailure(destination: String, status: Int32, output: String) -> String {
        let head = "the installer on \(destination) exited \(status)"
        let last = output.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
        return last.map { "\(head): \($0)" } ?? head
    }

    /// consoleText puts a CR before every LF that lacks one, `previous` carrying the last byte across chunks: bytes
    /// written straight to a Windows console skip the C runtime's text-mode translation, and a bare LF there moves
    /// down without returning to column 0.
    public static func consoleText(_ chunk: Data, previous: inout UInt8?) -> Data {
        var text = Data(capacity: chunk.count)
        for byte in chunk {
            if byte == 0x0A, previous != 0x0D { text.append(0x0D) }
            text.append(byte)
            previous = byte
        }
        return text
    }

    /// command is ssh with `line` for the account's login shell, or a `remote.properties` remote's own command running
    /// `script` under `/bin/sh -c`. ssh's port, identity, jump and config options have no meaning for the latter.
    static func command(_ connection: TerminfoInstall.Connection, ssh: String, remotes: RemoteCommands, line: String,
                        script: String) throws -> [String] {
        guard let carried = remotes.invocation(for: connection.destination, ["/bin/sh", "-c", script]) else {
            return try TerminfoInstall.sshCommand(connection, ssh: ssh) + [line]
        }
        guard connection == TerminfoInstall.Connection(destination: connection.destination) else {
            throw Failure.sshOptionsForDefinedRemote(connection.destination)
        }
        return carried
    }
}
