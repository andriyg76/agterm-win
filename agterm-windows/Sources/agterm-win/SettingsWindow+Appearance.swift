import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Appearance: the themes and whether the terminal and title bar keep dark, the terminal font and the sidebar's and palettes' text, previewed while the
/// window is open.
extension SettingsWindow {
    func addAppearance() {
        let appearance = original.appearance
        add("STATIC", "Theme", 0, 28, 48, 220, 18)
        let themeBox = add("COMBOBOX", "", Self.dropList, 28, 68, 220, 300, id: Control.theme.rawValue)
        add("STATIC", "Dark mode theme", 0, 272, 48, 220, 18)
        let darkBox = add("COMBOBOX", "", Self.dropList, 272, 68, 220, 300, id: Control.darkTheme.rawValue)
        let rows = ["Default"] + themes
        fill(themeBox, rows, selected: row(of: appearance.theme))
        fill(darkBox, rows, selected: row(of: appearance.darkTheme ?? appearance.theme))
        let follows = add("BUTTON", "Follow Windows light and dark mode", Self.toggle, 28, 112, 464, 22, id: Control.follows.rawValue)
        check(follows, appearance.followsSystem)
        check(add("BUTTON", "Always dark terminal and title bar", Self.toggle, 28, 136, 464, 22, id: Control.alwaysDark.rawValue),
              appearance.alwaysDark)
        EnableWindow(darkBox, appearance.followsSystem || appearance.alwaysDark ? true : false)
        add("STATIC", "Font", 0, 28, 170, 300, 18)
        let fontBox = add("COMBOBOX", "", Self.dropList, 28, 190, 300, 300, id: Control.fontFamily.rawValue)
        fill(fontBox, ["Default (Cascadia Mono)"] + fonts, selected: appearance.fontFamily.flatMap { fonts.firstIndex(of: $0) }.map { $0 + 1 })
        add("STATIC", "Size", 0, 352, 170, 140, 18)
        addSpin(.size, .sizeArrows, 352, 190, width: 80, range: Int(NativeMenu.pointRange.lowerBound)...Int(NativeMenu.pointRange.upperBound),
                value: Int(original.points.rounded()))
        add("STATIC", "Sidebar density", 0, 28, 234, 120, 18)
        let density = add("COMBOBOX", "", Self.dropList, 152, 230, 180, 200, id: Control.sidebarDensity.rawValue)
        fill(density, SidebarDensity.allCases.map(\.displayName), selected: SidebarDensity.allCases.firstIndex(of: original.interface.density))
        add("STATIC", "Sidebar font size", 0, 28, 276, 220, 18)
        addSpin(.sidebarFontSize, .sidebarFontArrows, 28, 296, width: 80,
                range: Int(AppSettings.sidebarFontSizeRange.lowerBound)...Int(AppSettings.sidebarFontSizeRange.upperBound),
                value: Int(appearance.effectiveSidebarFontSize.rounded()))
        add("STATIC", "Palette and switcher font size", 0, 272, 276, 220, 18)
        addSpin(.interfaceFontSize, .interfaceFontArrows, 272, 296, width: 80,
                range: Int(AppSettings.interfaceFontSizeRange.lowerBound)...Int(AppSettings.interfaceFontSizeRange.upperBound),
                value: Int(appearance.effectiveInterfaceFontSize.rounded()))
    }

    /// row(of:) is `theme`'s row, Default for nil or a theme no longer installed.
    private func row(of theme: String?) -> Int {
        theme.flatMap { themes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    }

    /// appearance reads the themes and fonts; a theme row past Default names `themes[row - 1]`.
    var appearance: Appearance {
        let theme = { (row: Int) in row > 0 && row <= self.themes.count ? self.themes[row - 1] : nil }
        let follows = checked(.follows), alwaysDark = checked(.alwaysDark)
        let fontRow = row(.fontFamily)
        let sidebarSize = AppSettings.clampSidebarFontSize(Double(spinValue(.sidebarFontArrows)))
        let interfaceSize = AppSettings.clampInterfaceFontSize(Double(spinValue(.interfaceFontArrows)))
        return Appearance(theme: theme(row(.theme)), darkTheme: follows || alwaysDark ? theme(row(.darkTheme)) : nil,
                          followsSystem: follows, alwaysDark: alwaysDark, fontFamily: fontRow > 0 && fontRow <= fonts.count ? fonts[fontRow - 1] : nil,
                          sidebarFontSize: Appearance.stored(fontSize: sidebarSize, default: AppSettings.defaultSidebarFontSize),
                          interfaceFontSize: Appearance.stored(fontSize: interfaceSize, default: AppSettings.defaultInterfaceFontSize))
    }

    /// points is the terminal font size.
    var points: Float {
        min(max(Float(spinValue(.sizeArrows)), NativeMenu.pointRange.lowerBound), NativeMenu.pointRange.upperBound)
    }

    /// appearanceCommand previews Appearance's changes; false for another section's controls.
    func appearanceCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.follows.rawValue where notification == BN_CLICKED, Control.alwaysDark.rawValue where notification == BN_CLICKED:
            EnableWindow(item(.darkTheme), checked(.follows) || checked(.alwaysDark) ? true : false)
            changed()
        case Control.theme.rawValue where notification == CBN_SELCHANGE, Control.darkTheme.rawValue where notification == CBN_SELCHANGE,
             Control.fontFamily.rawValue where notification == CBN_SELCHANGE, Control.size.rawValue where notification == EN_CHANGE,
             Control.sidebarFontSize.rawValue where notification == EN_CHANGE, Control.interfaceFontSize.rawValue where notification == EN_CHANGE:
            changed()
        default: return false
        }
        return true
    }
}
