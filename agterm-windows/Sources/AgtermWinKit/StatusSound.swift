import agtermCore

/// StatusSound resolves a `session.status --sound` name to a Windows system sound alias for `PlaySound`.
/// Windows has none of the macOS sounds, so each macOS name plays the closest Windows one.
public enum StatusSound {
    /// names are the Windows sounds Settings offers and the `unknown sound` refusal lists, with their aliases.
    public static let names: [(name: String, alias: String)] = [
        ("Asterisk", "SystemAsterisk"), ("Exclamation", "SystemExclamation"), ("Hand", "SystemHand"),
        ("Question", "SystemQuestion"), ("Notification", "Notification.Default"), ("Reminder", "Notification.Reminder"),
        ("Mail", "Notification.Mail"), ("Message", "Notification.IM"),
    ]

    public static let defaultAlias = ".Default"

    /// label is how Settings shows a sound's stored `name`, which stays English on disk and on the CLI.
    public static func label(_ name: String) -> String {
        names.contains { $0.name == name } ? L10n.t("sound.status.\(name.lowercased())") : name
    }

    /// macNames maps each macOS system sound to a Windows sound name.
    public static let macNames: [String: String] = [
        "Basso": "Hand", "Blow": "Notification", "Bottle": "Message", "Frog": "Question", "Funk": "Exclamation",
        "Glass": "Notification", "Hero": "Reminder", "Morse": "Message", "Ping": "Asterisk", "Pop": "Message",
        "Purr": "Reminder", "Sosumi": "Exclamation", "Submarine": "Mail", "Tink": "Asterisk",
    ]

    /// alias is nil for a name that is neither `default`, `beep`, a Windows name nor a macOS one.
    public static func alias(for name: String) -> String? {
        if name == "default" || name == "beep" { return defaultAlias }
        let windows = macNames[name] ?? name
        return names.first { $0.name == windows }?.alias
    }

    public static func refusal(_ name: String) -> String {
        "unknown sound: \(name) (use 'default', 'beep', or one of: \(names.map(\.name).joined(separator: ", ")); "
            + "macOS sound names play the closest of these)"
    }

    /// played is the sound a status update plays: its own, else the blocked sound on a transition into blocked.
    public static func played(_ update: ControlSessionStatusUpdate, wasBlocked: Bool, blockedDefault: String?) -> String? {
        update.status.effectiveSound(perCall: update.sound, blockedDefault: wasBlocked ? nil : blockedDefault)
    }
}
