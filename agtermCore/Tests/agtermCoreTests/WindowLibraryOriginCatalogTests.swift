import Foundation
import Testing
@testable import agtermCore

@MainActor
final class WindowLibraryOriginCatalogTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
    private lazy var library = WindowLibrary(directory: directory)

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func refusal(_ window: String?, live: Bool = true, relay: Bool? = nil) -> OriginCatalogRefusal? {
        guard case .failure(let refusal) = library.originSource(window: window, liveActive: live, relay: { _ in relay }) else { return nil }
        return refusal
    }

    @Test func aServerWindowStartsHiddenAndIsRelayedOnceShown() throws {
        let server = library.newRemoteWindow(host: "buildbox")

        let refused = try #require(refusal(server.id.uuidString, relay: false))
        #expect(refused == .hidden(server.name))
        #expect(refused.message(host: "box") == "window not found on box")
        #expect(!library.originWindowEntries { _ in false }.contains { $0.id == server.id })

        library.setWindowExposed(server.id, true)

        #expect(library.originSource(window: server.id.uuidString, liveActive: false) { _ in false } == .success(.relay(id: server.id)))
        #expect(library.originWindowEntries(liveActive: false) { _ in false } == [CatalogWindowEntry(id: server.id, name: server.name)])
        #expect(refusal(server.id.uuidString, relay: true) == .remote(server.name))
        #expect(refusal(server.id.uuidString, relay: nil) == .closed(server.name))
    }

    @Test func anotherHostsWindowIsNeverShown() throws {
        let remote = library.newRemoteWindow(host: "mac", originWindow: UUID(), originName: "work")

        library.setWindowExposed(remote.id, true)

        #expect(library.windows.first { $0.id == remote.id }?.isExposed == false)
        #expect(refusal(remote.id.uuidString, relay: false) == .remote(remote.name))
    }

    @Test func anOwnWindowOutsideLiveSessionsIsRefusedLikeAMissingOne() throws {
        let own = try #require(library.windows.first)

        #expect(refusal(own.id.uuidString, live: false) == .unknown(own.id.uuidString))
        #expect(library.originWindowEntries(liveActive: false).isEmpty)
    }

    @Test func aHiddenWindowIsNeitherOfferedNorServedAndStaysHiddenAcrossALaunch() throws {
        let second = library.newWindow(name: "second")
        library.setWindowExposed(second.id, false)

        let refused = try #require(refusal(second.id.uuidString))
        #expect(refused == .hidden("second"))
        #expect(refused.message(host: "box") == (try #require(refusal(UUID().uuidString))).message(host: "box"))
        #expect(refused.final == (try #require(refusal(UUID().uuidString))).final)
        #expect(!library.originWindowEntries().contains { $0.id == second.id })
        #expect(RemoteOriginWindow.offered(library.controlWindowNodes()).allSatisfy { $0.id != second.id.uuidString })
        let reloaded = WindowLibrary(directory: directory)
        #expect(reloaded.windows.first { $0.id == second.id }?.isExposed == false)
    }

    @Test func aClosedWindowIsRefusedUntilItReopens() throws {
        let second = library.newWindow(name: "second")
        library.closeWindow(second.id)

        let refused = try #require(refusal(second.id.uuidString))

        #expect(refused == .closed("second"))
        #expect(!refused.final)
    }
}
