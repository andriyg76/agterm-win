import Foundation

/// ServerInstall holds the host-free rules of `agtermctl server install`: which release asset a host needs, how the app's bundled
/// checksum file vouches for it, and the ssh commands that probe the host, unpack the tarball and run its installer.
/// `scripts/install-server.sh` sends the same two remote strings from a source tree.
public enum ServerInstall {
    public enum Failure: Error, Equatable {
        /// unsupportedArchitecture means `uname -m` on the host named something no tarball is built for.
        case unsupportedArchitecture(String)
        /// checksumMissing means the checksum file has no line for the asset.
        case checksumMissing(asset: String)
        /// checksumMalformed means the checksum file has a line that is not `<64 hex>  <name>`.
        case checksumMalformed(line: Int)
        /// checksumDuplicate means the checksum file names the asset more than once.
        case checksumDuplicate(asset: String)
        /// sshOptionsForDefinedRemote means ssh options were given for a destination `remote.properties` defines.
        case sshOptionsForDefinedRemote(String)
    }

    public static let architectures = ["aarch64", "x86_64"]
    /// checksumFile is the checksum file's name in the app's `Contents/Resources`, written there by `scripts/release.sh`.
    public static let checksumFile = "agterm-server.sha256"
    /// downloadLimit is the largest download accepted, in bytes.
    public static let downloadLimit = 256 << 20

    /// Target is the release asset a host takes, from `RemoteHostProbe.server(for:host:)`.
    public enum Target: Equatable, Sendable {
        case linux(architecture: String)
        /// windows is the zip `agterm-windows/scripts/package-server.ps1` packs, unpacked and installed through cmd.
        case windows(architecture: String)
    }

    public static func assetName(version: String, architecture: String) -> String {
        assetName(version: version, target: .linux(architecture: architecture))
    }

    public static func assetName(version: String, target: Target) -> String {
        switch target {
        case .linux(let architecture): "agterm-server-\(version)-linux-\(architecture).tar.gz"
        case .windows(let architecture): "agterm-server-\(version)-windows-\(architecture).zip"
        }
    }

    /// repository is the GitHub repository whose releases carry the tarballs; agterm-win names its own in `SERVER_RELEASE`.
    public static func downloadURL(version: String, architecture: String, repository: String = "umputun/agterm") -> URL {
        downloadURL(version: version, target: .linux(architecture: architecture), repository: repository)
    }

    public static func downloadURL(version: String, target: Target, repository: String = "umputun/agterm") -> URL {
        URL(string: "https://github.com/\(repository)/releases/download/\(releaseTag(version: version))/"
            + assetName(version: version, target: target))!
    }

