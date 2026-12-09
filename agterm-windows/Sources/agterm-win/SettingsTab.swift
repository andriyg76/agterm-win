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

    var title: String { L10n.t("settings.tab.\(rawValue)") }
}
