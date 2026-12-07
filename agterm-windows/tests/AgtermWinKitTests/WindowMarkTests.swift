import agtermCore
import Testing
import AgtermWinKit

struct WindowMarkTests {
    @Test func nothingToShowIsNoMark() {
        #expect(WindowMark(tint: nil, name: nil) == nil)
        #expect(WindowMark(tint: nil, name: "") == nil)
    }

    @Test func aTintOnTheNameIsACapsuleAndEveryOtherTintADot() {
        let named = SidebarTint(color: .teal, parts: [.name])
        #expect(WindowMark(tint: named, name: "prod")?.paintParts == 2)
        #expect(WindowMark(tint: SidebarTint(color: .teal, parts: [.icon, .name]), name: "prod")?.paintParts == 2)
        #expect(WindowMark(tint: SidebarTint(color: .teal), name: "prod")?.paintParts == 1)
        #expect(WindowMark(tint: named, name: nil)?.paintParts == 1)
        #expect(WindowMark(tint: nil, name: "prod")?.paintParts == 0)
    }

    @Test func theMarkPushesTheSidebarToggleRightWhenTheSidebarIsHidden() {
        let mark = WindowMark(tint: SidebarTint(color: .red, parts: [.name]), name: "api")
        let bar = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96, windowMark: mark)
        let plain = TitleBar(width: 1300, sidebarWidth: 0, dpi: 96)
        #expect(bar.markSpan(mark).left == bar.appIcon.right)
        #expect(bar.span(of: .sidebar).left == bar.markSpan(mark).right)
        #expect(bar.span(of: .sidebar).left > plain.span(of: .sidebar).left)
    }
}
