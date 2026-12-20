import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct GhosttyConfigTests {
    @Test func theLastValueWinsAndOtherKeysAreReportedOnce() {
        let config = GhosttyConfig(pairs: [("theme", "Nord"), ("font-size", "14"), ("theme", "Dracula"), ("background", "#102030"),
                                           ("macos-option-as-alt", "true"), ("macos-option-as-alt", "left"), ("font-size", "900")])
        #expect(config.theme == "Dracula" && config.fontPoints == 14 && config.colors.background == 0x102030)
        #expect(config.diagnostics.map(\.message) == ["'macos-option-as-alt' is not applied on Windows",
                                                       "font-size '900' is not a size agterm-win draws"])
    }

    @Test func progressStyleTakesABoolAndReportsAnythingElse() {
        #expect(GhosttyConfig().progressStyle)
        #expect(!GhosttyConfig(pairs: [("progress-style", "false")]).progressStyle)
        let odd = GhosttyConfig(pairs: [("progress-style", "false"), ("progress-style", "off")])
        #expect(!odd.progressStyle && odd.diagnostics.map(\.message) == ["progress-style 'off' is not true or false"])
    }

    @Test func cursorKeysApplyAndAnEmptyValueResetsThem() {
        let config = GhosttyConfig(pairs: [("cursor-style", "bar"), ("cursor-style-blink", "false")])
        #expect(config.cursorStyle == .bar && config.cursorBlink == false && config.diagnostics.isEmpty)
        #expect(GhosttyConfig(pairs: [("cursor-style", "block_hollow")]).cursorStyle == .blockHollow)
        let reset = GhosttyConfig(pairs: [("cursor-style", "bar"), ("cursor-style", ""), ("cursor-style-blink", "true"), ("cursor-style-blink", "")])
        #expect(reset.cursorStyle == nil && reset.cursorBlink == nil)
        let odd = GhosttyConfig(pairs: [("cursor-style", "underline"), ("cursor-style", "beam"), ("cursor-style-blink", "yes")])
        #expect(odd.cursorStyle == .underline && odd.cursorBlink == nil)
        #expect(odd.diagnostics.map(\.message) == ["cursor-style 'beam' is not block, bar, underline or block_hollow",
                                                    "cursor-style-blink 'yes' is not true or false"])
    }

    @Test func aDualThemeFollowsTheAppMode() {
        var config = GhosttyConfig()
        config.theme = "light:Latte, dark:Mocha"
        #expect(config.themeName(dark: false) == "Latte" && config.themeName(dark: true) == "Mocha")
        config.theme = "Nord"
        #expect(config.themeName(dark: true) == "Nord")
    }

    @Test func colorsDrawOverTheTheme() {
        var base = TerminalTheme()
        base.foreground = 0x111111
        base.background = 0x222222
        base.palette = [1: 0x333333, 2: 0x444444]
        let config = GhosttyConfig(pairs: [("background", "#ABCDEF"), ("palette", "2=#555555")])
        let drawn = config.colored(base)
        #expect(drawn?.foreground == 0x111111 && drawn?.background == 0xABCDEF && drawn?.palette == [1: 0x333333, 2: 0x555555])
        #expect(GhosttyConfig().colored(base) == base && GhosttyConfig().colored(nil) == nil)
    }

    @Test func theGlobalConfigLoadsFirstOnlyWhenFoldedIn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ghostty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), directory = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: GhosttyConfig.globalPath(home: home).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "background = #010203\nfont-family = Global".write(to: GhosttyConfig.globalPath(home: home), atomically: true, encoding: .utf8)
        try "font-family = Own\nno equals here\n".write(to: GhosttyConfig.path(configDirectory: directory), atomically: true, encoding: .utf8)
        let own = GhosttyConfig.load(configDirectory: directory, inheritGlobal: false, home: home)
        #expect(own.fontFamily == "Own" && own.colors.background == nil)
        #expect(own.diagnostics == [KeymapDiagnostic(line: 2, message: "line has no '='; skipped")])
        let folded = GhosttyConfig.load(configDirectory: directory, inheritGlobal: true, home: home)
        #expect(folded.fontFamily == "Own" && folded.colors.background == 0x010203)
    }

    @Test func theStarterChangesNothing() {
        let config = GhosttyConfig(pairs: GhosttyConfigText.keyValues(in: GhosttyConfig.starter))
        #expect(config == GhosttyConfig())
    }
}
