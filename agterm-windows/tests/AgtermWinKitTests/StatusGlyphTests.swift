import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct StatusGlyphTests {
    @Test func glyphFollowsShapeAndColor() {
        #expect(StatusGlyph.character(.star) == "★")
        #expect(StatusGlyph.rgb(AgentIndicator(status: .blocked)) == 0xFF9F0A)
        #expect(StatusGlyph.rgb(AgentIndicator(status: .active, color: "#102030")) == 0x102030)
        #expect(StatusGlyph.rgb(AgentIndicator()) == nil)
    }

    @Test func pulseFadesOutAndBackOnePeriod() {
        let period = StatusGlyph.pulsePeriod
        #expect(StatusGlyph.pulseLevel(milliseconds: 0) == 0)
        #expect(StatusGlyph.pulseLevel(milliseconds: period / 2) == 204)
        #expect(StatusGlyph.pulseLevel(milliseconds: period / 4) == 102)
        #expect(StatusGlyph.pulseLevel(milliseconds: 3 * period / 4) == 102)
        #expect(StatusGlyph.pulseLevel(milliseconds: period * 7 + 10) == StatusGlyph.pulseLevel(milliseconds: 10))
    }

    @Test func typedTextMapsToTheKeystrokeAMacReads() {
        #expect(StatusKeystroke.typed("\u{1B}") == .interrupt)
        #expect(StatusKeystroke.typed("\u{03}") == .interrupt)
        #expect(StatusKeystroke.typed("ls\r") == .submit)
        #expect(StatusKeystroke.typed("a") == .other)
        #expect(StatusKeystroke.typed("") == nil)
    }

    @Test func captionAddsTheAgentsContext() {
        #expect(TitleBar.caption(name: "build", context: "PR 12") == "build \u{2014} PR 12")
        #expect(TitleBar.caption(name: "build", context: nil) == "build")
        #expect(TitleBar.caption(name: nil, context: "x") == "agterm")
    }
}
