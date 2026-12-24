import Foundation
import Testing
@testable import AgtermWinKit

struct AttachGoneRetryTests {
    private let gone = "$ \n\(AttachGoneRetry.goneLine)\n\n"

    @Test func retriesAListedPaneForAboutTenSecondsThenEndsIt() {
        var retry = AttachGoneRetry()
        var total = Duration.zero
        var continuing = false
        while let delay = retry.next(code: 1, screen: gone, reportedLead: true, listed: true, continuing: continuing) {
            total += delay
            continuing = true
        }
        #expect(total <= .seconds(10) && total >= .seconds(5))
        #expect(retry.next(code: 1, screen: gone, reportedLead: true, listed: true, continuing: false) != nil)
    }

    @Test func slowAttachesEndTheRunByTime() {
        var retry = AttachGoneRetry()
        let start = Date(timeIntervalSince1970: 1000)
        #expect(retry.next(code: 1, screen: gone, reportedLead: true, listed: true, continuing: false, now: start) != nil)
        #expect(retry.next(code: 1, screen: gone, reportedLead: true, listed: true, continuing: true, now: start.addingTimeInterval(AttachGoneRetry.limit)) == nil)
    }

    @Test func retriesAnAttachThatFailedBeforeItGotIn() {
        var retry = AttachGoneRetry()
        #expect(retry.next(code: 1, screen: "", reportedLead: false, listed: true, continuing: false) != nil)
        let start = Date(timeIntervalSince1970: 1000)
        #expect(retry.next(code: 0, screen: "\n\0\n", reportedLead: false, startedAt: start, listed: true, continuing: false,
                           now: start.addingTimeInterval(2)) != nil)
        #expect(retry.next(code: 0, screen: "", reportedLead: false, startedAt: start, listed: true, continuing: false,
                           now: start.addingTimeInterval(AttachGoneRetry.blankWindow)) == nil)
    }

    @Test func readsTheGuardWrappedAtASpace() {
        var retry = AttachGoneRetry()
        #expect(retry.next(code: 1, screen: "agterm: remote\nsession is gone\n", reportedLead: true, listed: true, continuing: false) != nil)
    }

    @Test func endsAPaneTheServerDroppedOrAnOrdinaryExit() {
        var retry = AttachGoneRetry()
        #expect(retry.next(code: 1, screen: gone, reportedLead: true, listed: false, continuing: false) == nil)
        #expect(retry.next(code: 1, screen: "exit 1 from the shell", reportedLead: true, listed: true, continuing: false) == nil)
        #expect(retry.next(code: 1, screen: "\(AttachGoneRetry.goneLine)\n$ false\n", reportedLead: true, listed: true, continuing: false) == nil)
        #expect(retry.next(code: 255, screen: "ssh: connection refused", reportedLead: false, listed: true, continuing: false) == nil)
        #expect(retry.next(code: 0, screen: gone, reportedLead: true, listed: true, continuing: false) != nil)
        #expect(retry.next(code: 0, screen: "$ exit\n", reportedLead: false, listed: true, continuing: false) == nil)
        #expect(retry.next(code: 0, screen: "", reportedLead: true, listed: true, continuing: false) == nil)
    }
}
