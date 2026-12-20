import Foundation
import Testing
@testable import AgtermWinKit
import agtermCore

struct WindowsPageReadTests {
    private let web = HtmlOverlay(source: .url(URL(string: "https://example.com/start")!))

    @Test func theJsonReplyIsDecodedForCore() {
        let json = #"{"url":"https://example.com/next","title":"Next","bytes":13,"body":"<html></html>"}"#
        #expect(WindowsPageRead.outcome(json: json, overlay: web, visibleText: false, address: { URL(string: $0) })
            == .read(ControlPageDocument(page: "https://example.com/next", title: "Next", html: "<html></html>", text: nil)))
        let big = #"{"url":"https://example.com/","title":"Big","bytes":5000000,"body":null}"#
        #expect(WindowsPageRead.outcome(json: big, overlay: web, visibleText: false, address: { URL(string: $0) }) == .tooLarge(5_000_000))
    }

    @Test func theReportedAddressIsTheOneTheHostRecords() {
        // a file served from the page's origin is named by its file, as `address` maps it
        let file = HtmlOverlay(source: .file(path: "/tmp/page.html", grantRoot: nil))
        let json = #"{"url":"https://1025499a.agterm-page.invalid/tmp/other.html","title":"","bytes":0,"body":""}"#
        var asked: [String] = []
        let outcome = WindowsPageRead.outcome(json: json, overlay: file, visibleText: true) { asked.append($0); return URL(fileURLWithPath: "/tmp/other.html") }
        #expect(asked == ["https://1025499a.agterm-page.invalid/tmp/other.html"])
        #expect(outcome == .read(ControlPageDocument(page: "/tmp/other.html", title: nil, html: nil, text: "")))
    }

    @Test func noReplyOrANonObjectIsUnreadable() {
        #expect(WindowsPageRead.outcome(json: nil, overlay: web, visibleText: false, address: { URL(string: $0) }) == .failed)
        #expect(WindowsPageRead.outcome(json: "42", overlay: web, visibleText: false, address: { URL(string: $0) }) == .failed)
        #expect(WindowsPageRead.outcome(json: #"{"title":"x","bytes":1,"body":"x"}"#, overlay: web, visibleText: false,
                                        address: { URL(string: $0) }) == .failed)
    }

    @Test func theScriptCarriesTheModeAndLimit() {
        let script = WindowsPageRead.script(visibleText: true, max: 10)
        #expect(script.contains("const text = true, max = 10;"))
        #expect(WindowsPageRead.script(visibleText: false).contains("const text = false, max = \(ControlPageDocument.maxBytes);"))
        // an expression ExecuteScript returns the value of, not a function body
        #expect(script.hasPrefix("(() => {") && script.hasSuffix("})()"))
    }
}
