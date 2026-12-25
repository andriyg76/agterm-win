import Foundation

/// TerminalChoice is how agterm keeps the Windows default-terminal choice it replaces (#908): each of
/// `HKCU\Console\%%Startup`'s DelegationConsole and DelegationTerminal on its own, an absent value kept as absent, so
/// giving the choice back leaves the values exactly as they were. The installer (agterm.iss) keeps the same format.
public enum TerminalChoice {
    /// windowsDecides is Windows' own "Let Windows decide", which Settings writes as a value.
    public static let windowsDecides = "{00000000-0000-0000-0000-000000000000}"
    /// absent is what a saved value holds when the choice had no such value.
    public static let absent = ""
    /// format marks a save in this format; a save without it came from an earlier build, which kept an absent value as
    /// `windowsDecides`.
    public static let format = "2"

    /// saved is what to keep for a choice value that is `current` now.
    public static func saved(_ current: String?) -> String { current ?? absent }

    /// restored is the value to give back for a kept `saved` one, nil to delete it: an absent one, and an earlier build's
    /// `windowsDecides`, which stood for an absent value as often as for Settings' own (the two mean the same to Windows).
    public static func restored(_ saved: String?, format savedFormat: String?) -> String? {
        guard let saved, saved != absent else { return nil }
        if savedFormat != format, saved.caseInsensitiveCompare(windowsDecides) == .orderedSame { return nil }
        return saved
    }
}
