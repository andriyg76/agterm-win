import Foundation

/// RemoteHostProbe asks a host what it is before `server install` sends it anything: which shell runs its commands,
/// then its system and architecture, and from those whether an agterm-server release exists for it.
/// The shell line is one no target shell rejects; `docs/plans/20261205-remote-host-probe.md` has the output table.
public enum RemoteHostProbe {
    public enum Shell: String, Equatable, Sendable {
        /// posix runs `/bin/sh -c` lines: sh, bash, zsh, dash, ksh, and fish and tcsh, which pass the same wrapper on.
        case posix
        case cmd
        case powershell
    }

    public struct Platform: Equatable, Sendable {
        public let shell: Shell
        /// system is `uname -s` (`Linux`, `Darwin`, `MINGW64_NT-…`) or `%OS%` (`Windows_NT`).
        public let system: String
        /// architecture is `uname -m` or the native `PROCESSOR_ARCHITECTURE` (`AMD64`, `ARM64`).
        public let architecture: String

        public init(shell: Shell, system: String, architecture: String) {
            self.shell = shell
            self.system = system
            self.architecture = architecture
        }

        public var isWindows: Bool { system == "Windows_NT" || Self.windowsPosixPrefixes.contains { system.hasPrefix($0) } }

        static let windowsPosixPrefixes = ["MINGW", "MSYS", "CYGWIN"]
    }

    /// Server is what agterm-server offers a platform: the release asset it takes, or why there is none.
    public enum Server: Equatable, Sendable {
        case linux(architecture: String)
        case windows(architecture: String)
        case unavailable(String)

        /// target is the asset to install, nil when there is none.
        public var target: ServerInstall.Target? {
            switch self {
            case .linux(let architecture): .linux(architecture: architecture)
            case .windows(let architecture): .windows(architecture: architecture)
            case .unavailable: nil
            }
        }
    }

    /// windowsArchitectures maps `PROCESSOR_ARCHITECTURE` to the zip's architecture name, the tarballs' spelling.
    static let windowsArchitectures = ["AMD64": "x86_64", "ARM64": "aarch64"]

    public enum Failure: Error, Equatable {
        /// unknownShell means no attempt printed the marker: the host's shell is not one agterm speaks, or a
        /// `remote.properties` remote ran neither `/bin/sh` nor `cmd`. It carries what the last attempt printed.
        case unknownShell(String)
        /// unreadablePlatform means the platform line did not parse; it carries what was printed.
        case unreadablePlatform(String)
    }

    static let marker = "agterm-probe"
    /// shellLine is the probe: sh strips the single quotes and leaves `%OS%`, cmd expands `%OS%` and keeps them, and
    /// PowerShell's `echo` writes each argument on its own line.
    public static let shellLine = "echo \(marker) '%OS%'"
    /// windowsLine prints `%OS%`, the process's architecture and, from a 32-bit process, the native one; an
    /// undefined variable stays literal in cmd.
    static let windowsLine = "echo %OS% %PROCESSOR_ARCHITECTURE% %PROCESSOR_ARCHITEW6432%"

    /// shellCommands are the probe's attempts, in order: one ssh line for a host, whose login shell parses it, and for
    /// a `remote.properties` remote, which runs its words as a program, `/bin/sh` and then `cmd`.
    public static func shellCommands(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                     remotes: RemoteCommands = .current) throws -> [[String]] {
        guard try definedPrefix(connection, remotes: remotes) != nil else {
            return [try TerminfoInstall.sshCommand(connection, ssh: ssh) + [shellLine]]
        }
        return [["/bin/sh", "-c", shellLine], ["cmd", "/d", "/c", shellLine]].compactMap { remotes.invocation(for: connection.destination, $0) }
    }

    /// platformCommand reads the system and architecture in the found shell's own syntax.
    public static func platformCommand(_ connection: TerminfoInstall.Connection, shell: Shell, ssh: String = "ssh",
                                       remotes: RemoteCommands = .current) throws -> [String] {
        if try definedPrefix(connection, remotes: remotes) != nil,
           let carried = remotes.invocation(for: connection.destination,
                                            shell == .posix ? ["/bin/sh", "-c", "uname -sm"] : ["cmd", "/d", "/c", windowsLine]) {
            return carried
        }
        let line = switch shell {
        case .posix: "uname -sm"
        case .cmd: windowsLine
        case .powershell: "cmd /d /c \"\(windowsLine)\""
        }
        return try TerminfoInstall.sshCommand(connection, ssh: ssh) + [line]
    }

