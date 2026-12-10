import Foundation
import TOMLDecoder

/// agterm-win's `remotes.conf`: strict TOML, one top-level `name = "value"` pair per remote, in menu order.
/// A value with whitespace is a command run as written; `kind:target` names a known way in; anything else, `host:port`
/// included, is an ssh destination.
extension RemoteCommands {
    /// kinds are the `kind:` prefixes a value may start with, each turned into the command it stands for.
    public static let kinds = ["wsl", "docker", "ssh", "plink", "docker-ssh"]

    /// argv is the command `value` stands for, or why it stands for none.
    public static func argv(forValue value: String) -> Result<[String], ValueRefusal> {
        guard !value.isEmpty else { return .failure(.empty) }
        if value.contains(where: \.isWhitespace) {
            guard let words = words(value), !words.isEmpty else { return .failure(.unclosedQuote) }
            return .success(words)
        }
        guard let colon = value.firstIndex(of: ":") else { return .success(ssh(value)) }
        let kind = String(value[..<colon])
        let target = String(value[value.index(after: colon)...])
        guard kinds.contains(kind) else { return isPort(target) ? .success(ssh(value)) : .failure(.unknownKind(kind)) }
        guard !target.isEmpty, !target.hasPrefix("-") else { return .failure(.noTarget(kind)) }
        switch kind {
        case "wsl": return .success(["wsl.exe", "-d", target, "-e"])
        case "docker": return .success(["docker", "exec", "-i", "{tty}", target])
        case "plink": return .success(["plink", "-batch", "{tty}", "-load", target, "{cmd}"])
        case "docker-ssh":
            guard let slash = target.firstIndex(of: "/"), slash != target.startIndex, target.index(after: slash) != target.endIndex else {
                return .failure(.noTarget(kind))
            }
            let host = String(target[..<slash])
            let container = String(target[target.index(after: slash)...])
            return .success(["ssh", "{tty}", host, "docker", "exec", "-i", "{tty}", container, "{cmd}"])
        default: return .success(ssh(target))
        }
    }

    /// ssh reaches `destination`, a trailing `:port` passed as `-p`.
    private static func ssh(_ destination: String) -> [String] {
        if let colon = destination.lastIndex(of: ":"), isPort(String(destination[destination.index(after: colon)...])) {
            return ["ssh", "{tty}", "-p", String(destination[destination.index(after: colon)...]), String(destination[..<colon]), "{cmd}"]
        }
        return ["ssh", "{tty}", destination, "{cmd}"]
    }

