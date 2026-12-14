import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct AgentStatusSettingsTests {
    @Test func theDefaultsAreMacOSs() {
        let settings = AgentStatusSettings()
        #expect(settings.rgb(.blocked) == 0xFF9F0A && settings.shape(.blocked) == .circle && !settings.hasColor(.blocked))
        #expect(settings.reset == .firstKey && !settings.includesActive && settings.rgb(.idle) == nil)
    }

    @Test func aChoiceIsStoredAsMacOSStoresIt() throws {
        var settings = AgentStatusSettings()
        settings.set(.blocked, rgb: 0x0A0B0C, shape: .star)
        settings.set(.completed, rgb: nil, shape: .circle)
        #expect(settings.blockedStatusColorHex == "#0A0B0C" && settings.blockedStatusShape == "star")
        #expect(settings.completedStatusColorHex == nil && settings.completedStatusShape == nil)
        #expect(settings.rgb(.blocked) == 0x0A0B0C && settings.hasColor(.blocked))
        let decoded = try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"agentStatus": {"statusReset": "enter"}}"#.utf8))
        #expect(decoded.agentStatus.reset == .enter)
    }

    @Test func aPerCallColorAndShapeWinOverTheChoices() throws {
        var settings = AgentStatusSettings()
        settings.set(.blocked, rgb: 0x112233, shape: .star)
        let chosen = try #require(settings.glyph(AgentIndicator(status: .blocked)))
        #expect(chosen.rgb == 0x112233 && chosen.character == StatusGlyph.character(.star))
        let explicit = try #require(settings.glyph(AgentIndicator(status: .blocked, color: "#445566", shape: .bell)))
        #expect(explicit.rgb == 0x445566 && explicit.character == StatusGlyph.character(.bell))
        #expect(settings.glyph(AgentIndicator()) == nil)
    }

    @Test func attentionNavigationStopsOnActiveOnlyWhenAsked() {
        var settings = AgentStatusSettings()
        #expect(settings.stops(.blocked) && settings.stops(.completed) && !settings.stops(.active) && !settings.stops(nil))
        settings.attentionIncludesActive = true
        #expect(settings.stops(.active) && !settings.stops(.idle))
    }

    @Test func theCatalogCarriesSettingsGlyphAndNothingForADefault() {
        var settings = AgentStatusSettings()
        #expect(settings.catalogStatus(.blocked) == (nil, nil))
        settings.set(.blocked, rgb: 0xFF0000, shape: .bell)
        settings.activeStatusColorHex = "not a color"
        #expect(settings.catalogStatus(.blocked) == (.bell, "#FF0000"))
        #expect(settings.catalogStatus(.active) == (nil, nil))
        #expect(settings.catalogStatus(.idle) == (nil, nil))
    }
}
