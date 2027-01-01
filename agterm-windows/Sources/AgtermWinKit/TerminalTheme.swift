import Foundation
import agtermCore

/// TerminalTheme is a ghostty theme file's colors, the format and names agterm's macOS themes use. A color the file
/// leaves out stays the terminal's default.
public struct TerminalTheme: Equatable, Sendable {
    public var foreground: UInt32?
    public var background: UInt32?
    public var cursor: UInt32?
    public var cursorText: UInt32?
    public var selectionBackground: UInt32?
    public var selectionForeground: UInt32?
    /// palette holds the indices the file sets, of the 256.
    public var palette: [Int: UInt32] = [:]

    public init() {}

    /// parse reads the color keys of `key = value` lines and skips every other line.
    public init(parsing text: String) {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "foreground": foreground = Self.color(value)
            case "background": background = Self.color(value)
            case "cursor-color": cursor = Self.color(value)
            case "cursor-text": cursorText = Self.color(value)
            case "selection-background": selectionBackground = Self.color(value)
            case "selection-foreground": selectionForeground = Self.color(value)
            case "palette":
                let parts = value.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let index = Int(parts[0]), (0..<256).contains(index), let color = Self.color(parts[1]) {
                    palette[index] = color
                }
            default: continue
            }
        }
    }

    /// color is `#rrggbb` or `rrggbb` as 0xRRGGBB.
    static func color(_ value: String) -> UInt32? {
        let hex = value.hasPrefix("#") ? value.dropFirst() : Substring(value)
        guard hex.count == 6 else { return nil }
        return UInt32(hex, radix: 16)
    }
}

/// TerminalThemes finds themes by name: the user's folder first, as ghostty looks in its user themes directory
/// before the bundled one, then the themes agterm-win ships.
public struct TerminalThemes: Sendable {
    public let userDirectory: URL
    public let bundledDirectory: URL?

    public init(userDirectory: URL, bundledDirectory: URL?) {
        self.userDirectory = userDirectory
        self.bundledDirectory = bundledDirectory
    }

    /// catalog lists every name either folder holds once, in agtermCore's order.
    public var catalog: ThemeCatalog {
        let names = [userDirectory.path, bundledDirectory?.path].compactMap { $0 }.flatMap(ThemeCatalog.names(in:))
        return ThemeCatalog(names: Array(Set(names.filter { $0 != "LICENSE" && !$0.hasPrefix(".") })))
    }

    /// theme reads `name`; nil when no folder has it, which leaves the terminal on its defaults.
    public func theme(named name: String) -> TerminalTheme? {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else { return nil }
        for directory in [userDirectory, bundledDirectory].compactMap({ $0 }) {
            if let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) {
                return TerminalTheme(parsing: text)
            }
        }
        return nil
    }
}

/// Appearance is what the settings choose for every terminal: a theme, or a light and a dark one that follow Windows'
/// app mode, and the font.
public struct Appearance: Codable, Equatable, Sendable {
    /// theme is the light, or only, theme; nil is the built-in colors.
    public var theme: String?
    /// darkTheme is used in dark mode while `followsSystem`.
    public var darkTheme: String?
    public var followsSystem = false
    /// alwaysDark keeps the terminal, title bar, frame and sidebar footer dark under a light theme, drawing the terminal
    /// with `darkTheme` (the built-in colors without one); menus, the sidebar, cards and palettes keep the light theme.
    public var alwaysDark = false
    /// fontFamily nil is Cascadia Mono, then Consolas.
    public var fontFamily: String?
    /// sidebarFontSize and interfaceFontSize are macOS's `AppSettings` fields of the same names, nil for 13: the sidebar's
    /// text, and the palettes'. Read them through the effective sizes.
    public var sidebarFontSize: Double?
    public var interfaceFontSize: Double?
    /// cursorStyle and cursorBlink are macOS's `AppSettings` fields of the same names: an `AppSettings.CursorStyle` raw
    /// value, and ghostty's three-state blink. nil each is Default, which leaves ghostty.conf, then the block that blinks,
    /// in charge. Read them through `cursor(config:)`.
    public var cursorStyle: String?
    public var cursorBlink: Bool?
    /// inactivePaneMuteStrength is macOS's `AppSettings` field of the same name, 0...10 with 0 off: how strongly the
    /// unfocused pane of a split, and the panes behind a floating overlay, fade toward their background. nil is 5; read it
    /// through `effectiveInactivePaneMuteStrength`.
    public var inactivePaneMuteStrength: Int?
    /// sidebarBackgroundShift is macOS's Sidebar Tint, `AppSettings.sidebarBackgroundShift`: 0...10, how much lighter
    /// (below 5) or darker (above 5) the sidebar is than its usual color; nil is 5, no change. Read it through
    /// `effectiveSidebarBackgroundShift`.
    public var sidebarBackgroundShift: Int?
    /// sidebarWorkspaceWeight is macOS's Workspace name weight, a raw `SidebarWorkspaceWeight`; nil is medium.
    public var sidebarWorkspaceWeight: String?

