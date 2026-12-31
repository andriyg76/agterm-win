import agtermCore

extension AppIconColor {
    /// installed is the color the installer chose, written to `{app}\icon` beside agterm.exe; nil without one.
    public static func installed(_ text: String?) -> AppIconColor? {
        guard let word = text?.split(whereSeparator: \.isWhitespace).first else { return nil }
        return AppIconColor(rawValue: word.lowercased())
    }

    /// group is the exe's RT_GROUP_ICON holding this color, in case order from 1 (make-icon.py).
    public var group: Int32 { Int32(Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    /// displayName is how Settings names the color.
    public var displayName: String {
        switch self {
        case .indigo: L10n.t("menu.appIcon.indigo")
        case .emerald: L10n.t("menu.appIcon.emerald")
        case .blue: L10n.t("menu.appIcon.blue")
        case .terracotta: L10n.t("menu.appIcon.terracotta")
        case .red: L10n.t("menu.appIcon.red")
        case .crimson: L10n.t("menu.appIcon.crimson")
        case .navy: L10n.t("menu.appIcon.navy")
        case .ocean: L10n.t("menu.appIcon.ocean")
        case .lime: L10n.t("menu.appIcon.lime")
        }
    }
}
