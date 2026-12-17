import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct NativeSplitTests {
    @Test func ratiosClampAsOnAMac() {
        #expect(NativeSplit.clamp(0) == 0.05 && NativeSplit.clamp(2) == 0.95 && NativeSplit.clamp(.nan) == 0.5)
    }

    @Test func aShownSplitSharesTheAreaAroundItsDivider() {
        let area = NativeOverlay.Rect(x: 240, y: 36, width: 1004, height: 600)
        let layout = PaneLayout(area: area, split: NativeSplit(axis: .leftRight, ratio: 0.5), divider: 4)
        #expect(layout.primary == .init(x: 240, y: 36, width: 500, height: 600))
        #expect(layout.divider == .init(x: 740, y: 36, width: 4, height: 600))
        #expect(layout.split == .init(x: 744, y: 36, width: 500, height: 600))
        #expect(layout.onDivider(x: 741, y: 100) && !layout.onDivider(x: 700, y: 100) && layout.onDivider(x: 738, y: 100, slop: 2))
        let rows = PaneLayout(area: area, split: NativeSplit(axis: .topBottom, ratio: 0.25), divider: 4)
        #expect(rows.primary?.height == 149 && rows.split?.y == 36 + 149 + 4)
    }

    @Test func aHiddenSplitShowsTheFocusedPaneAlone() {
        let area = NativeOverlay.Rect(x: 0, y: 0, width: 100, height: 100)
        let focusedSplit = PaneLayout(area: area, split: NativeSplit(shown: false, focused: true), divider: 4)
        #expect(focusedSplit.split == area && focusedSplit.primary == nil && focusedSplit.divider == nil)
        #expect(PaneLayout(area: area, split: nil, divider: 4).primary == area)
    }

    @Test func aDragPutsTheDividersMiddleUnderThePointer() {
        let area = NativeOverlay.Rect(x: 100, y: 0, width: 404, height: 100)
        #expect(PaneLayout.ratio(at: 302, 50, area: area, axis: .leftRight, divider: 4) == 0.5)
        #expect(PaneLayout.ratio(at: 0, 50, area: area, axis: .leftRight, divider: 4) == 0.05)
    }

    @Test func panesParseAsOnAMacAndTheScratchIsOnScreenFirst() {
        #expect(NativePane(controlName: "top") == .primary && NativePane(controlName: "bottom") == .split)
        #expect(NativePane(controlName: "scratch") == .scratch && NativePane(controlName: "overlay") == nil)
        #expect(NativePane.onScreen(split: NativeSplit(focused: true), scratchShown: false) == .split)
        #expect(NativePane.onScreen(split: NativeSplit(focused: true), scratchShown: true) == .scratch)
        #expect(NativePane.onScreen(split: nil, scratchShown: false) == .primary)
    }
}

struct NativeDashboardTests {
    @Test func cardsFillTheGridRowByRowWithTheGapAroundThem() {
        let metrics = NativeDashboard.Metrics(dpi: 96)
        let cells = NativeDashboard.cells(in: .init(x: 0, y: 40, width: 336, height: 236), count: 3, metrics: metrics)
        #expect(cells.count == 3)
        #expect(cells[0].frame == .init(x: 12, y: 52, width: 150, height: 100))
        #expect(cells[1].frame.x == 174 && cells[2].frame.y == 164 && cells[2].frame.width == 150)
        // inside the rounded corners, and above the chip's upper half
        #expect(cells[0].terminal == .init(x: 15, y: 55, width: 144, height: 86))
        #expect(NativeDashboard.cell(at: 175, 60, in: cells) == 1 && NativeDashboard.cell(at: 165, 60, in: cells) == nil)
    }

    @Test func lengthsScaleWithTheWindowsDPI() {
        let metrics = NativeDashboard.Metrics(dpi: 192)
        #expect(metrics.gap == 24 && metrics.chipHeight == 36 && metrics.chipDrop == 16)
        #expect(metrics.radius == 12 && metrics.ring == 3)
        let large = NativeDashboard.cells(in: .init(x: 0, y: 0, width: 672, height: 472), count: 3, metrics: metrics)
        #expect(large[0].frame == .init(x: 24, y: 24, width: 300, height: 200))
    }

