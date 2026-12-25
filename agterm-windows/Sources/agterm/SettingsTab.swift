/// SettingsTab is a Settings tab, in the order the window shows them.
enum SettingsTab: String, CaseIterable {
    case general
    case appearance
    case interface
    case notifications
    case agentStatus
    case keyMapping
    case phones
    case system

    var title: String {
        switch self {
        case .agentStatus: "Agent Status"
        case .keyMapping: "Key Mapping"
        default: rawValue.capitalized
        }
    }
}