    public init(theme: String? = nil, darkTheme: String? = nil, followsSystem: Bool = false, alwaysDark: Bool = false,
                fontFamily: String? = nil, sidebarFontSize: Double? = nil, interfaceFontSize: Double? = nil,
                cursorStyle: String? = nil, cursorBlink: Bool? = nil, inactivePaneMuteStrength: Int? = nil,
                sidebarBackgroundShift: Int? = nil, sidebarWorkspaceWeight: String? = nil) {
        self.theme = theme
        self.darkTheme = darkTheme
        self.followsSystem = followsSystem
        self.alwaysDark = alwaysDark
        self.fontFamily = fontFamily
        self.sidebarFontSize = sidebarFontSize
        self.interfaceFontSize = interfaceFontSize
        self.cursorStyle = cursorStyle
        self.cursorBlink = cursorBlink
        self.inactivePaneMuteStrength = inactivePaneMuteStrength
        self.sidebarBackgroundShift = sidebarBackgroundShift
        self.sidebarWorkspaceWeight = sidebarWorkspaceWeight
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        theme = try container.decodeIfPresent(String.self, forKey: .theme)
        darkTheme = try container.decodeIfPresent(String.self, forKey: .darkTheme)
        followsSystem = try container.decodeIfPresent(Bool.self, forKey: .followsSystem) ?? false
        alwaysDark = try container.decodeIfPresent(Bool.self, forKey: .alwaysDark) ?? false
        fontFamily = try container.decodeIfPresent(String.self, forKey: .fontFamily)
        sidebarFontSize = try container.decodeIfPresent(Double.self, forKey: .sidebarFontSize)
        interfaceFontSize = try container.decodeIfPresent(Double.self, forKey: .interfaceFontSize)
        cursorStyle = try container.decodeIfPresent(String.self, forKey: .cursorStyle)
        cursorBlink = try container.decodeIfPresent(Bool.self, forKey: .cursorBlink)
        inactivePaneMuteStrength = try container.decodeIfPresent(Int.self, forKey: .inactivePaneMuteStrength)
        sidebarBackgroundShift = try container.decodeIfPresent(Int.self, forKey: .sidebarBackgroundShift)
        sidebarWorkspaceWeight = try container.decodeIfPresent(String.self, forKey: .sidebarWorkspaceWeight)
    }

    public var effectiveSidebarFontSize: Double {
        AppSettings.clampSidebarFontSize(sidebarFontSize ?? AppSettings.defaultSidebarFontSize)
    }

    public var effectiveInterfaceFontSize: Double {
        AppSettings.clampInterfaceFontSize(interfaceFontSize ?? AppSettings.defaultInterfaceFontSize)
    }

    /// effectiveInactivePaneMuteStrength is the mute Settings shows, the default for nil and clamped to 0...10.
    public var effectiveInactivePaneMuteStrength: Int {
        min(10, max(0, inactivePaneMuteStrength ?? AppSettings.defaultInactivePaneMuteStrength))
    }

    /// effectiveSidebarBackgroundShift is the Sidebar Tint Settings shows, the default for nil and clamped to 0...10.
    public var effectiveSidebarBackgroundShift: Int {
        min(10, max(0, sidebarBackgroundShift ?? AppSettings.defaultSidebarBackgroundShift))
    }

    /// effectiveSidebarWorkspaceWeight is the weight workspace names draw in: medium for nil or an unknown name.
    public var effectiveSidebarWorkspaceWeight: SidebarWorkspaceWeight {
        AppSettings(sidebarWorkspaceWeight: sidebarWorkspaceWeight).effectiveSidebarWorkspaceWeight
    }

    /// sidebarShiftLabel names a Sidebar Tint as a Mac's slider does: None at 5, else the way and how far from it.
    public static func sidebarShiftLabel(_ strength: Int) -> String {
        let offset = min(10, max(0, strength)) - AppSettings.defaultSidebarBackgroundShift
        if offset == 0 { return L10n.t("value.sidebarTint.none") }
        return offset < 0 ? L10n.t("value.sidebarTint.lighter", ["steps": "\(-offset)"]) : L10n.t("value.sidebarTint.darker", ["steps": "\(offset)"])
    }

