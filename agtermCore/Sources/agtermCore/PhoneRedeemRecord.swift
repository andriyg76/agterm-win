import Foundation

/// PhoneRedeemRecord is the line `phone redeem` writes to the host log (`HostLog`) for each use of a pairing code: the
/// invite, the phone's name and key fingerprint, how it ended, the code's deadline and the time this host checked it
/// against, and for a refusal the reason the phone was given; no key material. A waiting `phone pair` and Add Phone read a refusal back from it.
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
    /// expires is the code's deadline and checked the host's clock at the redeem, so a code refused because a clock
    /// is off can be told from one that really expired (#760).
    public var expires: Date?
    public var checked: Date?

    public init(invite: String, name: String? = nil, key: String? = nil, outcome: Outcome = .refused, reason: String? = nil) {
        self.invite = String(invite.lowercased().filter { !$0.isWhitespace }.prefix(64))
        self.name = name
        self.key = key
        self.outcome = outcome
        self.reason = reason
    }

    static let prefix = "phone redeem: "

    /// message is `phone redeem: invite=ID outcome=O name=N key=FP expires=T checked=T reason=TEXT`, times in UTC ISO 8601;
    /// the reason goes last as the one field that may hold spaces, and the name is `AuthorizedPhones.cleanName`'s, which
    /// holds none.
    public var message: String {
        let time = { (date: Date?) in date.map { $0.formatted(.iso8601) } ?? "" }
        let fields = [("invite", invite), ("outcome", outcome.rawValue), ("name", name ?? ""), ("key", key ?? ""),
                      ("expires", time(expires)), ("checked", time(checked))]
        let reason = reason.map { " reason=" + $0.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? ""
        return Self.prefix + fields.map { "\($0)=\($1.isEmpty ? "-" : $1)" }.joined(separator: " ") + reason
    }

    /// fingerprint is `key`'s `SHA256:` fingerprint, as ssh-keygen -l prints it.
    public static func fingerprint(_ key: PhoneKey) -> String {
        "SHA256:" + Data(ZmxSupport.sha256(Array(key.blob))).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}
