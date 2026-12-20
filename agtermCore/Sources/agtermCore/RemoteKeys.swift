import Foundation

/// SSHPublicKey is a public key line a user hands `remote key add`: `TYPE BASE64 [comment]`, with no options.
public struct SSHPublicKey: Equatable, Sendable {
    static let types: Set<String> = ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384",
                                     "ecdsa-sha2-nistp521", "sk-ssh-ed25519@openssh.com",
                                     "sk-ecdsa-sha2-nistp256@openssh.com"]

    public let type: String
    public let blob: Data
    public let comment: String

    public static func parse(_ text: String) throws -> SSHPublicKey {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.contains(where: \.isNewline) else { throw RemoteKeys.Failure.notOneKey }
        let fields = line.split(maxSplits: 2, whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count >= 2, types.contains(fields[0]) else { throw RemoteKeys.Failure.notOneKey }
        guard let blob = Data(base64Encoded: fields[1]) else { throw RemoteKeys.Failure.malformed }
        guard isValid(blob, type: fields[0]) else { throw RemoteKeys.Failure.malformed }
        return SSHPublicKey(type: fields[0], blob: blob, comment: fields.count == 3 ? fields[2] : "")
    }

    // every field the type's wire form has and nothing after it, so a truncated key is not reported as installed
    static func isValid(_ blob: Data, type: String) -> Bool {
        var reader = SSHWireReader(blob)
        guard reader.string() == Data(type.utf8) else { return false }
        let ecdsaCurve = type.wholeMatch(of: /(?:sk-)?ecdsa-sha2-(nistp\d+)(?:@openssh\.com)?/).map { String($0.1) }
        switch type {
        case "ssh-ed25519", "sk-ssh-ed25519@openssh.com":
            guard reader.string()?.count == 32 else { return false }
        case "ssh-rsa":
            guard let exponent = reader.string(), !exponent.isEmpty, let modulus = reader.string(), modulus.count >= 128 else { return false }
        default:
            guard let curve = ecdsaCurve, reader.string() == Data(curve.utf8), let point = reader.string(),
                  point.count > 1, point.first == 0x04 else { return false }
        }
        if type.hasPrefix("sk-") { guard reader.string() != nil else { return false } }
        return reader.atEnd
    }
}

/// RemoteKey is one key agterm installed so a client reaches this Windows host as an agterm remote (#753).
public struct RemoteKey: Equatable, Sendable, Identifiable {
    public let id: UUID
    /// added is the local calendar day the key was added, as `yyyy-mm-dd`.
    public let added: String
    public let name: String
    public let type: String
    /// shim is the agterm-sh.exe the key's forced command runs.
    public let shim: String
    /// command is the forced command as sshd hands it to its DefaultShell.
    public let command: String
}

/// RemoteKeys adds, lists and removes the keys whose forced command is agterm-sh, in the `authorized_keys` file
/// `AuthorizedPhones` edits, under its lock and with its rule that every other line keeps its bytes. A line is
/// `<phone options>,command="<shim for DefaultShell>" TYPE KEY agterm-remote:<uuid>:<yyyy-mm-dd>:<name>`: sshd runs a
/// forced command with DefaultShell, so it is written as `ForcedShell` reads it, as a pairing invite's is (#752).
/// OpenSSH for Windows hands every session on one connection the first session's command, so such a key serves only a
/// client that opens a connection per command, as agterm-win does; a phone or a Mac needs sshd's DefaultShell.
public struct RemoteKeys: Sendable {
    static let marker = "agterm-remote"

    public enum Failure: Error, Equatable {
        case notOneKey
        case malformed
        case keyAddedElsewhere
        case shim(String)
        case shell(String)

        public var message: String {
            switch self {
            case .notOneKey: "expected one public key line: type, key and an optional comment, with no options"
            case .malformed: "the key does not decode as the type it names"
            case .keyAddedElsewhere: "this key is already in authorized_keys on a line agterm did not write, and sshd reads "
                + "only the first line of a key, so it was not added"
            case .shim(let path): "cannot use \(path) as the key's command: it must be an agterm-sh.exe outside WindowsApps, "
                + "named by an absolute path with no quote or percent sign"
            case .shell(let program): "sshd runs a key's command with \(program) (OpenSSH DefaultShell), which agterm cannot "
                + "write the command for; set DefaultShell to cmd.exe, PowerShell or agterm-sh.exe"
            }
        }
    }

    public enum Addition: Equatable, Sendable {
        case added(RemoteKey)
        case alreadyAdded(RemoteKey)
    }

    let store: AuthorizedPhones

    public init(file: URL) { store = AuthorizedPhones(file: file) }

    public var file: URL { store.file }

    public func list() throws -> [RemoteKey] {
        guard let target = try store.resolve(creating: false) else { return [] }
        return Self.keys(AuthorizedKeysLines(try store.read(target)?.bytes ?? Data())).map(\.key)
    }

