/// SettingsTab is a Settings tab, in the order the window shows them.
enum SettingsTab: String, CaseIterable {
    case general
    case appearance
    case interface
    case notifications
    case agentStatus
    case keyMapping
    case phones
    /// ssh is ssh:// links and the Windows SSH agent (#909), apart from System's Windows-wide choices
    case ssh
    case system

    var title: String {
        switch self {
        case .agentStatus: "Agent Status"
        case .keyMapping: "Key Mapping"
        case .ssh: "SSH"
        default: rawValue.capitalized
        }
    }
}
