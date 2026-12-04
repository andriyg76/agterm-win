import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct PageStripTests {
    @Test func aChromelessPageHasNoStrip() {
        let page = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil), chromeless: true)
        #expect(PageStrip.content(page, hideShown: true) == nil)
    }

    @Test func theIdentityNamesTheSourceAndTheTitleFollowsDimmed() {
        var page = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil))
        #expect(PageStrip.content(page, hideShown: false) == PageStrip.Content(identity: "report.html", title: nil, buttons: [.close]))
        // the page view reports its title as the current page, which must not rename the source
        page.current = HtmlPageInfo(page: "Quarterly report", title: "Quarterly report", canGoBack: false, canGoForward: false)
        #expect(PageStrip.content(page, hideShown: false)?.identity == "report.html")
        #expect(PageStrip.content(page, hideShown: false)?.title == "Quarterly report")
    }

    @Test func aTitleThatRepeatsTheIdentityIsLeftOut() {
        var page = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil))
        page.current = HtmlPageInfo(page: "report.html", title: "report.html", canGoBack: false, canGoForward: false)
        #expect(PageStrip.content(page, hideShown: false)?.title == nil)
    }

    @Test func hideShowsOnlyWithTheOverlaysButton() {
        let page = HtmlOverlay(source: .url(URL(string: "https://example.com/a")!))
        #expect(PageStrip.content(page, hideShown: true)?.buttons == [.hide, .close])
        #expect(PageStrip.content(page, hideShown: false)?.buttons == [.close])
    }

    @Test func buttonsSitAtTheRightEdgeAndScaleWithTheWindow() {
        let normal = PageStrip.Layout(width: 400, dpi: 96, buttonCount: 2)
        #expect(normal.buttons == [.init(left: 336, right: 358), .init(left: 368, right: 390)])
        #expect(normal.label == .init(left: 10, right: 326))
        #expect(normal.buttonTop == 4 && normal.buttonBottom == 24)
        #expect(PageStrip.height(dpi: 96) == 29)
        let doubled = PageStrip.Layout(width: 800, dpi: 192, buttonCount: 2)
        #expect(doubled.buttons == [.init(left: 672, right: 716), .init(left: 736, right: 780)])
        #expect(PageStrip.height(dpi: 192) == 57)
    }

    @Test func aClickHitsAButtonOnlyInsideIt() {
        let layout = PageStrip.Layout(width: 400, dpi: 96, buttonCount: 2)
        #expect(layout.button(x: 370, y: 10) == 1)
        #expect(layout.button(x: 340, y: 10) == 0)
        #expect(layout.button(x: 362, y: 10) == nil)
        #expect(layout.button(x: 370, y: 2) == nil)
        #expect(layout.button(x: 100, y: 10) == nil)
    }

    @Test func aNarrowStripKeepsTheButtonsAndShrinksTheLabel() {
        let layout = PageStrip.Layout(width: 60, dpi: 96, buttonCount: 2)
        #expect(layout.label.right == layout.label.left)
        #expect(layout.buttons.count == 2)
    }
}
