import Testing
@testable import agtermCore

struct TerminalCursorConfigTests {
    @Test func withNothingSetTheCursorIsTheBundledBlockThatBlinks() {
        let cursor = TerminalCursorConfig.resolve(settings: AppSettings(), configStyle: nil, configBlink: nil)
        #expect(cursor == TerminalCursorConfig(shape: .block, blink: nil))
        #expect(cursor.startsBlinking)
    }

    @Test func ghosttyConfWinsWhileSettingsKeepTheDefault() {
        let cursor = TerminalCursorConfig.resolve(settings: AppSettings(), configStyle: .bar, configBlink: false)
        #expect(cursor == TerminalCursorConfig(shape: .bar, blink: false))
        #expect(!cursor.startsBlinking)
        #expect(TerminalCursorConfig.resolve(settings: AppSettings(), configStyle: .blockHollow, configBlink: nil).shape == .blockHollow)
    }

    @Test func aSettingsChoiceWinsOverGhosttyConf() {
        let settings = AppSettings(cursorStyle: "underline", cursorBlink: true)
        let cursor = TerminalCursorConfig.resolve(settings: settings, configStyle: .bar, configBlink: false)
        #expect(cursor == TerminalCursorConfig(shape: .underline, blink: true))
    }

    @Test func steadyIsAnExplicitChoiceNotTheDefault() {
        let cursor = TerminalCursorConfig.resolve(settings: AppSettings(cursorBlink: false), configStyle: nil, configBlink: true)
        #expect(cursor.blink == false)
    }

    @Test func aShapeSettingsDoNotOfferLeavesGhosttyConfInCharge() {
        // a hand-written block_hollow in the settings is not a shape Settings offers, so ghostty.conf decides
        let settings = AppSettings(cursorStyle: "block_hollow")
        #expect(TerminalCursorConfig.resolve(settings: settings, configStyle: .bar, configBlink: nil).shape == .bar)
        #expect(TerminalCursorConfig.resolve(settings: settings, configStyle: nil, configBlink: nil).shape == .block)
    }
}
