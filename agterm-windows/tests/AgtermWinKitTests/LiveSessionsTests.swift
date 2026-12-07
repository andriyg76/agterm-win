import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct LiveSessionsTests {
    @Test func aSplitWithoutAnIdentityLeavesTheClaimWalkIncomplete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-claims-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: directory, fileName: "window.json"), recentClosedStore: nil,
                             paneFinalizer: nil)
        store.ensureRoot()
        let session = try #require(store.addSession(toWorkspace: store.rootWorkspace!.id, cwd: "", command: "cmd.exe", select: false))
        session.hasSplit = true
        session.splitPaneIdentity = nil
        let walk = NativeStructure.claims(store)
        #expect(!walk.complete && walk.claims.map(\.paneIdentity) == [session.paneIdentity])
        session.splitPaneIdentity = UUID()
        #expect(NativeStructure.claims(store).complete)
    }
}
