import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct PageStripTests {
    @Test func aChromelessPageHasNoStrip() {
        let page = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil), chromeless: true)
        #expect(PageStrip.content(page, hideShown: true) == nil)
    }

    @Test func theTitleComesFirstAndALocalSiteShowsItAlone() {
        var page = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil))
        #expect(PageStrip.content(page, hideShown: false) == PageStrip.Content(identity: "report.html", title: nil, trailing: [.close], titleFirst: true))
        page.current = HtmlPageInfo(page: #"C:\work\notes.html"#, title: "Quarterly report", canGoBack: true, canGoForward: false)
        #expect(PageStrip.content(page, hideShown: false)?.identity == "notes.html")
        #expect(PageStrip.content(page, hideShown: false)?.title == "Quarterly report")
        var local = HtmlOverlay(source: .url(URL(string: "http://localhost:3000/")!))
        local.current = HtmlPageInfo(page: "http://localhost:3000/", title: "Dev server", canGoBack: false, canGoForward: false)
        #expect(PageStrip.content(local, hideShown: false).map { [$0.identity, $0.title] } == ["Dev server", nil])
    }

    @Test func aTitleThatRepeatsTheIdentityIsLeftOut() {
        var page = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil))
        page.current = HtmlPageInfo(page: #"C:\work\report.html"#, title: "report.html", canGoBack: false, canGoForward: false)
        #expect(PageStrip.content(page, hideShown: false)?.title == nil)
    }

    @Test func hideShowsOnlyWithTheOverlaysButton() {
        let page = HtmlOverlay(source: .url(URL(string: "https://example.com/a")!))
        #expect(PageStrip.content(page, hideShown: true)?.buttons == [.hide, .close])
        #expect(PageStrip.content(page, hideShown: false)?.buttons == [.close])
    }

    @Test func navigationAddsHistoryAndTheSourcesSharingButtonsInTheMacsOrder() {
        let file = HtmlOverlay(source: .file(path: #"C:\work\report.html"#, grantRoot: nil), navigation: true)
        let fileStrip = PageStrip.content(file, hideShown: true)
        #expect(fileStrip?.leading == [.back, .forward, .reload])
        #expect(fileStrip?.trailing == [.browser, .reveal, .hide, .close])
        let web = HtmlOverlay(source: .url(URL(string: "https://example.com/a")!), navigation: true)
        #expect(PageStrip.content(web, hideShown: false)?.trailing == [.browser, .copyLink, .close])
        let markdown = HtmlOverlay(source: .markdown(path: #"C:\work\a.md"#), navigation: true)
        #expect(PageStrip.content(markdown, hideShown: false)?.trailing == [.close])
    }

    @Test func historyThePageLacksIsDisabled() {
        var page = HtmlOverlay(source: .url(URL(string: "https://example.com/a")!), navigation: true)
        #expect(PageStrip.content(page, hideShown: false)?.disabled == [.back, .forward])
        page.current = HtmlPageInfo(page: "https://example.com/b", title: nil, canGoBack: true, canGoForward: false)
        #expect(PageStrip.content(page, hideShown: false)?.disabled == [.forward])
    }

    @Test func buttonsSitAtTheEdgesAndScaleWithTheWindow() {
        let normal = PageStrip.Layout(width: 400, dpi: 96, trailing: 2)
        #expect(normal.buttons == [.init(left: 336, right: 358), .init(left: 368, right: 390)])
        #expect(normal.label == .init(left: 10, right: 326))
        #expect(normal.buttonTop == 4 && normal.buttonBottom == 24)
        #expect(PageStrip.height(dpi: 96) == 29)
        let doubled = PageStrip.Layout(width: 800, dpi: 192, trailing: 2)
        #expect(doubled.buttons == [.init(left: 672, right: 716), .init(left: 736, right: 780)])
        #expect(PageStrip.height(dpi: 192) == 57)
    }

    @Test func leadingButtonsStartAtTheLeftAndPushTheLabelRight() {
        let layout = PageStrip.Layout(width: 400, dpi: 96, leading: 3, trailing: 1)
        #expect(Array(layout.buttons.prefix(3)) == [.init(left: 10, right: 32), .init(left: 42, right: 64), .init(left: 74, right: 96)])
        #expect(layout.buttons.last == .init(left: 368, right: 390))
        #expect(layout.label == .init(left: 106, right: 358))
    }

    @Test func aClickHitsAButtonOnlyInsideIt() {
        let layout = PageStrip.Layout(width: 400, dpi: 96, trailing: 2)
        #expect(layout.button(x: 370, y: 10) == 1)
        #expect(layout.button(x: 340, y: 10) == 0)
        #expect(layout.button(x: 362, y: 10) == nil)
        #expect(layout.button(x: 370, y: 2) == nil)
        #expect(layout.button(x: 100, y: 10) == nil)
    }

    @Test func aNarrowStripKeepsTheButtonsAndShrinksTheLabel() {
        let layout = PageStrip.Layout(width: 60, dpi: 96, trailing: 2)
        #expect(layout.label.right == layout.label.left)
        #expect(layout.buttons.count == 2)
    }
}
