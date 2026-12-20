import AgtermWinKit
import Testing

struct ChromePaletteTests {
    @Test func darkThemeYieldsDarkChrome() {
        var theme = TerminalTheme()
        theme.background = 0x1E1E1E
        theme.foreground = 0xD4D4D4
        theme.palette[12] = 0x569CD6
        let palette = ChromePalette.recompute(theme: theme, sidebarTint: 0)
        #expect(palette.isDark)
        #expect(palette.chromeText != palette.chromeDim)
        #expect(palette.chromeAccent == 0x569CD6)
    }

    @Test func lightThemeYieldsLightChrome() {
        var theme = TerminalTheme()
        theme.background = 0xFFFFFF
        theme.foreground = 0x000000
        let palette = ChromePalette.recompute(theme: theme)
        #expect(!palette.isDark)
        #expect(palette.chromeBg != palette.sbBg)
    }

    @Test func sidebarTintShiftsSidebarWithoutChangingTitleBar() {
        var theme = TerminalTheme()
        theme.background = 0x1E1E1E
        theme.foreground = 0xCCCCCC
        let base = ChromePalette.recompute(theme: theme, sidebarTint: 0)
        let warm = ChromePalette.recompute(theme: theme, sidebarTint: 50)
        #expect(base.chromeBg == warm.chromeBg)
        #expect(base.sbBg != warm.sbBg)
    }

    @Test func highContrastTakesWindowsColorsUnmixed() {
        let black = ChromePalette.system(.init(window: 0x000000, text: 0xFFFFFF, highlight: 0x1AEBFF, highlightText: 0x000000, grayText: 0x3FF23F))
        #expect(black.isDark && black.chromeBg == 0x000000 && black.sbBg == 0x000000 && black.palBg == 0x000000)
        #expect(black.chromeText == 0xFFFFFF && black.palSel == 0x1AEBFF && black.sbHighlight == 0x1AEBFF && black.selText == 0x000000)
        #expect(black.chromeDim == 0x3FF23F && black.titleHover == black.chromeBg)
        let white = ChromePalette.system(.init(window: 0xFFFFFF, text: 0x000000, highlight: 0x37006E, highlightText: 0xFFFFFF, grayText: 0x600000))
        #expect(!white.isDark && white.selText == 0xFFFFFF)
    }

    @Test func aThemeSelectionKeepsTheChromeText() {
        #expect(ChromePalette.recompute(theme: nil).selText == ChromePalette.recompute(theme: nil).chromeText)
    }

    @Test func colorrefSwapsRedAndBlue() {
        #expect(ChromePalette.colorref(0x282A36) == 0x362A28)
        #expect(ChromePalette.colorref(0xFF282A36) == 0x362A28)
    }

    @Test func nilThemeUsesDefaults() {
        let palette = ChromePalette.recompute(theme: nil)
        #expect(palette.isDark)
        #expect(palette.chromeBg != 0)
        #expect(palette.chromeAccent == ChromePalette.fallbackAccent)
    }

    @Test func accentFallsBackToBlueThenTheFixedAccent() {
        var theme = TerminalTheme()
        theme.background = 0x1E1E1E
        theme.foreground = 0xD4D4D4
        #expect(ChromePalette.recompute(theme: theme).chromeAccent == ChromePalette.fallbackAccent)
        theme.palette[4] = 0x3B8EEA
        #expect(ChromePalette.recompute(theme: theme).chromeAccent == 0x3B8EEA)
    }

    @Test func theMacsSidebarTintWashesOnlyTheSidebar() {
        var theme = TerminalTheme()
        theme.background = 0x1E1E1E
        theme.foreground = 0xCCCCCC
        let neutral = ChromePalette.recompute(theme: theme)
        #expect(ChromePalette.recompute(theme: theme, sidebarShift: 5) == neutral)
        let darker = ChromePalette.recompute(theme: theme, sidebarShift: 10)
        let lighter = ChromePalette.recompute(theme: theme, sidebarShift: 0)
        let brightness = { (rgb: UInt32) in (rgb >> 16 & 0xFF) + (rgb >> 8 & 0xFF) + (rgb & 0xFF) }
        #expect(brightness(darker.sbBg) < brightness(neutral.sbBg) && brightness(lighter.sbBg) > brightness(neutral.sbBg))
        #expect(darker.chromeBg == neutral.chromeBg && lighter.palBg == neutral.palBg)
    }
}
