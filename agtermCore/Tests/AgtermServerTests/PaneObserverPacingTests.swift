import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

/// When the observer lists again: an ended pane is noticed at the next listing, so these times are how soon. The loop's
/// waits are bounded loosely: the whole run holds the main actor for seconds at a time.
@MainActor
struct PaneObserverPacingTests {
    private let harness: ServerHarness
    private let observer: PaneObserver
    private let listed = ContinuousClock.now

    init() throws {
        harness = try ServerHarness()
        observer = PaneObserver(store: harness.store, panes: harness.panes, cwd: { _ in nil }, bootTime: nil)
    }

    private func at(_ seconds: Double) -> ContinuousClock.Instant { listed + .milliseconds(Int(seconds * 1000)) }

    @Test(arguments: [1, 3, 15])
    func aListingIsDueOnceItsPacingHasPassed(seconds: Int) {
        observer.pacing = { .seconds(seconds) }

        #expect(observer.wait(since: listed, now: listed) == .seconds(seconds))
        #expect(observer.wait(since: listed, now: at(Double(seconds) - 0.25)) == .milliseconds(250))
        #expect(observer.wait(since: listed, now: at(Double(seconds))) == .zero)
        #expect(observer.wait(since: listed, now: at(Double(seconds) + 5)) == .zero)
    }

    @Test func withNoPacingNothingIsDueUntilAWake() {
        observer.pacing = { nil }

        #expect(observer.wait(since: listed, now: at(3600)) == nil)
        observer.wake()
        #expect(observer.wait(since: listed, now: at(3600)) == .zero)
        // the wake is consumed by the listing it brought
        #expect(observer.wait(since: listed, now: at(3600)) == nil)
    }

    @Test func aWakeListsASecondAfterTheLastListingAtTheLatest() {
        observer.pacing = { .seconds(15) }

        observer.wake()
        #expect(observer.wait(since: listed, now: at(0.25)) == .milliseconds(750))
        // still woken until that listing is due
        #expect(observer.wait(since: listed, now: at(1)) == .zero)
        #expect(observer.wait(since: listed, now: at(1)) == .seconds(14))
    }

    @Test func aFailedListingIsRetriedASecondLaterWhateverThePacing() async {
        observer.pacing = { nil }
        harness.runner.listFails = true

        await observer.tick()

        #expect(observer.wait(since: listed, now: at(0.5)) == .milliseconds(500))
        #expect(observer.wait(since: listed, now: at(1)) == .zero)
        harness.runner.listFails = false
        await observer.tick()
        #expect(observer.wait(since: listed, now: at(1)) == nil)
    }

    @Test func theLoopListsAtStartAndAgainAtAWakeOnly() async throws {
        observer.pacing = { nil }
        var listings = 0
        observer.onApplied = { listings += 1 }

        observer.start()
        defer { observer.stop() }
        try await until { listings == 1 }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(listings == 1)
        observer.wake()
        try await until { listings == 2 }
    }

    @Test func aRepaceTakesAShorterPacingAtOnce() async throws {
        var pace: Duration? = nil
        observer.pacing = { pace }
        var listings = 0
        observer.onApplied = { listings += 1 }

        observer.start()
        defer { observer.stop() }
        try await until { listings == 1 }
        pace = .seconds(1)
        observer.repace()
        try await until { listings == 2 }
    }

    @Test func anAdoptedViewerRepacesOnlyOnceItIsAdopted() async throws {
        var repaced = 0
        harness.actions.streams.viewerAdopted = { repaced += 1 }
        // the catalog stream is adopted after a fresh listing, and only then does the pacing see it
        var release: CheckedContinuation<Void, Never>?
        harness.actions.streams.freshListing = { await withCheckedContinuation { release = $0 } }
        harness.actions.streams.freshListingLimit = .seconds(30)
        var fds: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        defer { close(fds[1]) }

        #expect(harness.actions.streams.adopt(fds[0], request: ControlRequest(cmd: .catalogSubscribe),
                                              response: ControlResponse(ok: true), written: true))
        try await until { release != nil }
        #expect(repaced == 0)
        release?.resume()
        try await until { repaced == 1 }
    }

    private func until(_ timeout: Duration = .seconds(300), _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < end else {
                Issue.record("timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Nap off the main actor, so a busy run's main actor does not stretch what is measured.
struct NapTests {
    @Test func aNapEndsAtItsTimeOrAtAnInterrupt() async throws {
        let nap = Nap(name: "test nap")
        defer { nap.end() }
        let clock = ContinuousClock()

        let timed = await clock.measure { await nap.wait(.milliseconds(300)) }
        #expect(timed >= .milliseconds(290) && timed < .seconds(20))

        let cut = Task { await clock.measure { await nap.wait(nil) } }
        try await Task.sleep(for: .milliseconds(200))
        nap.interrupt()
        let interrupted = await cut.value
        // no lower bound: an interrupt that comes before the wait begins ends it at once, by design
        #expect(interrupted < .seconds(20))
    }

    @Test func anInterruptBeforeTheWaitEndsTheNextWait() async {
        let nap = Nap(name: "test nap")
        defer { nap.end() }
        nap.interrupt()
        let first = await ContinuousClock().measure { await nap.wait(nil) }
        #expect(first < .seconds(10))
        // the interrupt is used up by that wait
        let second = await ContinuousClock().measure { await nap.wait(.milliseconds(300)) }
        #expect(second >= .milliseconds(290))
    }

    @Test func anEndedNapReturnsAtOnce() async {
        let nap = Nap(name: "test nap")
        nap.end()
        let waited = await ContinuousClock().measure { await nap.wait(.seconds(30)) }
        #expect(waited < .seconds(10))
    }
}
