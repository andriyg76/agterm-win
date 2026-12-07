import AgtermWinKit
import Testing

struct WindowTagTests {
    @Test func optionalColorBuildsAbsentTag() {
        #expect(WindowTag(color: nil, label: nil) == nil)
        #expect(WindowTag(color: .named(.teal), label: "prod") == WindowTag(color: .named(.teal), label: "prod"))
        #expect(WindowTag(color: .named(.teal), label: "") == WindowTag(color: .named(.teal)))
    }

    @Test func hiddenSidebarPushesToggleAfterTag() {
        let tag = WindowTag(color: .named(.red), label: "api")
        let bar = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96, windowTag: tag)
        #expect(bar.tagSpan(tag: tag).left == 40)
        #expect(bar.span(of: .sidebar).left >= bar.tagSpan(tag: tag).right)
        let plain = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96)
        #expect(plain.span(of: .sidebar).left == 40)
    }

    @Test func colorOnlyTagIsNarrowerThanLabeled() {
        let color = WindowTag(color: .named(.mint))
        let labeled = WindowTag(color: .named(.mint), label: "prod")
        let bar = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96, windowTag: color)
        #expect(bar.tagSpan(tag: color).right < bar.tagSpan(tag: labeled).right)
    }
}