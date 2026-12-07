/// AppIconColor is the app icon's tile color. Fork delta: only agterm-win reads it; macOS renders its adaptive icon.
public enum AppIconColor: String, Codable, Sendable, CaseIterable {
    case indigo
    case emerald
    /// blue is the icon as macOS draws it.
    case blue
    /// Linux distributions' brand colors (#458): Ubuntu, Red Hat, Debian, Fedora, Alpine, Linux Mint.
    case terracotta, red, crimson, navy, ocean, lime
}