    @Test func theChipStraddlesTheBottomRightFrameLine() {
        let metrics = NativeDashboard.Metrics(dpi: 96)
        let cell = NativeDashboard.cells(in: .init(x: 0, y: 0, width: 324, height: 224), count: 1, metrics: metrics)[0]
        let chip = NativeDashboard.chip(of: cell, textWidth: 40, metrics: metrics)
        #expect(chip == .init(x: 254, y: 202, width: 52, height: 18))
        #expect(chip.y < cell.frame.y + cell.frame.height && chip.y + chip.height > cell.frame.y + cell.frame.height)
        #expect(chip.y >= cell.terminal.y + cell.terminal.height)
        #expect(NativeDashboard.chip(of: cell, textWidth: 1000, metrics: metrics).width == 288)
        #expect(NativeDashboard.labelLimit(of: cell, metrics: metrics) == 276)
    }

    @Test func aLongNameLosesItsMiddleAndKeepsThePaneArrow() {
        let width = { (text: String) in Int32(text.count) }
        #expect(NativeDashboard.middleTruncated("short", limit: 10, width: width) == "short")
        let cut = NativeDashboard.middleTruncated("a-very-long-session-name \u{25B6}", limit: 11, width: width)
        #expect(cut == "a-ver\u{2026}ame \u{25B6}" && cut.count == 11)
        #expect(NativeDashboard.middleTruncated("abc", limit: 0, width: width) == "\u{2026}")
    }

    @Test func aStatusFillsTheChipWithTheSidebarsColorUnderReadableText() {
        let blocked = NativeDashboard.chip(indicator: AgentIndicator(status: .blocked), statusRGB: 0xFF9F0A, highlighted: false,
                                           idleFill: 0x264F78, idleText: 0xFFFFFF)
        #expect(blocked == .init(fill: 0xFF9F0A, text: 0x000000, wash: nil))
        let dark = NativeDashboard.chip(indicator: AgentIndicator(status: .active, blink: true), statusRGB: 0x202060, highlighted: true,
                                        idleFill: 0x264F78, idleText: 0xFFFFFF)
        #expect(dark.text == 0xFFFFFF && dark.wash == 0x000000)
        #expect(dark.fill(wash: 0) == 0x202060 && dark.fill(wash: 1) == 0x000000)
        let settings = AgentStatusSettings()
        let indicator = AgentIndicator(status: .completed, color: "#123456")
        #expect(settings.glyph(indicator)?.rgb == 0x123456)
    }

    @Test func anIdleChipTakesTheSelectionColorsMutedOffTheHighlight() {
        let lit = NativeDashboard.chip(indicator: AgentIndicator(), statusRGB: nil, highlighted: true, idleFill: 0x000000, idleText: 0xFFFFFF)
        #expect(lit == .init(fill: 0x000000, text: 0xFFFFFF, wash: nil))
        let unlit = NativeDashboard.chip(indicator: AgentIndicator(blink: true), statusRGB: 0x30D158, highlighted: false,
                                         idleFill: 0x000000, idleText: 0xFFFFFF)
        #expect(unlit.fill == 0x000000 && unlit.text == 0x8C8C8C && unlit.wash == nil)
        var theme = TerminalTheme()
        theme.selectionBackground = 0x264F78
        theme.selectionForeground = 0xEEEEEE
        let selection = NativeDashboard.idleColors(theme: theme, background: 0, chromeText: 0xFFFFFF)
        #expect(selection.fill == 0x264F78 && selection.text == 0xEEEEEE)
        let wash = NativeDashboard.idleColors(theme: nil, background: 0, chromeText: 0xFFFFFF)
        #expect(wash.fill == 0x383838 && wash.text == 0xFFFFFF)
        #expect(NativeDashboard.border(background: 0, chromeText: 0xFFFFFF) == 0x1F1F1F)
    }

    @Test func theWashPulsesInAndOutOnTheClock() {
        #expect(NativeDashboard.washLevel(milliseconds: 0) == 0)
        #expect(abs(NativeDashboard.washLevel(milliseconds: 450) - 0.75) < 1e-9)
        #expect(abs(NativeDashboard.washLevel(milliseconds: 225) - 0.375) < 1e-9)
        #expect(NativeDashboard.washLevel(milliseconds: 900) == 0)
        #expect(NativeDashboard.washLevel(milliseconds: 1350) == NativeDashboard.washLevel(milliseconds: 450))
    }

