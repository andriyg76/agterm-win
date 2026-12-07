import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct PageThemeTests {
    @Test func aThemeGivesItsColorsAndSideAndKeepsMissingSlotsEmpty() {
        var terminal = TerminalTheme()
        terminal.background = 0xFAFAFA
        terminal.foreground = 0x102030
        terminal.palette = [0: 0x000000, 15: 0xFFFFFF, 20: 0x123456]
        let theme = PageTheme.theme(terminal)
        #expect(theme.background == "#fafafa")
        #expect(theme.foreground == "#102030")
        #expect(!theme.dark)
        #expect(theme.palette.count == 16)
        #expect(theme.palette[0] == "#000000" && theme.palette[15] == "#ffffff" && theme.palette[1].isEmpty)
    }

    @Test func noThemeTakesTheBuiltInDarkColors() {
        let theme = PageTheme.theme(nil)
        #expect(theme.background == "#0c0c0c")
        #expect(theme.foreground == "#cccccc")
        #expect(theme.dark)
        #expect(theme.palette.isEmpty)
    }

    @Test func theOverlaysOwnBackgroundReplacesTheThemesAndSetsTheSide() {
        var terminal = TerminalTheme()
        terminal.background = 0x101010
        let theme = PageTheme.theme(terminal, overlayBackground: "#f0f0f0")
        #expect(theme.background == "#f0f0f0" && !theme.dark)
        #expect(PageTheme.theme(terminal, overlayBackground: "red").background == "#101010")
    }

    @Test func filePagesWearTheThemeAndWebPagesGetOnlyItsVariables() {
        #expect(PageTheme.styled(HtmlOverlay(source: .markdown(path: "/tmp/a.md"))))
        #expect(PageTheme.styled(HtmlOverlay(source: .file(path: #"C:\work\a.html"#, grantRoot: nil))))
        #expect(!PageTheme.styled(HtmlOverlay(source: .url(URL(string: "https://example.com")!))))
        #expect(!PageTheme.styled(HtmlOverlay(source: .image(path: "/tmp/a.png"))))
    }

    @Test func theScriptSkipsADocumentThatAlreadyHasTheStyle() {
        let script = PageTheme.script(PageTheme.theme(nil), styled: true)
        #expect(script.contains("if (document.getElementById('agterm-theme')) return;"))
        #expect(script.contains("observe(document, {childList: true})"))
        #expect(script.contains("color-scheme: dark"))
    }
}
