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

    public static func assetName(version: String, architecture: String) -> String {
        "agterm-server-\(version)-linux-\(architecture).tar.gz"
    }

    /// repository is the GitHub repository whose releases carry the tarballs; agterm-win names its own in `SERVER_RELEASE`.
    public static func downloadURL(version: String, architecture: String, repository: String = "umputun/agterm") -> URL {
        URL(string: "https://github.com/\(repository)/releases/download/v\(version)/"
            + assetName(version: version, architecture: architecture))!
    }

    /// Release is `SERVER_RELEASE`, rendered from `SERVER_RELEASE.template`: the line `<owner>/<repo> <version>` naming the
    /// release whose tarballs a build vouches for, then the tarball URL with `{arch}` left for the host.
    public struct Release: Equatable, Sendable {
        public static let architectureVariable = "{arch}"

        public let repository: String
        public let version: String
        /// downloadTemplate is the second line; a file without one downloads from `ServerInstall.downloadURL`.
        public let downloadTemplate: String?

        public init?(_ text: String) {
            let lines = text.split(whereSeparator: \.isNewline)
            let fields = lines.first?.split(separator: " ", omittingEmptySubsequences: true) ?? []
            guard lines.count <= 2, fields.count == 2, fields[0].split(separator: "/").count == 2,
                  fields[1].split(separator: ".").count == 3, fields[1].allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
            repository = String(fields[0])
            version = String(fields[1])
            guard lines.count == 2 else {
                downloadTemplate = nil
                return
            }
            let template = String(lines[1])
            let unrendered = template.replacingOccurrences(of: Self.architectureVariable, with: "")
            guard template.hasPrefix("https://"), template.contains(Self.architectureVariable), !unrendered.contains("{"),
                  !unrendered.contains("}"), !unrendered.contains(" ") else { return nil }
            downloadTemplate = template
        }

        public func downloadURL(architecture: String) -> URL? {
            guard let downloadTemplate else { return ServerInstall.downloadURL(version: version, architecture: architecture, repository: repository) }
            return URL(string: downloadTemplate.replacingOccurrences(of: Self.architectureVariable, with: architecture))
        }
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

    /// command is ssh with `line` for the account's login shell, or a `remote.properties` remote's own command running
    /// `script` under `/bin/sh -c`. ssh's port, identity, jump and config options have no meaning for the latter.
    private static func command(_ connection: TerminfoInstall.Connection, ssh: String, remotes: RemoteCommands, line: String,
                                script: String) throws -> [String] {
        guard let prefix = remotes.command(for: connection.destination) else {
            return try TerminfoInstall.sshCommand(connection, ssh: ssh) + [line]
        }
        guard connection == TerminfoInstall.Connection(destination: connection.destination) else {
            throw Failure.sshOptionsForDefinedRemote(connection.destination)
        }
        return prefix + ["/bin/sh", "-c", script]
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
}
