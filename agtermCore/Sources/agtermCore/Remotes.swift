import Foundation

/// RemoteHostKind is what a remote's sshd runs the commands agterm sends with: a POSIX login shell, or Windows
/// OpenSSH's default `cmd.exe /c`.
public enum RemoteHostKind: String, Equatable, Sendable {
    case unix
    case windows

    /// tagPrefix starts the optional word after a `remotes.conf` destination that names its kind.
    public static let tagPrefix = "os="

    init?(tag: String) {
        switch tag.lowercased() {
        case "unix", "linux", "macos": self = .unix
        case "windows": self = .windows
        default: return nil
        }
    }
}

/// RemoteEntry is one `destination [os=unix|windows] [label...]` line of `remotes.conf`. The destination is the entry's
/// identity; the label equals it when the line gives none.
public struct RemoteEntry: Equatable, Sendable {
    public let destination: String
    public let label: String
    public let line: Int
    public let kind: RemoteHostKind

    public init(destination: String, label: String, line: Int, kind: RemoteHostKind = .unix) {
        self.destination = destination
        self.label = label
        self.line = line
        self.kind = kind
    }
}

/// Remotes is the parsed `remotes.conf`, entries in file order.
public struct Remotes: Equatable, Sendable {
    public let entries: [RemoteEntry]

    public init(entries: [RemoteEntry] = []) {
        self.entries = entries
    }
}

/// RemotesFile reads `remotes.conf` from disk.
public enum RemotesFile {
    /// load parses the file at `url`. A missing file is an empty list; one that exists and cannot be read
    /// throws, so it is never mistaken for "no remotes".
    public static func load(at url: URL) throws -> (remotes: Remotes, diagnostics: [KeymapDiagnostic]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (Remotes(), []) }
        return parseRemotesConf(try String(contentsOf: url, encoding: .utf8))
    }
}

/// parseRemotesConf reads `remotes.conf`. Only a whole-line `#` is a comment: the rest of a line after
/// the destination and an optional `os=` word is the label verbatim. A bad line is diagnosed and skipped; later lines
/// still parse.
public func parseRemotesConf(_ text: String) -> (remotes: Remotes, diagnostics: [KeymapDiagnostic]) {
    var entries: [RemoteEntry] = []
    var seen: Set<String> = []
    var diagnostics: [KeymapDiagnostic] = []

    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    for (index, rawLine) in normalized.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let lineNumber = index + 1
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }

        let destination = String(line.prefix(while: { !$0.isWhitespace }))
        guard RemoteSession.isHost(destination) else {
            diagnostics.append(KeymapDiagnostic(line: lineNumber, message: "invalid destination; remote skipped"))
            continue
        }
        var rest = line.dropFirst(destination.count).trimmingCharacters(in: .whitespaces)
        var kind = RemoteHostKind.unix
        if rest.hasPrefix(RemoteHostKind.tagPrefix) {
            let tag = String(rest.prefix(while: { !$0.isWhitespace }))
            guard let tagged = RemoteHostKind(tag: String(tag.dropFirst(RemoteHostKind.tagPrefix.count))) else {
                diagnostics.append(KeymapDiagnostic(
                    line: lineNumber, message: "'\(tag)' for '\(destination)' is not os=unix or os=windows; remote skipped"))
                continue
            }
            kind = tagged
            rest = rest.dropFirst(tag.count).trimmingCharacters(in: .whitespaces)
        }
        guard !rest.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7f }) else {
            diagnostics.append(KeymapDiagnostic(
                line: lineNumber, message: "label for '\(destination)' has control characters; remote skipped"))
            continue
        }
        guard seen.insert(destination).inserted else {
            diagnostics.append(KeymapDiagnostic(
                line: lineNumber, message: "remote '\(destination)' is already defined; remote skipped"))
            continue
        }
        entries.append(RemoteEntry(destination: destination, label: rest.isEmpty ? destination : rest, line: lineNumber,
                                   kind: kind))
    }
    return (Remotes(entries: entries), diagnostics)
}
