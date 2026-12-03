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
        let themeList = add("LISTBOX", "", Int32(LBS_NOTIFY) | Int32(WS_VSCROLL) | Int32(WS_BORDER) | Self.tabStop, 28, 68, 220, 230,
                            id: Control.theme.rawValue)
        add("STATIC", "Dark mode theme", 0, 272, 48, 220, 18)
        let darkList = add("LISTBOX", "", Int32(LBS_NOTIFY) | Int32(WS_VSCROLL) | Int32(WS_BORDER) | Self.tabStop, 272, 68, 220, 230,
                           id: Control.darkTheme.rawValue)
        let rows = ["Default"] + themes
        for box in [themeList, darkList] { rows.forEach { addString($0, to: box, message: LB_ADDSTRING) } }
        select(appearance.theme, in: themeList)
        select(appearance.darkTheme ?? appearance.theme, in: darkList)
        let follows = add("BUTTON", "Follow Windows light and dark mode", Self.toggle, 28, 304, 464, 22, id: Control.follows.rawValue)
        check(follows, appearance.followsSystem)
        check(add("BUTTON", "Always dark terminal and title bar", Self.toggle, 28, 328, 464, 22, id: Control.alwaysDark.rawValue),
              appearance.alwaysDark)
        EnableWindow(darkList, appearance.followsSystem || appearance.alwaysDark ? true : false)
        add("STATIC", "Font", 0, 28, 362, 300, 18)
        let fontBox = add("COMBOBOX", "", Self.dropList, 28, 382, 300, 300, id: Control.fontFamily.rawValue)
        fill(fontBox, ["Default (Cascadia Mono)"] + fonts, selected: appearance.fontFamily.flatMap { fonts.firstIndex(of: $0) }.map { $0 + 1 })
        add("STATIC", "Size", 0, 352, 362, 140, 18)
        addSpin(.size, .sizeArrows, 352, 382, width: 80, range: Int(NativeMenu.pointRange.lowerBound)...Int(NativeMenu.pointRange.upperBound),
                value: Int(original.points.rounded()))
        add("STATIC", "Sidebar density", 0, 28, 426, 120, 18)
        let density = add("COMBOBOX", "", Self.dropList, 152, 422, 180, 200, id: Control.sidebarDensity.rawValue)
        fill(density, SidebarDensity.allCases.map(\.displayName), selected: SidebarDensity.allCases.firstIndex(of: original.interface.density))
        add("STATIC", "Sidebar font size", 0, 28, 468, 220, 18)
        addSpin(.sidebarFontSize, .sidebarFontArrows, 28, 488, width: 80,
                range: Int(AppSettings.sidebarFontSizeRange.lowerBound)...Int(AppSettings.sidebarFontSizeRange.upperBound),
                value: Int(appearance.effectiveSidebarFontSize.rounded()))
        add("STATIC", "Palette and switcher font size", 0, 272, 468, 220, 18)
        addSpin(.interfaceFontSize, .interfaceFontArrows, 272, 488, width: 80,
                range: Int(AppSettings.interfaceFontSizeRange.lowerBound)...Int(AppSettings.interfaceFontSizeRange.upperBound),
                value: Int(appearance.effectiveInterfaceFontSize.rounded()))
    }

    /// select picks `theme`'s row, Default for nil or a theme no longer installed.
    private func select(_ theme: String?, in list: HWND?) {
        let index = theme.flatMap { themes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        SendMessageW(list, UINT(LB_SETCURSEL), WPARAM(index), 0)
    }

    /// appearance reads the themes and fonts; a theme row past Default names `themes[row - 1]`.
    var appearance: Appearance {
        let theme = { (row: Int) in row > 0 && row <= self.themes.count ? self.themes[row - 1] : nil }
        let follows = checked(.follows), alwaysDark = checked(.alwaysDark)
        let fontRow = row(.fontFamily)
        let sidebarSize = AppSettings.clampSidebarFontSize(Double(spinValue(.sidebarFontArrows)))
        let interfaceSize = AppSettings.clampInterfaceFontSize(Double(spinValue(.interfaceFontArrows)))
        return Appearance(theme: theme(row(.theme, list: true)), darkTheme: follows || alwaysDark ? theme(row(.darkTheme, list: true)) : nil,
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
        case Control.theme.rawValue where notification == LBN_SELCHANGE, Control.darkTheme.rawValue where notification == LBN_SELCHANGE,
             Control.fontFamily.rawValue where notification == CBN_SELCHANGE, Control.size.rawValue where notification == EN_CHANGE,
             Control.sidebarFontSize.rawValue where notification == EN_CHANGE, Control.interfaceFontSize.rawValue where notification == EN_CHANGE:
            changed()
        default: return false
        }
        return true
    }
}