    /// shell reads the probe's output: the line starting with the marker, so a login banner around it does not matter.
    public static func shell(output: Data) -> Shell? {
        let lines = RemoteCommands.outputText(output).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let index = lines.firstIndex(where: { $0 == marker || $0.hasPrefix(marker + " ") }) else { return nil }
        let line = lines[index]
        if line == marker { return lines.dropFirst(index + 1).first == "%OS%" ? .powershell : nil }
        let rest = line.dropFirst(marker.count + 1)
        if rest == "%OS%" { return .posix }
        if rest.count > 2, rest.hasPrefix("'"), rest.hasSuffix("'"), !rest.contains("%") { return .cmd }
        return nil
    }

    /// platform reads the platform line printed in `shell`; nil when it does not parse.
    public static func platform(output: Data, shell: Shell) -> Platform? {
        let words = RemoteCommands.outputText(output).split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .last { !$0.isEmpty } ?? []
        switch shell {
        case .posix:
            guard words.count == 2 else { return nil }
            return Platform(shell: shell, system: words[0], architecture: words[1])
        case .cmd, .powershell:
            guard words.count == 3, words[0] == "Windows_NT", !words[1].hasPrefix("%") else { return nil }
            let native = words[2].hasPrefix("%") ? words[1] : words[2]
            return Platform(shell: shell, system: words[0], architecture: native)
        }
    }

    /// server says whether a release exists for `platform`, worded for `host`.
    public static func server(for platform: Platform, host: String) -> Server {
        let system = platform.system
        let architecture = platform.architecture
        if system == "Linux", ServerInstall.architectures.contains(architecture) { return .linux(architecture: architecture) }
        if system == "Darwin" {
            return .unavailable("\(host) is a Mac: agterm there serves its sessions in Live sessions mode, and agterm-server is for Linux")
        }
        if platform.isWindows, platform.shell == .posix {
            return .unavailable("\(host) answers ssh with a Windows bash (\(system)); agterm reaches Windows through cmd, "
                + "sshd's default shell")
        }
        if platform.isWindows {
            if let asset = windowsArchitectures[architecture.uppercased()] { return .windows(architecture: asset) }
            return .unavailable("\(host) is Windows \(architecture): agterm-server for Windows is built for AMD64 and ARM64")
        }
        return .unavailable("\(host) is \(system) \(architecture): agterm-server is built for Linux "
            + ServerInstall.architectures.joined(separator: " and "))
    }

    /// Capture runs one argv and returns whether it started and exited 0, with its stdout.
    public typealias Capture = (_ argv: [String]) throws -> (succeeded: Bool, output: Data)

    /// run asks the host through `capture`: the shell attempts in order until one prints the marker, then the platform.
    /// An attempt that fails to start or exits non-zero moves to the next one.
    public static func run(_ connection: TerminfoInstall.Connection, ssh: String = "ssh", remotes: RemoteCommands = .current,
                           capture: Capture) throws -> Platform {
        var found: Shell?
        var printed = ""
        for argv in try shellCommands(connection, ssh: ssh, remotes: remotes) {
            let attempt = try capture(argv)
            printed = RemoteCommands.outputText(attempt.output).trimmingCharacters(in: .whitespacesAndNewlines)
            if let shell = shell(output: attempt.output) {
                found = shell
                break
            }
        }
        guard let found else { throw Failure.unknownShell(printed) }
        let answer = try capture(try platformCommand(connection, shell: found, ssh: ssh, remotes: remotes))
        guard answer.succeeded, let platform = platform(output: answer.output, shell: found) else {
            throw Failure.unreadablePlatform(RemoteCommands.outputText(answer.output).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return platform
    }

    private static func definedPrefix(_ connection: TerminfoInstall.Connection, remotes: RemoteCommands) throws -> [String]? {
        guard let prefix = remotes.command(for: connection.destination) else { return nil }
        guard connection == TerminfoInstall.Connection(destination: connection.destination) else {
            throw ServerInstall.Failure.sshOptionsForDefinedRemote(connection.destination)
        }
        return prefix
    }
}
