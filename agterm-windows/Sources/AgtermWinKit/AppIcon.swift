import agtermCore

extension AppIconColor {
    /// installed is the color the installer chose, written to `{app}\icon` beside agterm-win.exe; nil without one.
    public static func installed(_ text: String?) -> AppIconColor? {
        guard let word = text?.split(whereSeparator: \.isWhitespace).first else { return nil }
        return AppIconColor(rawValue: word.lowercased())
    }

    /// group is the exe's RT_GROUP_ICON holding this color, in case order from 1 (make-icon.py).
    public var group: Int32 { Int32(Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    /// displayName is how Settings names the color.
    public var displayName: String {
        switch self {
        case .indigo: "Indigo"
        case .emerald: "Emerald"
        case .blue: "Blue (original)"
        case .terracotta: "Terracotta"
        case .red: "Red"
        case .crimson: "Crimson"
        case .navy: "Navy"
        case .ocean: "Ocean"
        case .lime: "Lime"
        }
    }
}
