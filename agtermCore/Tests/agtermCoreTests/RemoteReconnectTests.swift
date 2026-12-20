import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RemoteReconnectBookTests {
    let pane = UUID()
    let session = UUID()
    let t0 = Date(timeIntervalSince1970: 1_000)

    private func waiting(cover: Bool = false) -> RemoteReconnectBook {
        let book = RemoteReconnectBook()
        book.wait(pane: pane, session: session, host: "mini", cover: cover, now: t0)
        return book
    }

    @Test func theFirstProbeIsImmediateAndNeverStartedTwice() {
        let book = waiting()
        #expect(book.due(now: t0) == [pane])
        #expect(book.due(now: t0.addingTimeInterval(60)).isEmpty)
        #expect(book.waiting(pane: pane))
    }

    @Test func aHeldPaneIsNotProbedUntilItsHostTakesLoginsAgain() {
        let book = waiting()
        #expect(book.due(now: t0, holding: { $0.session == session }).isEmpty)
        #expect(!book.probing(pane: pane))
        #expect(book.waiting(pane: pane))
        #expect(book.due(now: t0.addingTimeInterval(1), holding: { _ in false }) == [pane])
        #expect(book.probing(pane: pane))
    }

    @Test func aCancelledPanesProbeResultIsDropped() {
        let book = waiting()
        _ = book.due(now: t0)
        book.cancel(pane: pane)
        #expect(book.finished(pane: pane, ok: true, now: t0) == nil)
        #expect(book.isEmpty)
    }

    @Test func aProbeFromACancelledWaitCannotFinishTheNextOne() throws {
        let book = waiting()
        _ = book.due(now: t0)
        let stale = try #require(book.entries[pane]).probe
        book.cancel(pane: pane)
        book.wait(pane: pane, session: session, host: "mini", cover: false, now: t0)
        _ = book.due(now: t0)
        #expect(book.finished(pane: pane, probe: stale, ok: true, now: t0) == nil)
        #expect(book.finished(pane: pane, probe: book.entries[pane]?.probe, ok: true, now: t0) != nil)
    }

    @Test func aPaneThatLosesTheLinkSoonAfterAttachingKeepsItsBackoff() {
        let book = waiting()
        _ = book.due(now: t0)
        _ = book.finished(pane: pane, ok: false, now: t0)
        _ = book.due(now: t0.addingTimeInterval(1))
        _ = book.finished(pane: pane, ok: true, now: t0.addingTimeInterval(1))

        book.wait(pane: pane, session: session, host: "mini", cover: false, now: t0.addingTimeInterval(5))
        #expect(book.due(now: t0.addingTimeInterval(6)).isEmpty)
        #expect(book.due(now: t0.addingTimeInterval(7)) == [pane])
    }
}
