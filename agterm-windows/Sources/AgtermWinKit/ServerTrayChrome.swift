import Foundation

extension ServerTray {
    /// chrome is the window's palette: agterm's chrome made from the mock-ups' window colors, for Windows' app mode.
    public static func chrome(light: Bool) -> ChromePalette {
        var theme = TerminalTheme()
        theme.background = light ? 0xF6F7F9 : 0x1E2129
        theme.foreground = light ? 0x1B1D22 : 0xE6E7EA
        return ChromePalette.recompute(theme: theme)
    }
}