    @Test func membersExpandSplitsDropRepeatsAndCapAtNine() {
        let split = UUID(), plain = UUID()
        let both = NativeDashboard.members(for: [.init(session: split, pane: nil), .init(session: split, pane: .primary), .init(session: plain, pane: nil)],
                                           hasSplit: { $0 == split })
        #expect(both.members.map(\.surface) == [.primary, .split, .primary] && both.dropped == 0)
        let many = NativeDashboard.members(for: (0..<6).map { _ in .init(session: UUID(), pane: nil) }, hasSplit: { _ in true })
        #expect(many.members.count == 9 && many.dropped == 3)
    }

    @Test func aSplitCellsChipPointsAtItsPane() {
        let id = UUID()
        let split = DashboardMember(session: id, surface: .split), primary = DashboardMember(session: id, surface: .primary)
        #expect(NativeDashboard.label(name: "api", member: split, split: .topBottom) == "api \u{25BC}")
        #expect(NativeDashboard.label(name: "api", member: primary, split: .topBottom) == "api \u{25B2}")
        #expect(NativeDashboard.label(name: "api", member: primary, split: .leftRight) == "api \u{25C0}")
        #expect(NativeDashboard.label(name: "api", member: split, split: .leftRight) == "api \u{25B6}")
        #expect(NativeDashboard.label(name: "api", member: primary, split: nil) == "api")
    }

    @Test func theQuickPanelSitsOnTheMonitorCappedAsOnAMac() {
        let large = QuickPanel.frame(work: .init(x: 0, y: 0, width: 2560, height: 1400), dpi: 96)
        #expect(large.width == 1100 && large.height == 700 && large.x == 730 && large.y == 48)
        let small = QuickPanel.frame(work: .init(x: 1920, y: 0, width: 1000, height: 600), dpi: 96)
        #expect(small.width == 900 && small.height == 540 && small.x == 1970)
        #expect(QuickPanel.frame(work: .init(x: 0, y: 0, width: 5120, height: 2800), dpi: 192).width == 2200)
    }
}

// the MRU grid draws from the navigation scope, as upstream's recentSessions(limit:) does (umputun/agterm#1238, #692)
@MainActor
struct NativeDashboardScopeTests {
    private let store = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))

    @Test func theWorkspaceFilterLimitsTheGrid() throws {
        let work = store.addWorkspace(name: "work")
        let personal = store.addWorkspace(name: "personal")
        let inSet = try #require(store.addSession(toWorkspace: work.id, cwd: "C:\\a"))
        let hidden = try #require(store.addSession(toWorkspace: personal.id, cwd: "C:\\b"))
        store.setFocusMembership(work.id, member: true)
        store.setFocusEnabled(true)
        #expect(NativeDashboard.mruSessions(recent: [hidden.id, inSet.id], store: store) == [inSet.id])
        #expect(NativeDashboard.mruSessions(recent: [hidden.id], store: store, fill: true) == [inSet.id])
    }

    @Test func theFlaggedViewLimitsTheGridAndPagesStayOut() throws {
        let work = store.addWorkspace(name: "work")
        let flagged = try #require(store.addSession(toWorkspace: work.id, cwd: "C:\\a"))
        let other = try #require(store.addSession(toWorkspace: work.id, cwd: "C:\\b"))
        let page = try #require(store.addSession(toWorkspace: work.id, cwd: "C:\\p", content: .page))
        store.setFlag(true, forSessions: [flagged.id, page.id])
        store.setSidebarMode(.flagged)
        #expect(NativeDashboard.mruSessions(recent: [page.id, other.id, flagged.id], store: store) == [flagged.id])
    }

    @Test func anEmptyScopeGivesNothing() throws {
        let work = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: work.id, cwd: "C:\\a"))
        store.setSidebarMode(.flagged)
        #expect(NativeDashboard.mruSessions(recent: [session.id], store: store, fill: true).isEmpty)
    }
}