    private static func isPort(_ text: String) -> Bool { !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber } }

    public enum ValueRefusal: Error, Equatable, CustomStringConvertible {
        case empty, unclosedQuote, unknownKind(String), noTarget(String)

        public var description: String {
            switch self {
            case .empty: "has no value"
            case .unclosedQuote: "has a command with an unclosed quote"
            case .unknownKind(let kind): "starts with '\(kind):', which is none of \(RemoteCommands.kinds.joined(separator: ", "))"
            case .noTarget(let kind): kind == "docker-ssh" ? "needs docker-ssh:HOST/CONTAINER" : "names no target after '\(kind):'"
            }
        }
    }

    /// parseToml reads `remotes.conf`. A file that is not TOML string pairs defines nothing and says why; a pair with an
    /// unusable name or value is diagnosed and skipped.
    public static func parseToml(_ text: String) -> (commands: RemoteCommands, diagnostics: [KeymapDiagnostic]) {
        let pairs: [String: String]
        do {
            pairs = try TOMLDecoder().decode([String: String].self, from: text)
        } catch {
            return (RemoteCommands(), [KeymapDiagnostic(line: 0, message: "\(fileName) is not TOML `name = \"value\"` pairs: \(error)")])
        }
        let lines = keyLines(text)
        let ordered = pairs.keys.sorted { (lines[$0] ?? .max, $0) < (lines[$1] ?? .max, $1) }
        var entries: [Entry] = []
        var diagnostics: [KeymapDiagnostic] = []
        for name in ordered {
            let line = lines[name] ?? 1
            let value = pairs[name] ?? ""
            guard RemoteSession.isHost(name) else {
                diagnostics.append(KeymapDiagnostic(line: line, message: "'\(name)' is not a usable remote name; skipped"))
                continue
            }
            switch argv(forValue: value) {
            case .success(let argv): entries.append(Entry(name: name, argv: argv, line: line, value: value))
            case .failure(let refusal): diagnostics.append(KeymapDiagnostic(line: line, message: "'\(name)' \(refusal); skipped"))
            }
        }
        return (RemoteCommands(entries: entries), diagnostics)
    }

    /// keyLines finds the line each top-level key starts on; TOML has already accepted the text, so a key is a bare
    /// word or a quoted string before the first `=`.
    private static func keyLines(_ text: String) -> [String: Int] {
        var lines: [String: Int] = [:]
        let physical = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in physical.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let equals = line.firstIndex(of: "="), !line.hasPrefix("#") else { continue }
            var key = line[..<equals].trimmingCharacters(in: .whitespaces)
            if key.count >= 2, let first = key.first, first == "\"" || first == "'", key.last == first {
                key = String(key.dropFirst().dropLast())
                if first == "\"" { key = key.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") }
            }
            if lines[key] == nil { lines[key] = index + 1 }
        }
        return lines
    }

    /// tomlEntry is one `name = value` line: a literal string, which keeps a Windows path's backslashes as written,
    /// unless the value holds a quote or a control character.
    public static func tomlEntry(name: String, value: String) -> String {
        "\(tomlKey(name)) = \(tomlString(value))\n"
    }

    private static func tomlKey(_ name: String) -> String {
        name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? name : tomlString(name)
    }

    private static func tomlString(_ value: String) -> String {
        let literal = !value.contains("'") && !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
        if literal { return "'\(value)'" }
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\t": escaped += "\\t"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7f { escaped += String(format: "\\u%04X", scalar.value) } else { escaped.unicodeScalars.append(scalar) }
            }
        }
        return "\"\(escaped)\""
    }

    static let tomlHeader = """
    # remotes.conf: the remotes agterm reaches, one TOML `name = 'value'` pair per remote, in menu order.
    # A value with spaces is a command, run with `/bin/sh -c SCRIPT` appended ({tty} and {cmd} as before).
    # Otherwise kind:target is a known way in: wsl:DISTRO, docker:CONTAINER, ssh:DESTINATION, plink:SESSION,
    # docker-ssh:HOST/CONTAINER. Anything else, host:port included, is an ssh destination.
    # Single quotes keep backslashes as written. agterm adds lines here only when you add a remote.

    """

    /// tomlTemplate is a new `remotes.conf`: the format in a comment header, then a pair per entry.
    public static func tomlTemplate(_ entries: [(name: String, value: String)]) -> String {
        tomlHeader + entries.map { tomlEntry(name: $0.name, value: $0.value) }.joined()
    }

    /// add appends `name = value` to the `remotes.conf` in `configDirectory`, creating it with its header; it refuses a
    /// name the file already defines or a value no remote can use, and never rewrites the lines already there.
    public static func add(name: String, value: String, configDirectory: URL) throws {
        guard RemoteSession.isHost(name) else { throw AddRefusal("'\(name)' is not a usable remote name") }
        if case .failure(let refusal) = argv(forValue: value) { throw AddRefusal("'\(name)' \(refusal)") }
        let url = configDirectory.appendingPathComponent("remotes.conf")
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !existing.isEmpty, parseToml(existing).commands.names.contains(name) { throw AddRefusal("'\(name)' is already in remotes.conf") }
        let base = existing.isEmpty ? tomlHeader : existing.hasSuffix("\n") ? existing : existing + "\n"
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try Data((base + tomlEntry(name: name, value: value)).utf8).write(to: url, options: .atomic)
    }

    public struct AddRefusal: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }
}
