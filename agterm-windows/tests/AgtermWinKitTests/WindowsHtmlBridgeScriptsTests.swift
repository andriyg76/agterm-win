import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct WindowsHtmlBridgeScriptsTests {
    @Test func aPostedMessageYieldsItsNumberAndTheRequestAsWritten() throws {
        let read = try #require(WindowsHtmlBridgeScripts.request(fromMessage: #"{"agtermBridge":7,"request":{"cmd":"session.overlay.submit","args":{"value":"x"}}}"#))
        #expect(read.id == 7)
        let request = try JSONDecoder().decode(ControlRequest.self, from: read.request)
        #expect(request.cmd == .sessionOverlaySubmit)
        #expect(request.args?.value == "x")
    }

    @Test func otherMessagesAreNotRequests() {
        for json in [#"{"agtermTextPage":1}"#, #"{"agtermBridge":"7","request":{}}"#, #"{"agtermBridge":7}"#, "\"escape\"", "not json"] {
            #expect(WindowsHtmlBridgeScripts.request(fromMessage: json) == nil, "\(json)")
        }
    }

    @Test func anOkReplyResolvesWithItsResultKeepingUnknownFields() {
        let script = WindowsHtmlBridgeScripts.replyScript(id: 3, raw: #"{"ok":true,"result":{"text":"done","later":1}}"#)
        #expect(script.hasPrefix("window.__agtermBridgeReply(3, null, {"))
        #expect(script.contains(#""later":1"#))
        #expect(WindowsHtmlBridgeScripts.replyScript(id: 3, raw: #"{"ok":true}"#) == "window.__agtermBridgeReply(3, null, {});")
    }

    @Test func aRefusedOrUnreadableReplyRejectsWithItsReason() {
        #expect(WindowsHtmlBridgeScripts.replyScript(id: 4, raw: #"{"ok":false,"error":"no overlay"}"#)
            == #"window.__agtermBridgeReply(4, "no overlay", null);"#)
        #expect(WindowsHtmlBridgeScripts.replyScript(id: 4, raw: #"{"ok":false}"#) == #"window.__agtermBridgeReply(4, "request failed", null);"#)
        #expect(WindowsHtmlBridgeScripts.replyScript(id: 4, raw: "garbage") == #"window.__agtermBridgeReply(4, "invalid reply", null);"#)
    }

    @Test func aReasonIsQuotedAsAJavaScriptString() {
        let script = WindowsHtmlBridgeScripts.failureScript(id: 5, error: "a \"quoted\"\nreason")
        #expect(script == #"window.__agtermBridgeReply(5, "a \"quoted\"\nreason", null);"#)
    }

    @Test func aLocalResponseSettlesLikeARawOne() {
        let response = ControlResponse(ok: true, result: ControlResult(text: "shown"))
        #expect(WindowsHtmlBridgeScripts.replyScript(id: 6, response: response) == #"window.__agtermBridgeReply(6, null, {"text":"shown"});"#)
    }

    @Test func onlyAJavaScriptPageGetsAgtermRequest() {
        #expect(WindowsHtmlBridgeScripts.pageScript(javascript: true).contains("'agterm'"))
        #expect(!WindowsHtmlBridgeScripts.pageScript(javascript: false).contains("'agterm'"))
        #expect(WindowsHtmlBridgeScripts.pageScript(javascript: false).contains("data-agterm"))
    }

    @Test func aLocalPageKeepsItsBridgeOnlyOnItsOwnFiles() {
        let file = #"C:\Users\me\page.html"#
        #expect(WindowsHtmlBridgeScripts.servesLocalFile(source: "file:///C:/Users/me/page.html", file: file, grant: nil))
        #expect(WindowsHtmlBridgeScripts.servesLocalFile(source: "file:///c:/users/ME/Page.html", file: file, grant: nil))
        #expect(!WindowsHtmlBridgeScripts.servesLocalFile(source: "file:///C:/Users/me/other.html", file: file, grant: nil))
        #expect(!WindowsHtmlBridgeScripts.servesLocalFile(source: "https://example.com/page.html", file: file, grant: nil))
        #expect(WindowsHtmlBridgeScripts.servesLocalFile(source: "file:///C:/Users/me/sub/next%20page.html", file: file, grant: #"C:\Users\me"#))
        #expect(!WindowsHtmlBridgeScripts.servesLocalFile(source: "file:///C:/Users/meow/page.html", file: file, grant: #"C:\Users\me\"#))
    }
}
