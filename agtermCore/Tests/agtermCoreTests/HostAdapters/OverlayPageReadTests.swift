import Foundation
import Testing
@testable import agtermCore

struct OverlayPageReadTests {
    private let web = HtmlOverlay(source: .url(URL(string: "https://example.com/start")!))
    private let next = URL(string: "https://example.com/next")

    @Test func aReplyBecomesTheDocument() {
        let reply: [String: Any] = ["title": "Next", "bytes": 13, "body": "<html></html>"]
        #expect(OverlayPageRead.outcome(reply: reply, overlay: web, shown: next, visibleText: false)
            == .read(ControlPageDocument(page: "https://example.com/next", title: "Next", html: "<html></html>", text: nil)))
        #expect(OverlayPageRead.outcome(reply: reply, overlay: web, shown: next, visibleText: true)
            == .read(ControlPageDocument(page: "https://example.com/next", title: "Next", html: nil, text: "<html></html>")))
    }

    @Test func aFilePageNamesItsFile() {
        let file = HtmlOverlay(source: .file(path: "/tmp/page.html", grantRoot: nil))
        let reply: [String: Any] = ["title": "", "bytes": 0, "body": ""]
        #expect(OverlayPageRead.outcome(reply: reply, overlay: file, shown: nil, visibleText: true)
            == .read(ControlPageDocument(page: "/tmp/page.html", title: nil, html: nil, text: "")))
        // a page served from a virtual host is named by the file the host records, never the host's address
        let served = ["title": "", "bytes": 0, "body": ""] as [String: Any]
        #expect(OverlayPageRead.outcome(reply: served, overlay: file, shown: URL(fileURLWithPath: "/tmp/page.html"), visibleText: true)
            == .read(ControlPageDocument(page: "/tmp/page.html", title: nil, html: nil, text: "")))
    }

    @Test func aBodyOverTheLimitIsRefusedWithItsSize() {
        let reply: [String: Any] = ["title": "Big", "bytes": 5_000_000, "body": NSNull()]
        #expect(OverlayPageRead.outcome(reply: reply, overlay: web, shown: next, visibleText: false) == .tooLarge(5_000_000))
    }

    @Test func noReplyOrAMalformedOneIsUnreadable() {
        #expect(OverlayPageRead.outcome(reply: nil, overlay: web, shown: next, visibleText: false) == .failed)
        #expect(OverlayPageRead.outcome(reply: ["title": "x", "body": "x"], overlay: web, shown: next, visibleText: false) == .failed)
    }

    @Test func onlyALoadedFileOrWebPageIsRead() {
        var page = web
        #expect(OverlayPageRead.refusal(page) == OverlayHtmlError.pageNotLoaded)
        page.loadState = .failed
        page.loadError = "offline"
        #expect(OverlayPageRead.refusal(page) == OverlayHtmlError.pageFailed("offline"))
        page.loadState = .loaded
        #expect(OverlayPageRead.refusal(page) == nil)
        var image = HtmlOverlay(source: .image(path: "/tmp/shot.png"))
        image.loadState = .loaded
        #expect(OverlayPageRead.refusal(image) == OverlayHtmlError.pageKind)
    }

    @Test func eachOutcomeGivesTheMacsReply() {
        let id = UUID()
        let document = ControlPageDocument(page: "https://example.com/", title: nil, html: "<html></html>", text: nil)
        let read = OverlayPageRead.response(.read(document), session: id, visibleText: false)
        #expect(read.ok && read.result?.document == document && read.result?.id == id.uuidString)
        #expect(OverlayPageRead.response(.tooLarge(9), session: id, visibleText: true).error == OverlayHtmlError.pageTooLarge(9, text: true))
        #expect(OverlayPageRead.response(.noAnswer, session: id, visibleText: false).error == OverlayHtmlError.pageNoAnswer)
        #expect(OverlayPageRead.response(.failed, session: id, visibleText: false).error == OverlayHtmlError.pageUnreadable)
    }
}
