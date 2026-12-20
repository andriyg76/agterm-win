import Foundation
import agtermCore

/// GhosttyConfig is what agterm-win's terminal takes from the Ghostty config files: the global
/// `~/.config/ghostty/config` when Settings ▸ General folds it in, then `<config dir>/ghostty.conf`, each overriding the
/// one before, as on macOS. agterm-win draws its own terminal, so only the theme, font, color, cursor and `progress-style`
/// keys apply; any other key is reported. Settings win where they choose something (`TerminalAppearance`).
public struct GhosttyConfig: Equatable, Sendable {
    public var theme: String?
    public var fontFamily: String?
    public var fontPoints: Float?
    /// progressStyle is `progress-style`: while false, programs' OSC 9;4 reports are dropped, as on macOS.
    public var progressStyle = true
    /// cursorStyle and cursorBlink are `cursor-style` and `cursor-style-blink`, nil while the files set none (an empty
    /// value resets either, as in ghostty); Settings ▸ Appearance layers its cursor over them (`Appearance.cursor`).
    public var cursorStyle: TerminalCursorConfig.Shape?
    public var cursorBlink: Bool?
    /// colors are the color keys the files set, drawn over the theme's.
    public var colors = TerminalTheme()
    public var diagnostics: [KeymapDiagnostic] = []

    public static let fileName = "ghostty.conf"
    static let colorKeys: Set<String> = ["foreground", "background", "cursor-color", "cursor-text", "selection-background",
                                         "selection-foreground", "palette"]
    static let appliedKeys: Set<String> = colorKeys.union(["theme", "font-family", "font-size", "config-file", "progress-style",
                                                                      "cursor-style", "cursor-style-blink"])

    public init() {}

    /// init reads `pairs` in file order, the last value of a key winning.
    public init(pairs: [(key: String, value: String)]) {
        var colorLines: [String] = []
        var reported = Set<String>()
        for (key, value) in pairs {
            switch key {
            case "theme": theme = value.isEmpty ? nil : value
            case "font-family": fontFamily = value.isEmpty ? nil : value
            case "font-size":
                if let points = Float(value), NativeMenu.pointRange.contains(points) {
                    fontPoints = points
                } else {
                    diagnostics.append(KeymapDiagnostic(line: 0, message: "font-size '\(value)' is not a size agterm-win draws"))
                }
            case "progress-style":
                switch value {
                case "true": progressStyle = true
                case "false": progressStyle = false
                default: diagnostics.append(KeymapDiagnostic(line: 0, message: "progress-style '\(value)' is not true or false"))
                }
            case "cursor-style":
                if value.isEmpty {
                    cursorStyle = nil
                } else if let shape = TerminalCursorConfig.Shape(rawValue: value) {
                    cursorStyle = shape
                } else {
                    diagnostics.append(KeymapDiagnostic(line: 0, message: "cursor-style '\(value)' is not block, bar, underline or block_hollow"))
                }
            case "cursor-style-blink":
                switch value {
                case "": cursorBlink = nil
                case "true": cursorBlink = true
                case "false": cursorBlink = false
                default: diagnostics.append(KeymapDiagnostic(line: 0, message: "cursor-style-blink '\(value)' is not true or false"))
                }
            case _ where Self.colorKeys.contains(key): colorLines.append("\(key) = \(value)")
            case "config-file": break
            default:
                if reported.insert(key).inserted { diagnostics.append(KeymapDiagnostic(line: 0, message: "'\(key)' is not applied on Windows")) }
            }
        }
        colors = TerminalTheme(parsing: colorLines.joined(separator: "\n"))
    }

    public static func path(configDirectory: URL) -> URL { configDirectory.appendingPathComponent(fileName) }

    public static func globalPath(home: URL) -> URL {
        home.appendingPathComponent(".config").appendingPathComponent("ghostty").appendingPathComponent("config")
    }

    /// load reads the global config when `inheritGlobal`, then ghostty.conf and the `config-file` includes they name;
    /// a ghostty.conf line with no `=` is reported by its number.
    public static func load(configDirectory: URL, inheritGlobal: Bool, home: URL) -> GhosttyConfig {
        let own = path(configDirectory: configDirectory)
        let paths = (inheritGlobal ? [globalPath(home: home).path] : []) + [own.path]
        let pairs = GhosttyConfigText.keyValues(loading: paths, home: home.path) { try? String(contentsOfFile: $0, encoding: .utf8) }
        var config = GhosttyConfig(pairs: pairs)
        if let text = try? String(contentsOf: own, encoding: .utf8) {
            let malformed = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap { index, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                return line.isEmpty || line.hasPrefix("#") || line.contains("=")
                    ? nil : KeymapDiagnostic(line: index + 1, message: "line has no '='; skipped")
            }
            config.diagnostics = malformed + config.diagnostics
        }
        return config
    }

    /// themeName is the theme the files choose for the app mode, resolving `light:A,dark:B` as ghostty does.
    public func themeName(dark: Bool) -> String? {
        guard let theme else { return nil }
        let sides = theme.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let light = sides.first { $0.hasPrefix("light:") }.map { String($0.dropFirst(6)) }
        let darkSide = sides.first { $0.hasPrefix("dark:") }.map { String($0.dropFirst(5)) }
        guard light != nil || darkSide != nil else { return theme }
        return dark ? darkSide ?? light : light ?? darkSide
    }

    /// colored is `base` with the files' color keys drawn over it; nil when neither sets a color.
    public func colored(_ base: TerminalTheme?) -> TerminalTheme? {
        guard colors != TerminalTheme() else { return base }
        var theme = base ?? TerminalTheme()
        theme.foreground = colors.foreground ?? theme.foreground
        theme.background = colors.background ?? theme.background
        theme.cursor = colors.cursor ?? theme.cursor
        theme.cursorText = colors.cursorText ?? theme.cursorText
        theme.selectionBackground = colors.selectionBackground ?? theme.selectionBackground
        theme.selectionForeground = colors.selectionForeground ?? theme.selectionForeground
        theme.palette.merge(colors.palette) { _, own in own }
        return theme
    }

    /// starter is the commented ghostty.conf written when there is none, so a fresh one changes nothing.
    public static let starter = """
        # agterm-win ghostty.conf: terminal settings in Ghostty's `key = value` form, read only by agterm.
        # Edit > Preferences > Reload Config, or `agtermctl config reload`, applies an edit made here.
        # Settings > Appearance wins where it chooses a theme, a font, a size or a cursor other than the default.
        # agterm-win draws its own terminal, so these keys apply and any other is reported:
        #
        # theme = Catppuccin Mocha
        # theme = light:Catppuccin Latte,dark:Catppuccin Mocha
        # font-family = Cascadia Code
        # font-size = 13
        # foreground = #cdd6f4
        # background = #1e1e2e
        # cursor-color = #f5e0dc
        # cursor-text = #1e1e2e
        # selection-background = #585b70
        # selection-foreground = #cdd6f4
        # palette = 1=#f38ba8
        # cursor-style = bar
        # cursor-style-blink = false
        # config-file = ?more.conf

        """
}
