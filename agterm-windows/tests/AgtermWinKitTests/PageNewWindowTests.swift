import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct PageNewWindowTests {
    @Test func parsesTheShimsMessage() throws {
        let request = try #require(PageNewWindow.parse(#"{"url":"https://example.com/a?b=1","user":true}"#))
        #expect(request.url.absoluteString == "https://example.com/a?b=1")
        #expect(request.userActivated)
        #expect(PageNewWindow.parse(#"{"url":"https://example.com/","user":false}"#)?.userActivated == false)
    }

    @Test(arguments: [#"{"agtermPageEscape":true}"#, #"{"url":"https://example.com/"}"#, "null", "not json"])
    func refusesAnythingElse(_ json: String) {
        #expect(PageNewWindow.parse(json) == nil)
    }

    @Test func reservesATokenNoOtherMessageUses() {
        #expect(PageNewWindow.token > 0)
        #expect(PageNewWindow.token == Int64.max)
    }

    @Test(arguments: [
        (HtmlSource.file(path: "/tmp/a.html", grantRoot: nil), true), (.url(URL(string: "http://localhost:5001/")!), true),
        (.markdown(path: "/tmp/a.md"), true), (.document(path: "/tmp/a.html"), true),
        (.replica(path: "/r/a.html", content: .html), true), (.text(path: "/tmp/app.log", line: nil), false),
    ])
    func aClickedWebLinkOpensOutsideButNotFromATextPage(_ source: HtmlSource, _ opens: Bool) {
        let page = HtmlOverlay(source: source)
        let click = PageNewWindow(url: URL(string: "https://example.com/doc")!, userActivated: true)
        #expect(click.decision(for: page) == (opens ? .openExternal : .cancel))
    }

    @Test(arguments: ["https://example.com/", "http://example.com/", "file:///C:/Users/me/a.html", "about:blank", "javascript:alert(1)"])
    func aWindowNoUserAskedForIsCancelled(_ address: String) {
        let page = HtmlOverlay(source: .file(path: "/tmp/a.html", grantRoot: nil))
        #expect(PageNewWindow(url: URL(string: address)!, userActivated: false).decision(for: page) == .cancel)
    }

    @Test(arguments: ["file:///C:/Users/me/a.html", "about:blank", "javascript:alert(1)", "mailto:me@example.com"])
    func onlyWebAddressesOpenOutside(_ address: String) {
        let page = HtmlOverlay(source: .file(path: "/tmp/a.html", grantRoot: nil))
        #expect(PageNewWindow(url: URL(string: address)!, userActivated: true).decision(for: page) == .cancel)
    }

    @Test func promptNamesTheOriginWithCancelAsTheDefault() {
        let dialog = PageNewWindow(url: URL(string: "https://example.com/doc")!, userActivated: true).prompt
        #expect(dialog.title.contains("example.com"))
        #expect(dialog.title.hasSuffix("in your browser?"))
        #expect(dialog.message == "https://example.com/doc")
        #expect(dialog.buttons.map(\.id) == [PageNewWindow.cancel, PageNewWindow.open])
        #expect(dialog.defaultID == PageNewWindow.cancel)
        #expect(dialog.cancelID == PageNewWindow.cancel)
    }
}
