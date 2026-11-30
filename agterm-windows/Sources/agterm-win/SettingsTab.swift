/// SettingsTab is a Settings tab, in the order the window shows them.
enum SettingsTab: String, CaseIterable {
    case general
    case appearance
    case interface
    case notifications
    case agentStatus

    var title: String { self == .agentStatus ? "Agent Status" : rawValue.capitalized }
}
