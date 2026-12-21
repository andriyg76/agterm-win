import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Appearance: the themes and whether the terminal and title bar keep dark, the terminal font and cursor, the sidebar's and palettes' text,
/// the inactive pane and backdrop mute, and the workspace names' weight and the sidebar's tint, previewed while the window is open.
extension SettingsWindow {
    /// cursorStyles are Cursor shape's rows after Default, as macOS lists them. Default is a state of its own, not Block:
    /// it leaves ghostty.conf's `cursor-style` in charge, where Block overrides it.
    static let cursorStyles: [(style: AppSettings.CursorStyle, title: String)] = [(.block, "Block"), (.bar, "Bar"), (.underline, "Underline")]
    /// cursorBlinks are Cursor blink's rows after Default, which alone lets a program's DEC mode 12 change the blink.
    static let cursorBlinks: [(blink: Bool, title: String)] = [(true, "Blink"), (false, "Steady")]
    /// toolbarModes are Toolbar's rows, in macOS's order.
    static let toolbarModes: [(mode: ToolbarMode, title: String)] = [(.normal, "Normal"), (.compact, "Compact"), (.hidden, "Hidden")]

    func addAppearance() {
        let appearance = original.appearance
        add("STATIC", "Theme", 0, 28, 48, 300, 18)
        let themeBox = add("COMBOBOX", "", Self.dropList, 28, 68, 300, 300, id: Control.theme.rawValue)
        add("STATIC", "Dark mode theme", 0, 28, 104, 300, 18)
        let darkBox = add("COMBOBOX", "", Self.dropList, 28, 124, 300, 300, id: Control.darkTheme.rawValue)
        let rows = ["Default"] + themes
        fill(themeBox, rows, selected: row(of: appearance.theme))
        fill(darkBox, rows, selected: row(of: appearance.darkTheme ?? appearance.theme))
        add("STATIC", "Toolbar", 0, 352, 48, 140, 18)
        let toolbar = add("COMBOBOX", "", Self.dropList, 352, 68, 140, 200, id: Control.toolbarMode.rawValue)
        fill(toolbar, Self.toolbarModes.map(\.title), selected: Self.toolbarModes.firstIndex { $0.mode == original.interface.toolbar })
        let follows = add("BUTTON", "Follow Windows light and dark mode", Self.toggle, 28, 168, 464, 22, id: Control.follows.rawValue)
        check(follows, appearance.followsSystem)
        check(add("BUTTON", "Always dark terminal and title bar", Self.toggle, 28, 192, 464, 22, id: Control.alwaysDark.rawValue),
              appearance.alwaysDark)
        EnableWindow(darkBox, appearance.followsSystem || appearance.alwaysDark ? true : false)
        add("STATIC", "Font", 0, 28, 226, 300, 18)
        let fontBox = add("COMBOBOX", "", Self.dropList, 28, 246, 300, 300, id: Control.fontFamily.rawValue)
        fill(fontBox, ["Default (Cascadia Mono)"] + fonts, selected: appearance.fontFamily.flatMap { fonts.firstIndex(of: $0) }.map { $0 + 1 })
        add("STATIC", "Size", 0, 352, 226, 140, 18)
        addSpin(.size, .sizeArrows, 352, 246, width: 80, range: Int(NativeMenu.pointRange.lowerBound)...Int(NativeMenu.pointRange.upperBound),
                value: Int(original.points.rounded()))
        add("STATIC", "Cursor shape", 0, 28, 290, 220, 18)
        let shapeBox = add("COMBOBOX", "", Self.dropList, 28, 310, 200, 200, id: Control.cursorStyle.rawValue)
        fill(shapeBox, ["Default"] + Self.cursorStyles.map(\.title),
             selected: appearance.effectiveCursorStyle.flatMap { style in Self.cursorStyles.firstIndex { $0.style == style } }.map { $0 + 1 })
        add("STATIC", "Cursor blink", 0, 272, 290, 220, 18)
        let blinkBox = add("COMBOBOX", "", Self.dropList, 272, 310, 200, 200, id: Control.cursorBlink.rawValue)
        fill(blinkBox, ["Default"] + Self.cursorBlinks.map(\.title),
             selected: appearance.cursorBlink.flatMap { blink in Self.cursorBlinks.firstIndex { $0.blink == blink } }.map { $0 + 1 })
        add("STATIC", "Sidebar density", 0, 28, 354, 120, 18)
        let density = add("COMBOBOX", "", Self.dropList, 152, 350, 180, 200, id: Control.sidebarDensity.rawValue)
        fill(density, SidebarDensity.allCases.map(\.displayName), selected: SidebarDensity.allCases.firstIndex(of: original.interface.density))
        add("STATIC", "Sidebar font size", 0, 28, 396, 220, 18)
        addSpin(.sidebarFontSize, .sidebarFontArrows, 28, 416, width: 80,
                range: Int(AppSettings.sidebarFontSizeRange.lowerBound)...Int(AppSettings.sidebarFontSizeRange.upperBound),
                value: Int(appearance.effectiveSidebarFontSize.rounded()))
        add("STATIC", "Palette and switcher font size", 0, 272, 396, 220, 18)
        addSpin(.interfaceFontSize, .interfaceFontArrows, 272, 416, width: 80,
                range: Int(AppSettings.interfaceFontSizeRange.lowerBound)...Int(AppSettings.interfaceFontSizeRange.upperBound),
                value: Int(appearance.effectiveInterfaceFontSize.rounded()))
        add("STATIC", "Inactive pane and backdrop mute", 0, 28, 460, 300, 18)
        addSpin(.paneMute, .paneMuteArrows, 28, 480, width: 80, range: 0...10, value: appearance.effectiveInactivePaneMuteStrength)
        add("STATIC", "Workspace name weight", 0, 28, 524, 220, 18)
        let weight = add("COMBOBOX", "", Self.dropList, 28, 544, 200, 200, id: Control.workspaceWeight.rawValue)
        fill(weight, SidebarWorkspaceWeight.allCases.map(\.displayName),
             selected: SidebarWorkspaceWeight.allCases.firstIndex(of: appearance.effectiveSidebarWorkspaceWeight))
        // a Mac's 0...10 slider, each step named as its label names it
        add("STATIC", "Sidebar tint", 0, 272, 524, 220, 18)
        let tint = add("COMBOBOX", "", Self.dropList, 272, 544, 200, 300, id: Control.sidebarTint.rawValue)
        fill(tint, (0...10).map(Appearance.sidebarShiftLabel), selected: appearance.effectiveSidebarBackgroundShift)
    }

