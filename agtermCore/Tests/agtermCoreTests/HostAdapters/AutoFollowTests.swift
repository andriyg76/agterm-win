import Foundation
import Testing
@testable import agtermCore

struct AutoFollowTests {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let here = UUID()
    let older = UUID()
    let newer = UUID()

    private func rows(current: AgentStatus? = nil) -> [AutoFollow.Row] {
        [AutoFollow.Row(id: here, status: current, changedAt: t0),
         AutoFollow.Row(id: newer, status: .blocked, changedAt: t0.addingTimeInterval(2)),
         AutoFollow.Row(id: older, status: .blocked, changedAt: t0.addingTimeInterval(1))]
    }

    @Test func idleFollowsTheOldestBlockedOnceAndInputBuysTheGraceAgain() {
        var follow = AutoFollow()
        follow.set(timeout: 5, stayOnActive: false, now: t0)
        #expect(follow.tick(now: t0, current: here, rows: rows(), suppressed: false) == nil)
        #expect(follow.tick(now: t0.addingTimeInterval(4), current: here, rows: rows(), suppressed: false) == nil)
        #expect(follow.tick(now: t0.addingTimeInterval(5), current: here, rows: rows(), suppressed: false) == older)
        #expect(follow.tick(now: t0.addingTimeInterval(60), current: older, rows: rows(), suppressed: false) == nil)
        follow.noteInput(now: t0.addingTimeInterval(60))
        #expect(follow.tick(now: t0.addingTimeInterval(65), current: here, rows: rows(), suppressed: false) == newer)
    }

    @Test func aBlockEnteredAgainBetweenTicksIsFollowedAgain() {
        var follow = AutoFollow()
        follow.set(timeout: 5, stayOnActive: false, now: t0)
        let blocked = { (since: Date) in [AutoFollow.Row(id: here, status: nil, changedAt: nil),
                                          AutoFollow.Row(id: older, status: .blocked, changedAt: since, since: since)] }
        #expect(follow.tick(now: t0, current: here, rows: blocked(t0), suppressed: false) == nil)
        #expect(follow.tick(now: t0.addingTimeInterval(5), current: here, rows: blocked(t0), suppressed: false) == older)
        follow.noteInput(now: t0.addingTimeInterval(10))
        #expect(follow.tick(now: t0.addingTimeInterval(15), current: here, rows: blocked(t0), suppressed: false) == nil)
        follow.noteInput(now: t0.addingTimeInterval(20))
        #expect(follow.tick(now: t0.addingTimeInterval(25), current: here, rows: blocked(t0.addingTimeInterval(18)), suppressed: false) == older)
        #expect(follow.tick(now: t0.addingTimeInterval(41), current: here, rows: blocked(t0.addingTimeInterval(40)), suppressed: false) == nil)
        #expect(follow.tick(now: t0.addingTimeInterval(45), current: here, rows: blocked(t0.addingTimeInterval(40)), suppressed: false) == older)
    }

    @Test func aBlockedOrRunningCurrentSessionKeepsTheSelection() {
        var follow = AutoFollow()
        follow.set(timeout: 5, stayOnActive: true, now: t0)
        #expect(follow.tick(now: t0.addingTimeInterval(5), current: here, rows: rows(current: .active), suppressed: false) == nil)
        follow.set(timeout: 5, stayOnActive: false, now: t0)
        #expect(follow.tick(now: t0.addingTimeInterval(5), current: here, rows: rows(current: .active), suppressed: false) == older)
    }

    @Test func attentionCrossesIntoTheNextWindowAndWrapsAround() {
        let (a, b) = (UUID(), UUID())
        let windows = [AttentionWalk.Window(id: a, sessions: [(here, false), (older, true)]),
                       AttentionWalk.Window(id: b, sessions: [(newer, true)])]
        #expect(AttentionWalk.step(from: a, selected: older, in: windows, forward: true).map { [$0.window, $0.session] } == [b, newer])
        #expect(AttentionWalk.step(from: b, selected: newer, in: windows, forward: true).map { [$0.window, $0.session] } == [a, older])
        #expect(AttentionWalk.step(from: a, selected: here, in: windows, forward: false).map { [$0.window, $0.session] } == [b, newer])
    }
}
