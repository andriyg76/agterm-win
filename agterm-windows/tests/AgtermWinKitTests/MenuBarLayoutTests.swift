import AgtermWinKit
import Testing

struct MenuBarLayoutTests {
    @Test func everyMenuFitsOnAWideBar() {
        let spans = MenuBarLayout.menuSpans(origin: 100, limit: 1200, dpi: 96)
        #expect(spans.map(\.index) == Array(MenuBarLayout.titles.indices) && MenuBarLayout.hidden(in: spans).isEmpty)
    }

    @Test func aNarrowBarGathersTheMenusItHasNoRoomForUnderTheOverflowTab() {
        let spans = MenuBarLayout.menuSpans(origin: 230, limit: 586, dpi: 96)
        #expect(spans.last?.index == MenuBarLayout.overflow && spans.last!.span.right <= 586 - 120)
        #expect(spans.map(\.index).dropLast() + MenuBarLayout.hidden(in: spans) == Array(MenuBarLayout.titles.indices))
    }
}
