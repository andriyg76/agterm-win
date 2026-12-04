import Foundation
import Testing
@testable import agtermCore

@Suite struct HtmlPageLocationTests {
    private let filePage = HtmlOverlay(source: .file(path: "/work/site/index.html", grantRoot: nil), navigation: true)
    private let webPage = HtmlOverlay(source: .url(URL(string: "https://example.com/start")!), navigation: true)

    @Test func theShownAddressIsThePageUnlessTheAppMadeIt() {
        let other = URL(fileURLWithPath: "/work/site/about.html")
        #expect(HtmlPageLocation.page(filePage, shown: other) == other)
        #expect(HtmlPageLocation.page(filePage, shown: nil) == URL(fileURLWithPath: "/work/site/index.html"))
        #expect(HtmlPageLocation.page(filePage, shown: URL(string: "about:blank")) == URL(fileURLWithPath: "/work/site/index.html"))
        #expect(HtmlPageLocation.page(webPage, shown: URL(string: "data:text/html,x")) == URL(string: "https://example.com/start"))
        let replica = HtmlOverlay(source: .replica(path: "/srv/site/a.html", content: .html))
        #expect(HtmlPageLocation.page(replica, shown: URL(fileURLWithPath: "/tmp/copy.html")) == URL(fileURLWithPath: "/srv/site/a.html"))
    }

    @Test func aFilePageIsReportedByItsPathAndAWebPageByItsAddress() {
        let file = HtmlPageLocation.pageInfo(filePage, shown: URL(fileURLWithPath: "/work/site/about.html"), title: "",
                                             canGoBack: true, canGoForward: false)
        #expect(file == HtmlPageInfo(page: "/work/site/about.html", title: nil, canGoBack: true, canGoForward: false))
        let web = HtmlPageLocation.pageInfo(webPage, shown: URL(string: "https://example.com/next"), title: "Next",
                                            canGoBack: true, canGoForward: true)
        #expect(web == HtmlPageInfo(page: "https://example.com/next", title: "Next", canGoBack: true, canGoForward: true))
    }

    @Test func theBrowserTakesAFilesOwnFileAndAWebPageWhileItIsOnTheWeb() {
        #expect(HtmlPageLocation.browserURL(filePage, shown: URL(fileURLWithPath: "/work/site/about.html"))
            == URL(fileURLWithPath: "/work/site/index.html"))
        #expect(HtmlPageLocation.browserURL(webPage, shown: URL(string: "https://example.com/next"))
            == URL(string: "https://example.com/next"))
        #expect(HtmlPageLocation.browserURL(webPage, shown: URL(string: "about:blank")) == URL(string: "https://example.com/start"))
        #expect(HtmlPageLocation.browserURL(HtmlOverlay(source: .unreadable(reason: "gone")), shown: nil) == nil)
    }

    @Test func revealSelectsTheFileShownAndOnlyForAFilePage() {
        let other = URL(fileURLWithPath: "/work/site/about.html")
        #expect(HtmlPageLocation.revealURL(filePage, shown: other) == other)
        #expect(HtmlPageLocation.revealURL(webPage, shown: nil) == nil)
        #expect(HtmlPageLocation.revealURL(HtmlOverlay(source: .markdown(path: "/work/a.md")), shown: nil) == nil)
    }

    @Test func navigationIsRefusedAsTheMacRefusesIt() {
        #expect(HtmlPageLocation.navigationRefusal(.back, overlay: webPage, canGoBack: false, canGoForward: true)
            == OverlayHtmlError.noHistory(.back))
        #expect(HtmlPageLocation.navigationRefusal(.forward, overlay: webPage, canGoBack: false, canGoForward: true) == nil)
        #expect(HtmlPageLocation.navigationRefusal(.browser, overlay: HtmlOverlay(source: .markdown(path: "/work/a.md")),
                                                   canGoBack: false, canGoForward: false) == OverlayHtmlError.markdownInOverlay)
        #expect(HtmlPageLocation.navigationRefusal(.browser, overlay: webPage, canGoBack: false, canGoForward: false) == nil)
        #expect(HtmlPageLocation.navigationRefusal(.finder, overlay: webPage, canGoBack: false, canGoForward: false)
            == OverlayHtmlError.finderRequiresFile)
        #expect(HtmlPageLocation.navigationRefusal(.finder, overlay: HtmlOverlay(source: .replica(path: "/srv/a.html", content: .html)),
                                                   canGoBack: false, canGoForward: false) == OverlayHtmlError.remoteFile)
        #expect(HtmlPageLocation.navigationRefusal(.finder, overlay: filePage, canGoBack: false, canGoForward: false) == nil)
    }
}
