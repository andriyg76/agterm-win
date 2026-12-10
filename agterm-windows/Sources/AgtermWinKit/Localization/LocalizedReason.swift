/// LocalizedReason is why something did nothing, worded twice: `english` for a control reply, `text` for the screen.
public struct LocalizedReason: Equatable, Sendable {
    public let english: String
    public let text: String

    public init(key: String, _ arguments: [String: String] = [:]) {
        english = L10n.english(key, arguments)
        text = L10n.t(key, arguments)
    }

    /// verbatim is text that comes already worded, from another host or the system.
    public init(verbatim: String) {
        english = verbatim
        text = verbatim
    }
}
