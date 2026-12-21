/// PhonePairingHost is the host Pair Phone pairs a phone with: this computer, or the agterm-server a server window shows.
/// The pairing is the host's, not the window's (#848), so the menu item names the host and a first step says what the
/// phone can open from then on, before any code is made.
public enum PhonePairingHost: Equatable, Sendable {
    /// local is this computer, `noun` being what the host calls it ("PC", "Mac").
    case local(noun: String)
    /// server is an agterm-server, by the name its window shows.
    case server(String)

    public static let thisPC = PhonePairingHost.local(noun: "PC")

    /// name is the host in the pairing's sentences: "this PC" or "agterm-server on <server>".
    public var name: String {
        switch self {
        case .local(let noun): "this \(noun)"
        case .server(let server): "agterm-server on \(server)"
        }
    }

    /// menuTitle is Pair Phone's menu item and palette entry, which name the host rather than the window.
    public var menuTitle: String {
        switch self {
        case .local(let noun): "Pair Phone with This \(noun)\u{2026}"
        case .server(let server): "Pair Phone with \(server)\u{2026}"
        }
    }

    /// introductionTitle and introductionMessage are the pairing's first step: what the phone is paired with, what it
    /// can open from then on and how the pairing ends; the host offers Continue and Cancel under them.
    public var introductionTitle: String { "Pair a phone with \(name)" }

    public var introductionMessage: String {
        let reach: String, ends: String
        switch self {
        case .local(let noun):
            reach = "Once paired, the phone can open every session and window this \(noun) shows to other hosts, now and later, not only the ones in this window."
            ends = "The pairing stays until you remove the phone in Settings \u{25B8} Phones."
        case .server(let server):
            reach = """
                Once paired, the phone can open every session and window that agterm-server shows to other hosts, now and later, not only the ones in this window.
                The pairing is with the server, so it does not reach this computer's own sessions, and pairing this computer does not reach the server's.
                """
            ends = "The pairing stays until you remove the phone with agtermctl phone on \(server)."
        }
        return "The phone is paired with \(name), not with this window.\n\(reach)\n\(ends)"
    }
}
