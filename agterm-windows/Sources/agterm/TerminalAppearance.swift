import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// TerminalAppearance turns the Appearance settings into what every terminal draws with, in the current Windows app
/// mode.
@MainActor
enum TerminalAppearance {
    static var themes = TerminalThemes(userDirectory: URL(fileURLWithPath: "."), bundledDirectory: nil)
    /// config is ghostty.conf, which gives what Settings leave at the default, the cursor included.
    static var config = GhosttyConfig()
    /// selected is the theme menus, the sidebar, cards and palettes take; `NativeTerminal.theme` differs from it only
    /// while Always dark terminal and title bar replaces a light one.
    static var selected: TerminalTheme?
    /// sidebarShift is Settings ▸ Appearance ▸ Sidebar tint as shown, 0...10 with 5 unchanged, which the chrome palette
    /// washes the sidebar with; workspaceWeight the weight the drawn sidebar gives workspace names.
    static var sidebarShift = AppSettings.defaultSidebarBackgroundShift
    static var workspaceWeight = SidebarWorkspaceWeight.medium

    /// use sets the theme, font and cursor every terminal takes; true when the font family changed, which refits the grid.
    @discardableResult
    static func use(_ appearance: Appearance) -> Bool {
        let colored = { (name: String?) in config.colored(name.flatMap(themes.theme(named:))) }
        let name = appearance.activeTheme(dark: isDark) ?? config.themeName(dark: isDark)
        selected = colored(name)
        if appearance.keepsTerminalDark(selectedIsDark: ChromePalette.recompute(theme: selected).isDark) {
            // ghostty.conf's dark side, or its colors, can still be light; the built-in colors are the dark that is left
            let dark = colored(appearance.darkTheme ?? config.themeName(dark: true))
            NativeTerminal.theme = ChromePalette.recompute(theme: dark).isDark ? dark : nil
        } else {
            NativeTerminal.theme = selected
        }
        NativeTerminal.cursor = appearance.cursor(config: config)
        sidebarShift = appearance.effectiveSidebarBackgroundShift
        workspaceWeight = appearance.effectiveSidebarWorkspaceWeight
        NativeOrigin.shared.publishAppearance()
        let family = appearance.fontFamily ?? config.fontFamily
        let refit = NativeTerminal.fontFamily != family
        NativeTerminal.fontFamily = family
        return refit
    }

    /// points is the size terminals draw at: `chosen` unless it is the default, which ghostty.conf's font-size replaces.
    static func points(_ chosen: Float) -> Float {
        chosen != NativeMenu.defaultPoints ? chosen : config.fontPoints ?? chosen
    }

    /// isDark is Windows' app mode, Settings ▸ Personalization ▸ Colors; light when it cannot be read.
    static var isDark: Bool {
        var value: DWORD = 1
        var size = DWORD(MemoryLayout<DWORD>.size)
        let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER
        let status = RegGetValueW(currentUser, Array(#"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"#.utf16) + [0],
                                  Array("AppsUseLightTheme".utf16) + [0], DWORD(RRF_RT_REG_DWORD), nil, &value, &size)
        return status == 0 && value == 0
    }

    /// systemColors are High Contrast's colors while it is on, Settings ▸ Accessibility ▸ Contrast themes; nil otherwise.
    static var systemColors: ChromePalette.SystemColors? {
        var contrast = HIGHCONTRASTW()
        contrast.cbSize = UINT(MemoryLayout<HIGHCONTRASTW>.size)
        guard SystemParametersInfoW(UINT(SPI_GETHIGHCONTRAST), contrast.cbSize, &contrast, 0), contrast.dwFlags & DWORD(HCF_HIGHCONTRASTON) != 0
        else { return nil }
        // GetSysColor's COLORREF is 0x00BBGGRR; colorref swaps the same two channels back
        let color = { (index: Int32) in ChromePalette.colorref(UInt32(GetSysColor(index))) }
        return .init(window: color(COLOR_WINDOW), text: color(COLOR_WINDOWTEXT), highlight: color(COLOR_HIGHLIGHT),
                     highlightText: color(COLOR_HIGHLIGHTTEXT), grayText: color(COLOR_GRAYTEXT))
    }

    /// monospaceFonts are the installed monospaced families, sorted.
    static var monospaceFonts: [String] {
        let length = nt_monospace_fonts(nil, 0)
        var units = [UInt16](repeating: 0, count: Int(length))
        _ = nt_monospace_fonts(&units, length)
        let names = Set(String(decoding: units, as: UTF16.self).split(separator: "\n").map(String.init))
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
