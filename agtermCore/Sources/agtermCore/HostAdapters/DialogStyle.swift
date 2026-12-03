/// DialogStyle is how a host draws its own short dialogs (confirmations, choices, rename prompts, About): over the
/// window's content in the terminal's theme and font, or as the platform's modal card. Fork delta: only agterm-win reads it.
public enum DialogStyle: String, Codable, Sendable, CaseIterable {
    case classic
    case terminal
}
