import Foundation

/// RemoteHostProbe asks a POSIX host for its system and architecture before `server install` sends it anything, and
/// from those whether an agterm-server release exists for it. A Windows host answers as one through `agterm-sh.exe`.
public enum RemoteHostProbe {
    public struct Platform: Equatable, Sendable {
        /// system and architecture are `uname -s` and `uname -m`.
        public let system: String
        public let architecture: String

        public init(system: String, architecture: String) {
            self.system = system
            self.architecture = architecture
        }
    }

    /// Server is what agterm-server offers a platform: the release asset it takes, or why there is none.
    public enum Server: Equatable, Sendable {
        case linux(architecture: String)
        case unavailable(String)

        /// architecture is the release asset's, nil when there is none.
        public var architecture: String? {
            switch self {
            case .linux(let architecture): architecture
            case .unavailable: nil
            }
        }
    }

    public enum Failure: Error, Equatable {
        /// unreadablePlatform means `uname -sm` failed or printed something else; it carries what was printed.
        case unreadablePlatform(String)
    }

    static let platformLine = "uname -sm"

    /// platformCommand reads the system and architecture: one ssh line, or the `remote.properties` command running sh.
    public static func platformCommand(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                       remotes: RemoteCommands = .current) throws -> [String] {
        // through invocation, as every other step: a record's `{tty}` is dropped on this pipe and `{cmd}` takes the check
        if let carried = remotes.invocation(for: connection.destination, ["/bin/sh", "-c", platformLine]) {
            guard connection == TerminfoInstall.Connection(destination: connection.destination) else {
                throw ServerInstall.Failure.sshOptionsForDefinedRemote(connection.destination)
            }
            return carried
        }
        return try TerminfoInstall.sshCommand(connection, ssh: ssh) + [platformLine]
    }

    /// platform reads the last printed line, so a login banner before it does not matter; nil when it does not parse.
    public static func platform(output: Data) -> Platform? {
        let words = RemoteCommands.outputText(output).split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .last { !$0.isEmpty } ?? []
        guard words.count == 2 else { return nil }
        return Platform(system: words[0], architecture: words[1])
    }

    /// server says whether a release exists for `platform`, worded for `host`.
    public static func server(for platform: Platform, host: String) -> Server {
        let system = platform.system
        let architecture = platform.architecture
        if system == "Linux", ServerInstall.architectures.contains(architecture) { return .linux(architecture: architecture) }
        if system == "Darwin" {
            return .unavailable("\(host) is a Mac: agterm there serves its sessions in Live sessions mode, and agterm-server is for Linux")
        }
        return .unavailable("\(host) is \(system) \(architecture): agterm-server is built for Linux "
            + ServerInstall.architectures.joined(separator: " and "))
    }

    /// Capture runs one argv and returns whether it started and exited 0, with its stdout.
    public typealias Capture = (_ argv: [String]) throws -> (succeeded: Bool, output: Data)

    public static func run(_ connection: TerminfoInstall.Connection, ssh: String = "ssh", remotes: RemoteCommands = .current,
                           capture: Capture) throws -> Platform {
        let answer = try capture(try platformCommand(connection, ssh: ssh, remotes: remotes))
        guard answer.succeeded, let platform = platform(output: answer.output) else {
            throw Failure.unreadablePlatform(RemoteCommands.outputText(answer.output).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return platform
    }
}
