import AgtermWinKit

/// SettingsTab is a Settings tab, in the order the window shows them.
enum SettingsTab: String, CaseIterable {
    case general
    case appearance
    case interface
    case language
    case notifications
    case agentStatus
    case keyMapping
    case phones
    /// ssh is ssh:// links and the Windows SSH agent (#909), apart from System's Windows-wide choices
    case ssh
    case system

    var title: String { L10n.t("settings.tab.\(rawValue)") }
}
