import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct PageCallsTests {
    /// Page is a page the tests drive: the scripts PageCalls ran in it, its load state, and the events it recorded.
    @MainActor
    final class Page {
        var scripts: [String] = []
        var shown: PageCalls.Shown? = (.loaded, nil)
        var events: [PageEvent] = []
        var recordsEvents = true
        lazy var calls = PageCalls(run: { [unowned self] in scripts.append($0) }, shown: { [unowned self] in shown },
                                   emit: { [unowned self] in
                                       events.append($0)
                                       return recordsEvents
                                   })

        func post(_ json: String) -> String? {
            calls.receive(PageCallScripts.message(fromJSON: json)!)
        }
    }

    private static let call = PageCall.parse(ControlRequest(cmd: .sessionOverlayCall, target: UUID().uuidString,
                                                            args: { var args = ControlArgs(); args.method = "notes.count"; return args }()))

    @Test func messagesReadTheirKindAndDocument() throws {
        #expect(PageCallScripts.message(fromJSON: #"{"agtermCalls":0,"doc":"d1","body":{"hello":true}}"#) == .hello(document: "d1"))
        #expect(PageCallScripts.message(fromJSON: #"{"agtermCalls":3,"doc":"d1","body":{"token":"t","names":["a.b"]}}"#)
                == .register(id: 3, document: "d1", token: "t", names: ["a.b"]))
        #expect(PageCallScripts.message(fromJSON: #"{"agtermAnswer":2,"doc":"d1","reply":{"json":"5"}}"#)
                == .answer(call: 2, document: "d1", json: "5", code: nil, error: nil))
        #expect(PageCallScripts.message(fromJSON: #"{"agtermCalls":4,"doc":"d1","body":{"event":7}}"#)
                == .event(id: 4, document: "d1", event: .failure(.invalidName)))
        #expect(PageCallScripts.message(fromJSON: #"{"agtermCalls":5,"doc":"d1","body":{"event":"a.b","data":{}}}"#)
                == .event(id: 5, document: "d1", event: .failure(.invalidData)))
        #expect(PageCallScripts.message(fromJSON: #"{"agtermCalls":6,"doc":"d1","body":{}}"#) == .invalid(id: 6, document: "d1"))
        // a bridge request, or a message with no document, is not a calls message
        #expect(PageCallScripts.message(fromJSON: #"{"agtermBridge":1,"request":{"cmd":"tree"}}"#) == nil)
        #expect(PageCallScripts.message(fromJSON: #"{"agtermCalls":1,"body":{"hello":true}}"#) == nil)
    }

    @Test func aCallReachesTheRegisteredMethodAndReturnsItsAnswer() async throws {
        let page = Page()
        _ = page.post(#"{"agtermCalls":0,"doc":"d1","body":{"hello":true}}"#)
        let settle = page.post(#"{"agtermCalls":1,"doc":"d1","body":{"token":"t1","names":["notes.count","notes.add"]}}"#)
        #expect(settle?.contains("(1, null, true)") == true)
        #expect(page.calls.offered == ["notes.add", "notes.count"])
        let call = try Self.call.get()
        async let outcome = page.calls.call(call)
        while page.scripts.isEmpty { await Task.yield() }
        #expect(page.scripts[0].contains(#""t1", "notes.count""#))
        _ = page.post(#"{"agtermAnswer":1,"doc":"d1","reply":{"json":"{\"count\":3}"}}"#)
        #expect(await outcome == .value(.object(["count": .integer(3)])))
    }

    @Test func aHandlerFailureKeepsItsCode() async throws {
        let page = Page()
        _ = page.post(#"{"agtermCalls":1,"doc":"d1","body":{"token":"t1","names":["notes.count"]}}"#)
        let call = try Self.call.get()
        async let outcome = page.calls.call(call)
        while page.scripts.isEmpty { await Task.yield() }
        _ = page.post(#"{"agtermAnswer":1,"doc":"d1","reply":{"code":"too_large","error":"big"}}"#)
        #expect(await outcome == .failure(.tooLarge, "big"))
    }

    @Test func anotherDocumentForgetsMethodsAndAnswersWaitingCallsGone() async throws {
        let page = Page()
        _ = page.post(#"{"agtermCalls":0,"doc":"d1","body":{"hello":true}}"#)
        _ = page.post(#"{"agtermCalls":1,"doc":"d1","body":{"token":"t1","names":["notes.count"]}}"#)
        let call = try Self.call.get()
        async let outcome = page.calls.call(call)
        while page.scripts.isEmpty { await Task.yield() }
        _ = page.post(#"{"agtermCalls":0,"doc":"d2","body":{"hello":true}}"#)
        #expect(await outcome == .failure(.gone, OverlayCallError.gone))
        #expect(page.calls.offered == nil)
        // the replaced document's late registration is refused, and its late answer changes nothing
        #expect(page.post(#"{"agtermCalls":2,"doc":"d1","body":{"token":"t1","names":["notes.count"]}}"#)?.contains(OverlayCallError.gone) == true)
        #expect(page.calls.offered == nil)
    }

    @Test func callsWaitForALoadedDocumentAndAKnownMethod() async throws {
        let page = Page()
        let call = try Self.call.get()
        page.shown = nil
        #expect(await page.calls.call(call) == .failure(.noService, OverlayCallError.noService))
        page.shown = (.loading, nil)
        #expect(await page.calls.call(call) == .failure(.notReady, OverlayCallError.loading))
        page.shown = (.failed, "no such file")
        #expect(await page.calls.call(call) == .failure(.failed, "no such file"))
        page.shown = (.loaded, nil)
        #expect(await page.calls.call(call) == .failure(.noMethod, OverlayCallError.noMethod("notes.count")))
        #expect(page.scripts.isEmpty)
    }

    @Test func aNameTakenByAnotherRegistrationIsRefusedAndARemovalFreesIt() {
        let page = Page()
        _ = page.post(#"{"agtermCalls":1,"doc":"d1","body":{"token":"t1","names":["notes.count"]}}"#)
        #expect(page.post(#"{"agtermCalls":2,"doc":"d1","body":{"token":"t2","names":["notes.count"]}}"#)?
            .contains(OverlayCallError.duplicateMethod) == true)
        _ = page.post(#"{"agtermCalls":3,"doc":"d1","body":{"token":"t1","names":[]}}"#)
        #expect(page.calls.offered == nil)
        #expect(page.post(#"{"agtermCalls":4,"doc":"d1","body":{"token":"t2","names":["notes.count"]}}"#)?.contains("(4, null, true)") == true)
    }

    @Test func anEventIsRecordedUnlessItsPageFailedOrIsGone() {
        let page = Page()
        #expect(page.post(#"{"agtermCalls":1,"doc":"d1","body":{"event":"notes.changed","data":"{\"n\":1}"}}"#)?.contains("(1, null, true)") == true)
        #expect(page.events == [try! PageEvent.parse(name: "notes.changed", json: #"{"n":1}"#).get()])
        page.shown = (.failed, nil)
        #expect(page.post(#"{"agtermCalls":2,"doc":"d1","body":{"event":"notes.changed"}}"#)?.contains(OverlayCallError.gone) == true)
        page.shown = (.loaded, nil)
        page.recordsEvents = false
        #expect(page.post(#"{"agtermCalls":3,"doc":"d1","body":{"event":"notes.changed"}}"#)?.contains(OverlayCallError.gone) == true)
        #expect(page.events.count == 2)
    }

    @Test func aClosedPageAnswersItsWaitingCallsGone() async throws {
        let page = Page()
        _ = page.post(#"{"agtermCalls":1,"doc":"d1","body":{"token":"t1","names":["notes.count"]}}"#)
        let call = try Self.call.get()
        async let outcome = page.calls.call(call)
        while page.scripts.isEmpty { await Task.yield() }
        page.calls.documentGone()
        #expect(await outcome == .failure(.gone, OverlayCallError.gone))
    }

    @Test func aCallWithNoAnswerTimesOut() async throws {
        let page = Page()
        _ = page.post(#"{"agtermCalls":1,"doc":"d1","body":{"token":"t1","names":["notes.count"]}}"#)
        #expect(await page.calls.call(try Self.call.get(), deadline: .milliseconds(20)) == .failure(.timeout, OverlayCallError.timeout))
    }
}
