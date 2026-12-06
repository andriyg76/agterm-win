import AgtermWinKit
import Foundation
import Testing

struct SessionSwitcherTests {
    private let ids = (0..<4).map { _ in UUID() }

    @Test func aCycleStartsOnThePreviousSessionAndWrapsBothWays() {
        var switcher = SessionSwitcher()
        switcher.begin(ids)
        #expect(switcher.isActive && switcher.current == ids[1])
        switcher.advance()
        switcher.advance()
        switcher.advance()
        #expect(switcher.current == ids[0])
        switcher.advance(reverse: true)
        #expect(switcher.current == ids[3])
        switcher.end()
        #expect(!switcher.isActive && switcher.current == nil)
    }

    @Test func oneSessionGivesNothingToSwitchTo() {
        var switcher = SessionSwitcher()
        switcher.begin([ids[0]])
        #expect(!switcher.isActive)
    }

    @Test func aSessionClosedDuringTheHoldCommitsNothing() {
        var switcher = SessionSwitcher()
        switcher.begin(ids)
        #expect(switcher.commitTarget(open: Set(ids)) == ids[1])
        #expect(switcher.commitTarget(open: [ids[0], ids[2]]) == nil)
    }

    @Test func candidatesFollowTheSidebarScopeAndTheCap() {
        let many = (0..<14).map { _ in UUID() }
        #expect(SessionSwitcher.candidates(recent: many, navigable: many.reversed()) == Array(many.prefix(10)))
        #expect(SessionSwitcher.candidates(recent: ids, navigable: [ids[2], ids[0]]) == [ids[0], ids[2]])
        #expect(SessionSwitcher.menuCandidates(recent: ids, navigable: ids, selected: ids[0]) == Array(ids.dropFirst()))
    }

    @Test func aZoomTheDashboardAPickOrAPaletteBlocksTheSwitch() {
        #expect(SessionSwitcher.canSwitch(zoomed: false, dashboardOpen: false, modalPending: false, paletteOpen: false))
        #expect(!SessionSwitcher.canSwitch(zoomed: true, dashboardOpen: false, modalPending: false, paletteOpen: false))
        #expect(!SessionSwitcher.canSwitch(zoomed: false, dashboardOpen: true, modalPending: false, paletteOpen: false))
        #expect(!SessionSwitcher.canSwitch(zoomed: false, dashboardOpen: false, modalPending: true, paletteOpen: false))
        #expect(!SessionSwitcher.canSwitch(zoomed: false, dashboardOpen: false, modalPending: false, paletteOpen: true))
    }

    @Test func keysAreCtrlTabEscDuringACycleAndTheLastCtrlRelease() {
        func key(_ vk: Int32, down: Bool = true, control: Bool = true, shift: Bool = false, alt: Bool = false, active: Bool = false) -> SessionSwitcher.Key? {
            SessionSwitcher.key(virtualKey: vk, down: down, control: control, shift: shift, alt: alt, win: false, active: active)
        }
        #expect(key(0x09) == .cycle(reverse: false) && key(0x09, shift: true) == .cycle(reverse: true))
        #expect(key(0x09, alt: true) == nil && key(0x09, control: false) == nil)
        #expect(key(0x1B, control: false, active: true) == .cancel && key(0x1B, control: false) == nil)
        #expect(key(0xA2, down: false, control: false, active: true) == .release)
        #expect(key(0x11, down: false, control: true, active: true) == nil && key(0x11, down: false, control: false) == nil)
    }
}
