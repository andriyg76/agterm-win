import Testing
@testable import agtermCore

struct PaneMuteTests {
    @Test func onlyTheUnfocusedPaneOfAShownSplitIsWashed() {
        #expect(PaneMute.opacity(strength: nil, splitShown: true, focused: false, backdrop: false) == AppSettings.muteOpacity(strength: 5))
        #expect(PaneMute.opacity(strength: nil, splitShown: true, focused: true, backdrop: false) == 0)
        #expect(PaneMute.opacity(strength: nil, splitShown: false, focused: false, backdrop: false) == 0)
    }

    @Test func aFloatingOverlayWashesEveryPaneOnce() {
        let washed = PaneMute.opacity(strength: 10, splitShown: true, focused: true, backdrop: true)
        #expect(washed == AppSettings.muteOpacity(strength: 10))
        #expect(PaneMute.opacity(strength: 10, splitShown: true, focused: false, backdrop: true) == washed)
    }

    @Test func strengthZeroTurnsTheMuteOff() {
        #expect(PaneMute.opacity(strength: 0, splitShown: true, focused: false, backdrop: true) == 0)
    }

    @Test func aTranslucentWindowScalesTheWash() {
        #expect(PaneMute.opacity(strength: 5, splitShown: true, focused: false, backdrop: false, windowOpacity: 0.5)
            == AppSettings.muteOpacity(strength: 5) * 0.5)
    }

    @Test func onlyAShownFloatingProgramOrPageIsABackdrop() {
        #expect(PaneMute.backdrop(shown: true, sizePercent: 75))
        #expect(!PaneMute.backdrop(shown: true, sizePercent: nil))
        #expect(!PaneMute.backdrop(shown: true, sizePercent: 100))
        #expect(!PaneMute.backdrop(shown: false, sizePercent: 75))
        #expect(!PaneMute.backdrop(shown: true, sizePercent: 40, hud: true))
    }
}
