import Foundation
import Testing
@testable import agtermCore

@MainActor
struct CloseRestartAdapterTests {
    @Test func closingGroupTakesACompanionNamedBesideItsParentOnce() throws {
        let g = try CompanionGroup()
        #expect(g.store.closingGroup([g.first.id, g.parent.id, g.after.id]) == [g.parent.id, g.first.id, g.second.id, g.after.id])
    }

    // restarting the pane the caller did not name ends a program it never addressed
    @Test func restartPaneRefusesATokenThatNamesNoPaneEvenBesidePane() throws {
        let g = try CompanionGroup()
        let session = g.parent
        #expect(session.restartPane(ControlSessionRestartOptions(command: nil, pane: .left, paneID: UUID().uuidString)).isFailure)
        #expect(session.restartPane(ControlSessionRestartOptions(command: nil, pane: .right)).isFailure)
        g.store.setSplitVisibility(session.id, shown: true)
        let split = try #require(session.splitPaneIdentity)
        #expect(try session.restartPane(ControlSessionRestartOptions(command: nil, pane: .left, paneID: split.uuidString)).get() == .right)
    }
}

private extension Result {
    var isFailure: Bool { if case .failure = self { return true } else { return false } }
}