    /// effectiveCursorStyle is the Cursor shape Settings shows: nil for Default, and for a shape this version does not offer.
    public var effectiveCursorStyle: AppSettings.CursorStyle? {
        AppSettings(cursorStyle: cursorStyle).effectiveCursorStyle
    }

    /// cursor is the cursor every terminal starts with: these choices over ghostty.conf's `cursor-style` and
    /// `cursor-style-blink`, as a Mac's settings conf loads after it (agtermCore `TerminalCursorConfig`).
    public func cursor(config: GhosttyConfig) -> TerminalCursorConfig {
        TerminalCursorConfig.resolve(settings: AppSettings(cursorStyle: cursorStyle, cursorBlink: cursorBlink),
                                     configStyle: config.cursorStyle, configBlink: config.cursorBlink)
    }

    /// stored is what Settings keeps for a size it shows, nil for the default.
    public static func stored(fontSize: Double, default defaultSize: Double) -> Double? {
        fontSize == defaultSize ? nil : fontSize
    }

    /// activeTheme is the theme on screen in the given app mode.
    public func activeTheme(dark: Bool) -> String? {
        followsSystem && dark ? darkTheme ?? theme : theme
    }

    /// keepsTerminalDark is true when Always dark replaces a light selected theme in the terminal and title bar.
    public func keepsTerminalDark(selectedIsDark: Bool) -> Bool { alwaysDark && !selectedIsDark }

    public enum Refusal: Error, Equatable, CustomStringConvertible {
        case both
        case unknown(String)

        public var description: String {
            switch self {
            case .both: "theme.set takes either a name or --light, not both"
            case .unknown(let name): "unknown theme: \(name)"
            }
        }
    }

    /// setting applies `theme.set`'s arguments as the macOS app does: a name or --light sets the light slot (none resets
    /// to the built-in colors), --dark sets the dark one and follows the system while both are set, `--dark none` stops
    /// following.
    public func setting(name: String?, light: String?, dark: String?, catalog: ThemeCatalog) -> Result<Appearance, Refusal> {
        let name = ThemeCatalog.resolvedName(name), light = ThemeCatalog.resolvedName(light), dark = ThemeCatalog.resolvedName(dark)
        if name != nil, light != nil { return .failure(.both) }
        let lightSlot = name ?? light
        let clearDark = dark?.lowercased() == "none"
        for theme in [lightSlot, clearDark ? nil : dark].compactMap({ $0 }) where !catalog.contains(name: theme) {
            return .failure(.unknown(theme))
        }
        var next = self
        if clearDark {
            next.darkTheme = nil
            next.followsSystem = false
            if lightSlot != nil { next.theme = lightSlot }
        } else if let dark {
            if let lightSlot { next.theme = lightSlot }
            next.darkTheme = dark
            next.followsSystem = true
        } else {
            next.theme = lightSlot
        }
        return .success(next)
    }
}

extension TerminalTheme {
    /// builtInBackground is what `nt_set_theme` draws without a theme's background; `ChromePalette`'s darker one is the
    /// chrome's.
    static let builtInBackground: UInt32 = 0x1E1E1E

    /// phoneLook is the terminal drawn with `theme`, nil for the built-in colors, and `cursor`, as a phone takes it (a Mac's
    /// `GhosttyApp.presentationAppearance`, whose cursor is the resolved `cursor-style` and `cursor-style-blink`, nil while
    /// no layer sets the blink). A palette slot the theme leaves out goes empty, so the phone keeps the libghostty-vt
    /// default this terminal draws there too. `sidebar` is the sidebar's color as drawn, which a phone's pages take as
    /// `--agterm-sidebar-background` (upstream #1501).
    public static func phoneLook(_ theme: TerminalTheme?, cursor: TerminalCursorConfig = TerminalCursorConfig(),
                                 sidebar: UInt32? = nil) -> PresentationAppearance {
        PresentationAppearance(foreground: PageTheme.hex(theme?.foreground ?? ChromePalette.defaultForeground),
                               background: PageTheme.hex(theme?.background ?? builtInBackground),
                               sidebarBackground: sidebar.map(PageTheme.hex), cursor: theme?.cursor.map(PageTheme.hex), palette: PageTheme.palette(theme),
                               cursorStyle: cursor.shape.rawValue, cursorBlink: cursor.blink)
    }
}