    /// releaseTag is the tag whose release carries `version`'s tarballs: agterm-win's intermediate server release
    /// `x.y.z-agw.preN` (or an older `x.y.z-agw.N`) has its own `server-v` tag, and a full agterm-win release `vx.y.z` ships `x.y.z-agw`.
    public static func releaseTag(version: String) -> String {
        if version.range(of: #"^\d+\.\d+\.\d+-agw\.(pre)?\d+$"#, options: .regularExpression) != nil { return "server-v\(version)" }
        return "v" + (version.hasSuffix("-agw") ? String(version.dropLast(4)) : version)
    }

    /// Release is a `SERVER_RELEASE` line, `<owner>/<repo> <version>`: the release whose tarballs a build vouches for;
    /// the version is upstream's `x.y.z` or agterm-win's `x.y.z-agw`, `x.y.z-agw.preN` and `x.y.z-agw.N`.
    public struct Release: Equatable, Sendable {
        public let repository: String
        public let version: String

        public init?(_ text: String) {
            let fields = text.split(whereSeparator: \.isNewline).first?.split(separator: " ", omittingEmptySubsequences: true) ?? []
            guard fields.count == 2, fields[0].split(separator: "/").count == 2,
                  fields[1].range(of: #"^\d+\.\d+\.\d+(-agw(\.(pre)?\d+)?)?$"#, options: .regularExpression) != nil else { return nil }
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

    /// architecture reads the probe's `uname -m` output.
    public static func architecture(probeOutput: Data) throws -> String {
        let name = String(decoding: probeOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard architectures.contains(name) else { throw Failure.unsupportedArchitecture(name) }
        return name
    }

    /// checksum returns the lowercase sha256 the file records for `asset`. Every line must be well formed, so a
    /// damaged file is refused even when the asset's own line looks fine.
    public static func checksum(for asset: String, in text: String) throws -> String {
        var found: String?
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where !line.isEmpty {
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2, fields[1].hasPrefix(" "), isDigest(fields[0]) else {
                throw Failure.checksumMalformed(line: index + 1)
            }
            guard fields[1].dropFirst() == asset else { continue }
            guard found == nil else { throw Failure.checksumDuplicate(asset: asset) }
            found = fields[0].lowercased()
        }
        guard let found else { throw Failure.checksumMissing(asset: asset) }
        return found
    }

    private static func isDigest(_ value: Substring) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }

    /// unpackScript is the host side of the unpack, with the tarball on stdin: unpacked beside the live directory and swapped in by
    /// rename, so a running server keeps its open binary. One line, because the account's login shell parses the
    /// quoted command first and tcsh rejects a quoted newline.
    static let unpackScript = #"set -e; lib="$HOME/.local/lib/agterm-server"; mkdir -p "$HOME/.local/lib"; "#
        + #"rm -rf "$lib.new" "$lib.old"; mkdir "$lib.new"; tar -xzf - -C "$lib.new"; "#
        + #"if [ -e "$lib" ]; then mv "$lib" "$lib.old"; fi; mv "$lib.new" "$lib"; rm -rf "$lib.old""#

    /// installerCommand runs the tarball's installer from where the unpack put it.
    static let installerCommand = #"bash "$HOME/.local/lib/agterm-server/install.sh""#

    /// windowsUnpackLine is the Windows unpack, with the zip on stdin, into `agterm-server.new` beside the live directory;
    /// the new server's `install` moves it in. No quote anywhere: Process and Go quote an argument with `\"`, which cmd
    /// does not read, and `cd /d` takes a profile path with spaces unquoted.
    static var windowsUnpackLine: String {
        "cd /d \(windowsHome)" + #" && (if exist .local\lib\agterm-server.new rmdir /s /q .local\lib\agterm-server.new) "#
            + #"&& mkdir .local\lib\agterm-server.new && tar -xf - -C .local\lib\agterm-server.new"#
    }

    /// windowsInstallerLine runs the unpacked server's `install`, `install.sh`'s Windows counterpart.
    static var windowsInstallerLine: String { "cd /d \(windowsHome)" + #" && .local\lib\agterm-server.new\agterm-server-win.exe install"# }

    /// windowsVersionLine asks the installed server's agtermctl for its version: outside a pane nothing names the server's
    /// state, so the line names it, with no space before `&&`, which `set` would keep in the value.
    static var windowsVersionLine: String { windowsServerAgtermctl + " version --json" }

    /// windowsServerAgtermctl is the installed server's agtermctl, pointed at the server's socket for the rest of the line.
    static var windowsServerAgtermctl: String {
        "set AGTERM_STATE_DIR=\(windowsHome)" + #"\.local\state\agterm-server&& "# + windowsHome + #"\.local\bin\agtermctl.exe"#
    }

    /// windowsHome holds the server's `.local`: agterm-win's own `AGTERM_SERVER_HOME`, which a test sets to reach a server
    /// of its own (#428), else the host's profile, which cmd expands there.
    static var windowsHome: String {
        ProcessInfo.processInfo.environment["AGTERM_SERVER_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? "%USERPROFILE%"
    }

    /// versionCommand reads the installed server's version for `target` in the probed `shell`, as `installedVersion` reads it.
    public static func versionCommand(_ connection: TerminfoInstall.Connection, target: Target, shell: RemoteHostProbe.Shell,
                                      ssh: String = "ssh", remotes: RemoteCommands = .current) throws -> [String] {
        guard case .windows = target else {
            return try RemoteSession.controlCommand(host: connection.destination, arguments: ["version"], remotes: remotes)
        }
        return try windowsCommand(connection, shell: shell, ssh: ssh, remotes: remotes, line: windowsVersionLine)
    }

    /// posixStartLine starts the installed server through its own installer, which knows systemd from a detached start.
    public static let posixStartLine = installerCommand + " --start"

    /// windowsStartLine starts the installed server: its logon task, else a detached process.
    static var windowsStartLine: String { "cd /d \(windowsHome)" + #" && .local\lib\agterm-server\agterm-server-win.exe start"# }

    /// startCommand starts an installed server and waits for it to answer: `install.sh --start` (systemd, or a detached
    /// process where systemd is not pid 1) or `agterm-server-win start`.
    public static func startCommand(_ connection: TerminfoInstall.Connection, target: Target, shell: RemoteHostProbe.Shell,
                                    ssh: String = "ssh", remotes: RemoteCommands = .current) throws -> [String] {
        guard case .windows = target else {
            return try command(connection, ssh: ssh, remotes: remotes, line: posixStartLine, script: posixStartLine)
        }
        return try windowsCommand(connection, shell: shell, ssh: ssh, remotes: remotes, line: windowsStartLine)
    }

    /// windowsTerminalStartLine starts agterm-win in the logged-on user's session through a one-off task: a child of the
    /// ssh session would end with it. The task runs `agterm-win.exe` from the user's PATH, which the installer extends,
    /// since a path with spaces would need the quotes this line cannot carry.
    static let windowsTerminalStartLine = #"schtasks /Create /F /TN agterm-win-start /SC ONCE /ST 00:00 /RU %USERNAME% /IT "#
        + #"/TR agterm-win.exe >nul && schtasks /Run /TN agterm-win-start"#

    public static func terminalStartCommand(_ connection: TerminfoInstall.Connection, shell: RemoteHostProbe.Shell,
                                            ssh: String = "ssh", remotes: RemoteCommands = .current) throws -> [String] {
        try windowsCommand(connection, shell: shell, ssh: ssh, remotes: remotes, line: windowsTerminalStartLine)
    }

    /// unpackCommand is the unpack for `target` in the probed `shell`.
    public static func unpackCommand(_ connection: TerminfoInstall.Connection, target: Target, shell: RemoteHostProbe.Shell,
                                     ssh: String = "ssh", remotes: RemoteCommands = .current) throws -> [String] {
        guard case .windows = target else { return try unpackCommand(connection, ssh: ssh, remotes: remotes) }
        return try windowsCommand(connection, shell: shell, ssh: ssh, remotes: remotes, line: windowsUnpackLine)
    }

    /// installerCommand is the installer for `target` in the probed `shell`.
    public static func installerCommand(_ connection: TerminfoInstall.Connection, target: Target, shell: RemoteHostProbe.Shell,
                                        ssh: String = "ssh", remotes: RemoteCommands = .current) throws -> [String] {
        guard case .windows = target else { return try installerCommand(connection, ssh: ssh, remotes: remotes) }
        return try windowsCommand(connection, shell: shell, ssh: ssh, remotes: remotes, line: windowsInstallerLine)
    }

    /// windowsCommand is `line` for cmd: as it is for an ssh host whose login shell is cmd, inside `cmd /d /c '…'` for
    /// PowerShell, whose single quotes keep it one word, and after `cmd /d /c` as words for a defined remote.
    static func windowsCommand(_ connection: TerminfoInstall.Connection, shell: RemoteHostProbe.Shell, ssh: String,
                                       remotes: RemoteCommands, line: String) throws -> [String] {
        if let carried = remotes.invocation(for: connection.destination, ["cmd", "/d", "/c", line]) {
            guard connection == TerminfoInstall.Connection(destination: connection.destination) else {
                throw Failure.sshOptionsForDefinedRemote(connection.destination)
            }
            return carried
        }
        return try TerminfoInstall.sshCommand(connection, ssh: ssh) + [shell == .powershell ? "cmd /d /c '\(line)'" : line]
    }

    public static func probeCommand(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                    remotes: RemoteCommands = .current) throws -> [String] {
        try command(connection, ssh: ssh, remotes: remotes, line: "uname -m", script: "uname -m")
    }

    public static func unpackCommand(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                     remotes: RemoteCommands = .current) throws -> [String] {
        try command(connection, ssh: ssh, remotes: remotes, line: "sh -c '\(unpackScript)'", script: unpackScript)
    }

    public static func installerCommand(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                        remotes: RemoteCommands = .current) throws -> [String] {
        try command(connection, ssh: ssh, remotes: remotes, line: installerCommand, script: installerCommand)
    }

    /// posixCommand runs `script` under `/bin/sh -c`, for an ssh host's login shell or a defined remote's command.
    static func posixCommand(_ connection: TerminfoInstall.Connection, ssh: String, remotes: RemoteCommands,
                             script: String) throws -> [String] {
        try command(connection, ssh: ssh, remotes: remotes, line: "sh -c '\(script)'", script: script)
    }

    /// command is ssh with `line` for the account's login shell, or a `remote.properties` remote's own command running
    /// `script` under `/bin/sh -c`. ssh's port, identity, jump and config options have no meaning for the latter.
    private static func command(_ connection: TerminfoInstall.Connection, ssh: String, remotes: RemoteCommands, line: String,
                                script: String) throws -> [String] {
        guard let carried = remotes.invocation(for: connection.destination, ["/bin/sh", "-c", script]) else {
            return try TerminfoInstall.sshCommand(connection, ssh: ssh) + [line]
        }
        guard connection == TerminfoInstall.Connection(destination: connection.destination) else {
            throw Failure.sshOptionsForDefinedRemote(connection.destination)
        }
        return carried
    }

    /// exitCode maps the installer's outcome to the command's: 0 installed, 3 installed with the agent hooks
    /// incomplete, 4 installed but not started, 1 for anything else.
    public static func exitCode(_ outcome: ForegroundSpawn.Outcome) -> Int32 {
        switch outcome {
        case .exited(0): 0
        case .exited(3): 3
        case .exited(4): 4
        default: 1
        }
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
}
