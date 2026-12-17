import Foundation

/// PhoneRedeemRecord is the line `phone redeem` writes to the host log (`HostLog`) for each use of a pairing code: the
/// invite, the phone's name and key fingerprint, how it ended and, for a refusal, the reason the phone was given; no key
/// material. A waiting `phone pair` and Add Phone read a refusal back from it.
public struct PhoneRedeemRecord: Equatable, Sendable {
    public enum Outcome: String, Sendable {
        case added
        case alreadyAdded = "already-added"
        /// declined is a request the host did not confirm: declined, unanswered or withdrawn.
        case declined
        case refused
    }

    public var invite: String
    public var name: String?
    /// key is the phone key's `SHA256:` fingerprint.
    public var key: String?
    public var outcome: Outcome
    public var reason: String?

    public init(invite: String, name: String? = nil, key: String? = nil, outcome: Outcome = .refused, reason: String? = nil) {
        self.invite = String(invite.lowercased().filter { !$0.isWhitespace }.prefix(64))
        self.name = name
        self.key = key
        self.outcome = outcome
        self.reason = reason
    }

    static let prefix = "phone redeem: "

    /// message is `phone redeem: invite=ID outcome=O name=N key=FP reason=TEXT`; the reason goes last as the one field
    /// that may hold spaces, and the name is `AuthorizedPhones.cleanName`'s, which holds none.
    public var message: String {
        let fields = [("invite", invite), ("outcome", outcome.rawValue), ("name", name ?? ""), ("key", key ?? "")]
        let reason = reason.map { " reason=" + $0.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? ""
        return Self.prefix + fields.map { "\($0)=\($1.isEmpty ? "-" : $1)" }.joined(separator: " ") + reason
    }

    /// init(line:) reads a log line, its time first; nil for any other line.
    public init?(line: String) {
        guard let start = line.range(of: Self.prefix) else { return nil }
        var text = line[start.upperBound...]
        var reason: String?
        if let cut = text.range(of: " reason=") {
            reason = String(text[cut.upperBound...])
            text = text[..<cut.lowerBound]
        }
        var fields: [String: String] = [:]
        for pair in text.split(separator: " ") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[1] != "-" { fields[parts[0]] = parts[1] }
        }
        guard let invite = fields["invite"], let outcome = fields["outcome"].flatMap(Outcome.init(rawValue:)) else { return nil }
        self.init(invite: invite, name: fields["name"], key: fields["key"], outcome: outcome, reason: reason)
    }

    /// last is the newest record for invite `id` among `lines`.
    public static func last(for id: UUID, in lines: [String]) -> PhoneRedeemRecord? {
        let wanted = id.uuidString.lowercased()
        return lines.reversed().lazy.compactMap { PhoneRedeemRecord(line: $0) }.first { $0.invite == wanted }
    }

    /// fingerprint is `key`'s `SHA256:` fingerprint, as ssh-keygen -l prints it.
    public static func fingerprint(_ key: PhoneKey) -> String {
        "SHA256:" + Data(ZmxSupport.sha256(Array(key.blob))).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}
