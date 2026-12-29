import Foundation
import Testing
@testable import AgtermWinKit

struct RestartLoginsTests {
    private let session = UUID()
    private var left: RestartLogins.Pane { .init(session: session, pane: "left") }
    private var right: RestartLogins.Pane { .init(session: session, pane: "right") }

    @Test func aPaneBeingRestartedSkipsTheTurnUntilTheReply() {
        var restarts = RestartLogins()
        #expect(!restarts.skipsTurn(left, paused: false))
        restarts.begin(left)
        #expect(restarts.skipsTurn(left, paused: false))
        restarts.end(left)
        #expect(!restarts.skipsTurn(left, paused: false))
    }

    @Test func aPauseHoldsEvenThePaneBeingRestarted() {
        var restarts = RestartLogins()
        restarts.begin(left)
        #expect(!restarts.skipsTurn(left, paused: true))
    }

    @Test func onlyThePaneBeingRestartedSkips() {
        var restarts = RestartLogins()
        restarts.begin(left)
        #expect(!restarts.skipsTurn(right, paused: false))
        #expect(!restarts.skipsTurn(.init(session: UUID(), pane: "left"), paused: false))
    }

    @Test func aSecondRestartOfThePaneKeepsItsSkipUntilBothReplied() {
        var restarts = RestartLogins()
        restarts.begin(left)
        restarts.begin(left)
        restarts.end(left)
        #expect(restarts.skipsTurn(left, paused: false))
        restarts.end(left)
        #expect(!restarts.skipsTurn(left, paused: false))
        restarts.end(left)
        #expect(!restarts.skipsTurn(left, paused: false))
    }
}