    /// row(of:) is `theme`'s row, Default for nil or a theme no longer installed.
    private func row(of theme: String?) -> Int {
        theme.flatMap { themes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    }

    /// cursorStyle is Cursor shape's choice as stored, nil for Default. A stored shape this version does not offer shows as
    /// Default and is kept while Default stays picked, as a Mac keeps it until the picker changes.
    private var cursorStyle: String? {
        let picked = row(.cursorStyle)
        if picked > 0, picked <= Self.cursorStyles.count { return Self.cursorStyles[picked - 1].style.rawValue }
        return original.appearance.effectiveCursorStyle == nil ? original.appearance.cursorStyle : nil
    }

    /// cursorBlink is Cursor blink's choice, nil for Default.
    private var cursorBlink: Bool? {
        let picked = row(.cursorBlink)
        return picked > 0 && picked <= Self.cursorBlinks.count ? Self.cursorBlinks[picked - 1].blink : nil
    }

    /// paneMute is the mute as stored, nil for macOS's default, 5, as a Mac's slider keeps it.
    private var paneMute: Int? {
        let strength = min(10, max(0, spinValue(.paneMuteArrows)))
        return strength == AppSettings.defaultInactivePaneMuteStrength ? nil : strength
    }

    /// sidebarShift is Sidebar tint as stored, nil for macOS's default, 5, as a Mac's slider keeps it.
    private var sidebarShift: Int? {
        let strength = min(10, max(0, row(.sidebarTint)))
        return strength == AppSettings.defaultSidebarBackgroundShift ? nil : strength
    }

    /// workspaceWeight is Workspace name weight as stored, nil for macOS's default, medium. A stored weight this version
    /// does not know shows as medium and is kept while medium stays picked.
    private var workspaceWeight: String? {
        let picked = row(.workspaceWeight)
        guard SidebarWorkspaceWeight.allCases.indices.contains(picked), SidebarWorkspaceWeight.allCases[picked] != .medium else {
            return original.appearance.effectiveSidebarWorkspaceWeight == .medium ? original.appearance.sidebarWorkspaceWeight : nil
        }
        return SidebarWorkspaceWeight.allCases[picked].rawValue
    }

    /// appearance reads the themes, fonts, cursor, mute, workspace weight and sidebar tint; a theme row past Default names
    /// `themes[row - 1]`.
    var appearance: Appearance {
        let theme = { (row: Int) in row > 0 && row <= self.themes.count ? self.themes[row - 1] : nil }
        let follows = checked(.follows), alwaysDark = checked(.alwaysDark)
        let fontRow = row(.fontFamily)
        let sidebarSize = AppSettings.clampSidebarFontSize(Double(spinValue(.sidebarFontArrows)))
        let interfaceSize = AppSettings.clampInterfaceFontSize(Double(spinValue(.interfaceFontArrows)))
        return Appearance(theme: theme(row(.theme)), darkTheme: follows || alwaysDark ? theme(row(.darkTheme)) : nil,
                          followsSystem: follows, alwaysDark: alwaysDark, fontFamily: fontRow > 0 && fontRow <= fonts.count ? fonts[fontRow - 1] : nil,
                          sidebarFontSize: Appearance.stored(fontSize: sidebarSize, default: AppSettings.defaultSidebarFontSize),
                          interfaceFontSize: Appearance.stored(fontSize: interfaceSize, default: AppSettings.defaultInterfaceFontSize),
                          cursorStyle: cursorStyle, cursorBlink: cursorBlink, inactivePaneMuteStrength: paneMute,
                          sidebarBackgroundShift: sidebarShift, sidebarWorkspaceWeight: workspaceWeight)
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
             Control.cursorStyle.rawValue where notification == CBN_SELCHANGE, Control.cursorBlink.rawValue where notification == CBN_SELCHANGE,
             Control.sidebarFontSize.rawValue where notification == EN_CHANGE, Control.interfaceFontSize.rawValue where notification == EN_CHANGE,
             Control.paneMute.rawValue where notification == EN_CHANGE,
             Control.workspaceWeight.rawValue where notification == CBN_SELCHANGE, Control.sidebarTint.rawValue where notification == CBN_SELCHANGE,
             Control.toolbarMode.rawValue where notification == CBN_SELCHANGE:
            changed()
        default: return false
        }
        return true
    }
}
