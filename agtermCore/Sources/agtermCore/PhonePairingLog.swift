import Foundation

/// PhonePairingLog is the host's `phone-pairing.log` in the state directory: one JSON line per `phone redeem`, what
/// the phone asked and how it ended, so a refusal that only the phone saw over ssh can be read on the host. It holds no
/// key material, only the phone key's fingerprint, and keeps the last `keep` lines.
public struct PhonePairingLog: Sendable {
    public enum Outcome: String, Codable, Sendable {
        case added
        case alreadyAdded = "already-added"
        /// declined is a request the host did not confirm: declined, unanswered or withdrawn.
        case declined
        case refused
    }

    public struct Entry: Codable, Equatable, Sendable {
        /// time is UTC, ISO 8601.
        public var time: String
        public var invite: String
        public var name: String?
        /// key is the phone key's `SHA256:` fingerprint.
        public var key: String?
        public var outcome: Outcome
        public var reason: String?

        public init(time: Date, invite: String, name: String? = nil, key: String? = nil, outcome: Outcome = .refused,
                    reason: String? = nil) {
            self.time = UTCTime.iso8601(time)
            self.invite = String(invite.lowercased().prefix(64))
            self.name = name
            self.key = key
            self.outcome = outcome
            self.reason = reason
        }
    }

    static let keep = 200

    public let file: URL

    public init(file: URL) { self.file = file }

    public init(stateDirectory: String) {
        file = URL(fileURLWithPath: stateDirectory).appendingPathComponent("phone-pairing.log")
    }

    /// standard is the log in the agterm state directory, resolved as `PhonePushBook.standard` resolves its book.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> PhonePairingLog {
        PhonePairingLog(stateDirectory: environment[DebugStateDirectory.environmentKey].flatMap { $0.isEmpty ? nil : $0 }
            ?? ControlResolve.defaultStateDirectory(environment: environment))
    }

    /// readers are where a redeem may have written: `standard`, and the default state directory when `AGTERM_STATE_DIR`
    /// moves it, since sshd runs a phone's redeem without that variable.
    public static func readers(environment: [String: String] = ProcessInfo.processInfo.environment) -> [PhonePairingLog] {
        let moved = standard(environment: environment)
        let plain = PhonePairingLog(stateDirectory: ControlResolve.defaultStateDirectory(environment: environment))
        return moved.file.standardizedFileURL == plain.file.standardizedFileURL ? [moved] : [moved, plain]
    }

    /// fingerprint is `key`'s `SHA256:` fingerprint, as ssh-keygen -l prints it.
    public static func fingerprint(_ key: PhoneKey) -> String {
        "SHA256:" + Data(ZmxSupport.sha256(Array(key.blob))).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// entries are the lines that parse, oldest first; none when the file does not exist.
    public func entries() -> [Entry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    /// last is the newest entry for invite `id` in the first of `logs` that has one.
    public static func last(for id: UUID, in logs: [PhonePairingLog]) -> Entry? {
        let wanted = id.uuidString.lowercased()
        return logs.lazy.compactMap { $0.entries().last { $0.invite == wanted } }.first
    }

    /// append adds `entry` and drops all but the newest `keep` lines, under a lock file every writer shares.
    public func append(_ entry: Entry) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = try encoder.encode(entry)
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lockPath = file.path + ".lock"
        let rewrite: () throws -> Data = {
            let lines = ((try? Data(contentsOf: file)) ?? Data()).split(separator: 0x0A).map { Data($0) } + [line]
            return Data(lines.suffix(Self.keep).joined(separator: [0x0A])) + Data([0x0A])
        }
        #if os(Windows)
        do {
            try WindowsFileReplace.exclusive(lockPath) { try WindowsFileReplace.replace(file, with: try rewrite()) }
        } catch let failure as WindowsFileReplace.Failure {
            throw PhonePushBook.Failure.io(failure.message)
        }
        #else
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PhonePushBook.Failure.io("cannot open \(lockPath)") }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw PhonePushBook.Failure.io("cannot lock \(lockPath)") }
        }
        defer { flock(fd, LOCK_UN) }
        let temporary = dir.appendingPathComponent(".phone-pairing.\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: temporary.path, contents: try rewrite(), attributes: [.posixPermissions: 0o600]) else {
            throw PhonePushBook.Failure.io("cannot write \(temporary.path)")
        }
        guard rename(temporary.path, file.path) == 0 else {
            unlink(temporary.path)
            throw PhonePushBook.Failure.io("cannot replace \(file.path)")
        }
        #endif
    }
}
