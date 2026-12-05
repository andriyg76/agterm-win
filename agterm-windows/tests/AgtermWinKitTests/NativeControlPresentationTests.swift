import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct NativeControlPresentationTests {
    private let store = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))

    private func session(live: Bool) throws -> Session {
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "C:\\work"))
        if live { session.daemonBackedPanes = [session.paneIdentity] }
        return session
    }

    @Test func aLiveSessionIsAnsweredWithItsIDFromAPrefix() throws {
        let live = try session(live: true)
        let response = NativeControl.openPresentation(String(live.id.uuidString.prefix(8)), in: [store])
        #expect(response.ok)
        #expect(response.result?.id == live.id.uuidString)
    }

    @Test func aSessionWithoutDaemonsOrAMissingTargetIsRefused() throws {
        let plain = try session(live: false)
        #expect(NativeControl.openPresentation(plain.id.uuidString, in: [store]).error
            == "session is not live-backed, so nothing can be attached to it")
        #expect(NativeControl.openPresentation(nil, in: [store]).error == "zmx.present requires a session")
        #expect(NativeControl.openPresentation(UUID().uuidString, in: [store]).ok == false)
    }

    @Test func aSessionRemovedForGoodIsAnsweredSoItsStreamCanSayEnded() {
        let gone = UUID()
        PresentationEnds.shared.record([gone])
        defer { PresentationEnds.shared.forget([gone]) }
        #expect(NativeControl.openPresentation(gone.uuidString, in: [store]).result?.id == gone.uuidString)
    }
}