    /// add appends `key` with `shim` as its command, written for `shell` (sshd's DefaultShell when nil), which runs it;
    /// a key agterm already installed keeps its line.
    public func add(_ key: SSHPublicKey, name: String, shim: String, shell: ForcedShell? = nil, now: Date = Date()) throws -> Addition {
        guard Self.usable(shim) else { throw Failure.shim(shim) }
        let shell = shell ?? .configured
        guard let command = Self.command(shim, shell: shell) else {
            if case .unsupported(let program) = shell { throw Failure.shell(program) }
            throw Failure.shim(shim)
        }
        let cleaned = AuthorizedPhones.cleanName(name)
        guard let target = try store.resolve(creating: true) else { throw AuthorizedPhones.Failure.io("cannot create \(file.path)") }
        return try store.locked(target) {
            let current = try store.read(target)
            var lines = AuthorizedKeysLines(current?.bytes ?? Data())
            let ours = Self.keys(lines).filter { $0.blob == key.blob }
            if lines.entries(with: key.blob).count > ours.count { throw Failure.keyAddedElsewhere }
            if let installed = ours.first { return .alreadyAdded(installed.key) }
            let entry = RemoteKey(id: UUID(), added: AuthorizedPhones.day(now), name: cleaned.isEmpty ? "remote" : cleaned,
                                  type: key.type, shim: shim, command: command)
            lines.append(Data(Self.line(entry, blob: key.blob).utf8))
            try store.write(lines.bytes, to: target, mode: current?.mode ?? 0o600)
            return .added(entry)
        }
    }

    /// remove deletes the line agterm wrote for key `id`; nil when there is none.
    public func remove(_ id: UUID) throws -> RemoteKey? {
        guard let target = try store.resolve(creating: false) else { return nil }
        return try store.locked(target) {
            guard let current = try store.read(target) else { return nil }
            var lines = AuthorizedKeysLines(current.bytes)
            guard let found = Self.keys(lines).first(where: { $0.key.id == id }) else { return nil }
            lines.remove([found.index])
            try store.write(lines.bytes, to: target, mode: current.mode)
            return found.key
        }
    }

    public static func line(_ key: RemoteKey, blob: Data) -> String {
        "\(optionsPrefix)\(key.command.replacingOccurrences(of: "\"", with: "\\\""))\" \(key.type) \(blob.base64EncodedString()) "
            + "\(marker):\(key.id.uuidString.lowercased()):\(key.added):\(key.name)"
    }

    // the phone's options, so a remote window's pty and loopback forwards work as a phone's do
    static let optionsPrefix = AuthorizedPhones.options + ",command=\""

    /// command is `shim` as `shell` runs it with `-c`; `usable` already keeps quotes and percent signs out of the path.
    static func command(_ shim: String, shell: ForcedShell) -> String? {
        switch shell {
        case .cmd: "\"\(shim)\""
        case .powershell: "& '\(shim)'"
        case .posix: "'\(shim)'"
        case .unsupported: nil
        }
    }

    // the path back out of a command `command` wrote
    private static func shim(in command: String) -> String? {
        for pattern in [/"([^"]+)"/, /& '([^']+)'/, /'([^']+)'/] {
            if let match = command.wholeMatch(of: pattern) { return String(match.1) }
        }
        return nil
    }

    /// usable is whether `shim` can be written into the command: an absolute drive path to agterm-sh.exe that stays put
    /// across updates, which a versioned WindowsApps package folder does not.
    static func usable(_ shim: String) -> Bool {
        guard shim.wholeMatch(of: /[A-Za-z]:\\[^"%'\n\r]+/) != nil else { return false }
        let lowered = shim.lowercased()
        return lowered.hasSuffix(#"\agterm-sh.exe"#) && !lowered.contains(#"\windowsapps\"#)
    }

    private static func keys(_ lines: AuthorizedKeysLines) -> [(index: Int, blob: Data, key: RemoteKey)] {
        lines.entries.compactMap { entry in
            parse(lines.text(at: entry.index)).map { (entry.index, entry.blob, $0) }
        }
    }

    // only the exact shape add writes, so a foreign line that merely carries the marker stays foreign
    private static func parse(_ line: String) -> RemoteKey? {
        let fields = AuthorizedKeysLines.fields(line)
        guard fields.count == 4, fields[0].hasPrefix(optionsPrefix), fields[0].hasSuffix("\""),
              fields[0].count > optionsPrefix.count + 1, SSHPublicKey.types.contains(fields[1])
        else { return nil }
        let command = String(fields[0].dropFirst(optionsPrefix.count).dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        guard let shim = shim(in: command) else { return nil }
        let parts = fields[3].split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard usable(shim), parts.count == 4, parts[0] == marker, let id = UUID(uuidString: parts[1]),
              parts[2].wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil, !parts[3].isEmpty else { return nil }
        return RemoteKey(id: id, added: parts[2], name: parts[3], type: fields[1], shim: shim, command: command)
    }
}

extension AuthorizedKeysLines {
    func text(at index: Int) -> String { String(decoding: lines[index], as: UTF8.self) }
}
