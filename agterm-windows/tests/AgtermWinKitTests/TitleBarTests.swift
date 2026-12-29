import AgtermWinKit
import Testing

struct TitleBarTests {
    private let bar = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96)

    @Test func actionGroupsPrecedeTheNativeCaptionControls() {
        #expect(TitleBar.Button.trailing == [.scratch, .split, .overlays, .zoom, .dashboard, .quick, .customCommands, .settings] && !bar.shows(.customCommands))
        #expect(bar.span(of: .scratch) == .init(left: 872, right: 912))
        #expect(bar.span(of: .zoom).right + 10 == bar.span(of: .dashboard).left)
        #expect(bar.span(of: .settings).right == bar.span(of: .minimize).left && TitleBar.Button.settings.tip() == "Settings… (Ctrl+,)")
        #expect(bar.span(of: .maximize) == .init(left: 1208, right: 1254))
        #expect(bar.span(of: .close) == .init(left: 1254, right: 1300))
    }

    @Test func theAttentionIndicatorLeadsTheFirstActionGroup() {
        let shown = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, attention: true)
        #expect(shown.trailing.prefix(2) == [.recent, .attention] && shown.span(of: .attention).right == shown.span(of: .scratch).left)
        #expect(shown.span(of: .zoom).right + 10 == shown.span(of: .dashboard).left && shown.title.right < bar.title.right)
        #expect(shown.hit(x: shown.span(of: .attention).left + 1, y: 10, topBorder: 0) == .button(.attention))
        #expect(bar.span(of: .attention).isEmpty && !bar.trailing.contains(.attention))
        #expect(TitleBar.Button.attention.command == .attentionPalette)
    }

    @Test func theDashboardStripsTheBarToItsTitleAndExit() {
        let stripped = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96, attention: true, update: true,
                                windowMark: WindowMark(tint: nil, name: "api"), dashboard: true)
        #expect(stripped.trailing == [.dashboard] && stripped.menuSpans.isEmpty)
        #expect(stripped.span(of: .dashboard) == .init(left: 1122, right: 1162))
        #expect(!stripped.shows(.sidebar) && !stripped.shows(.back) && !stripped.shows(.split) && stripped.shows(.close))
        #expect(stripped.title == .init(left: 50, right: 1112))
        #expect(stripped.hit(x: 300, y: 10, topBorder: 0) == .caption)
        #expect(stripped.hit(x: 1130, y: 10, topBorder: 0) == .button(.dashboard))
    }

    @Test func aHiddenToolbarOnlyResizesOrDragsFromItsStrip() {
        let bare = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, mode: .hidden)
        #expect(bare.contentTop == 4 && bare.menuSpans.isEmpty && !bare.shows(.close) && bare.appIcon.isEmpty)
        #expect(bare.hit(x: 1290, y: 2, topBorder: 8) == .top && bare.hit(x: 1290, y: 2, topBorder: 0) == .caption)
        #expect(bare.hit(x: 10, y: 2, topBorder: 0) == .caption && bare.hit(x: 10, y: 4, topBorder: 0) == .outside)
    }

    @Test func titleClearsTheMenuInTheCombinedCaption() {
        #expect(bar.title == .init(left: 636, right: 822))
        #expect(TitleBar(width: 1300, sidebarWidth: 0, dpi: 96).title.left == 476)
        #expect(TitleBar(width: 200, sidebarWidth: 240, dpi: 96).title.isEmpty)
        #expect(bar.menuSpans.map { MenuBarLayout.titles[$0.index] } == ["Session", "Edit", "View", "Navigate", "Window", "Help"])
    }

    @Test func theToggleEndsTheSidebarAndTheMenuStartsOverTheTerminal() {
        #expect(bar.span(of: .sidebar) == .init(left: 200, right: 240) && bar.menuSpans[0].span.left == 250)
        let hidden = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96)
        #expect(hidden.span(of: .sidebar) == .init(left: 40, right: 80) && hidden.menuSpans[0].span.left == 90)
        let noToggle = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96, elements: [.sidebarToggle, .backForward])
        #expect(noToggle.span(of: .sidebar).isEmpty && noToggle.menuSpans[0].span.left == 50)
        #expect(TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, elements: [.sidebarToggle, .backForward]).menuSpans[0].span.left == 250)
    }

    @Test func spansScaleWithTheMonitor() {
        let scaled = TitleBar(width: 2600, sidebarWidth: 480, dpi: 192)
        #expect(scaled.height == 80 && scaled.contentTop == 80)
        #expect(scaled.title.left == 1272 && scaled.span(of: .sidebar) == .init(left: 400, right: 480))
        #expect(scaled.span(of: .close) == .init(left: 2508, right: 2600))
    }

    @Test func hitSeparatesCombinedCaptionControlsFromContent() {
        #expect(bar.hit(x: 10, y: 20, topBorder: 6) == .appIcon)
        #expect(bar.hit(x: 260, y: 20, topBorder: 6) == .menuTab(0))
        #expect(bar.hit(x: 260, y: 40, topBorder: 6) == .outside)
        #expect(bar.hit(x: 100, y: 20, topBorder: 6) == .caption)
        #expect(bar.hit(x: 700, y: 20, topBorder: 6) == .caption)
        for button in TitleBar.Button.allCases where bar.shows(button) {
            let span = bar.span(of: button)
            #expect(bar.hit(x: (span.left + span.right) / 2, y: 20, topBorder: 6) == .button(button))
        }
        #expect(bar.hit(x: 1299, y: 2, topBorder: 6) == .top)
        #expect(bar.hit(x: 1299, y: 2, topBorder: 0) == .button(.close))
    }

    @Test func captionButtonsWinWhenTheWindowIsNarrow() {
        let narrow = TitleBar(width: 150, sidebarWidth: 240, dpi: 96)
        #expect(narrow.hit(x: 7, y: 20, topBorder: 0) == .appIcon)
        #expect(narrow.hit(x: 20, y: 20, topBorder: 0) == .button(.minimize))
        #expect(narrow.hit(x: 149, y: 20, topBorder: 0) == .button(.close))
    }

    @Test func noTwoButtonsOverlapInANarrowWindow() {
        for width: Int32 in stride(from: 300, through: 1300, by: 20) {
            let bar = TitleBar(width: width * 3 / 2, sidebarWidth: 360, dpi: 144, attention: true, elements: [], update: true,
                               windowMark: WindowMark(tint: nil, name: "work"))
            let spans = TitleBar.Button.allCases.filter(bar.shows).map(bar.span(of:)).filter { !$0.isEmpty } + [bar.appIcon, bar.markSpan(WindowMark(tint: nil, name: "work"))]
            for (index, one) in spans.enumerated() {
                #expect(!spans[(index + 1)...].contains { $0.left < one.right && one.left < $0.right }, "width \(width)")
            }
        }
    }

    @Test func tipsNameTheCommandAndTheKeymapsChord() {
        #expect(TitleBar.Button.scratch.tip([.toggleScratch: "Ctrl+Alt+J"]) == "Scratch (Ctrl+Alt+J)")
        #expect(TitleBar.Button.scratch.tip([.toggleScratch: ""]) == "Scratch")
        #expect(TitleBar.Button.close.tip() == nil)
        #expect(TitleBar.Button.sidebar.command == .toggleSidebar)
        #expect(bar.span(of: .sidebar).right <= bar.menuSpans[0].span.left)
        #expect(TitleBar.Button.dashboard.tip() == "Dashboard (Ctrl+Shift+M)")
        #expect(TitleBar.Button.split.command == .toggleSplit && TitleBar.Button.quick.command == .quickTerminal)
        #expect(TitleBar.Button.allCases.filter(\.isCaption) == [.minimize, .maximize, .close])
    }

    @Test func backAndForwardFollowTheSidebarToggleOnceInterfaceShowsThem() {
        let plain = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96)
        #expect(!plain.shows(.back) && !plain.shows(.forward))
        for sidebarWidth: Int32 in [240, 0] {
            let shown = TitleBar(width: 1300, sidebarWidth: sidebarWidth, dpi: 96, elements: [.customCommands])
            let back = shown.span(of: .back), forward = shown.span(of: .forward)
            #expect(shown.shows(.back) && shown.shows(.forward))
            #expect(back.left == max(sidebarWidth, shown.span(of: .sidebar).right) && forward.left == back.right && !forward.isEmpty)
            #expect(forward.right <= shown.menuSpans[0].span.left)
            #expect(shown.hit(x: (back.left + back.right) / 2, y: 20, topBorder: 6) == .button(.back))
            #expect(shown.hit(x: (forward.left + forward.right) / 2, y: 20, topBorder: 6) == .button(.forward))
        }
        #expect(TitleBar.Button.back.command == .sessionBack && TitleBar.Button.forward.element == .backForward)
        #expect(TitleBar.Button.back.tip() == "Back (Ctrl+Shift+[)")
    }

    @Test func customCommandsSitBeforeSettingsOnceShown() {
        let shown = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, elements: [])
        #expect(shown.trailing.suffix(2) == [.customCommands, .settings] && shown.span(of: .customCommands).right == shown.span(of: .settings).left)
        #expect(shown.span(of: .quick).right == shown.span(of: .customCommands).left)
        #expect(TitleBar.Button.customCommands.tip() == "Custom commands")
        #expect(TitleBar.Button.customCommands.tip([.customCommandPalette: "Ctrl+Shift+U"]) == "Custom commands (Ctrl+Shift+U)")
    }

    @Test func theRecentSessionsButtonLeadsTheBarUntilInterfaceHidesIt() {
        #expect(bar.trailing.first == .recent && bar.span(of: .recent).right == bar.span(of: .scratch).left)
        #expect(TitleBar.Button.recent.element == .recentSessions && TitleBar.Button.recent.tip() == "Recent sessions (Ctrl+Tab)")
        let hidden = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, elements: [.customCommands, .recentSessions, .snoozed])
        #expect(!hidden.shows(.recent) && hidden.trailing.first == .scratch)
    }
}
