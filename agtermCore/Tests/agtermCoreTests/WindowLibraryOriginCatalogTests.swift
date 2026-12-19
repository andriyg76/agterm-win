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

    private func refusal(_ window: String?, live: Bool = true) -> OriginCatalogRefusal? {
        guard case .failure(let refusal) = library.originCatalogStore(window: window, liveActive: live) else { return nil }
        return refusal
    }

    @Test func aRemoteWindowIsRefusedLikeAMissingOne() throws {
        let remote = library.newRemoteWindow(host: "buildbox")

        let refused = try #require(refusal(remote.id.uuidString))

        #expect(refused == .remote(remote.name))
        #expect(refused.message(host: "box") == "window not found on box")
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
