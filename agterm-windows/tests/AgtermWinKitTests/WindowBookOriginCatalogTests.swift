import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct WindowBookOriginCatalogTests {
    private let open = UUID()
    private let shut = UUID()
    private let mirror = NativeControl.serverKey("mac", origin: UUID())
    private var book: WindowBook {
        WindowBook(entries: [WindowEntry(id: open, name: "work", isOpen: true), WindowEntry(id: shut, name: "later", isOpen: false)],
                   servers: ["ubuntu"], closedServers: [mirror], serverNames: [mirror: "mac · work"])
    }
    private let store = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))

    private func resolve(_ window: String?, live: Bool = true) -> Result<UUID, OriginCatalogRefusal> {
        book.originCatalogStore(window: window, liveActive: live, servers: ["ubuntu"]) { $0 == open ? store : nil }.map(\.id)
    }

    @Test func anOpenLocalWindowIsServed() {
        #expect(resolve(open.uuidString.lowercased()) == .success(open))
    }

    @Test func everyOtherHelloIsRefusedAsOnAMac() {
        #expect(resolve(open.uuidString, live: false) == .failure(.notLive))
        #expect(resolve(nil) == .failure(.noWindow))
        #expect(resolve("nope") == .failure(.unknown("nope")))
        let gone = UUID().uuidString
        #expect(resolve(gone) == .failure(.unknown(gone)))
        #expect(resolve(shut.uuidString) == .failure(.closed("later")))
        #expect(resolve(NativeControl.remoteWindowID("ubuntu").uuidString) == .failure(.remote("ubuntu")))
        #expect(resolve(NativeControl.remoteWindowID(mirror).uuidString) == .failure(.remote("mac · work")))
    }

    @Test func anAllWindowsViewerGetsTheOpenLocalWindowsInOrder() {
        let third = UUID()
        let book = WindowBook(entries: [WindowEntry(id: third, name: "c", isOpen: true), WindowEntry(id: open, name: "work", isOpen: true),
                                        WindowEntry(id: shut, name: "later", isOpen: false)], servers: ["ubuntu"])
        #expect(book.originWindowEntries { $0 != shut } == [CatalogWindowEntry(id: third, name: "c"), CatalogWindowEntry(id: open, name: "work")])
    }

    // #613: a server window and a Live sessions host's window, even open, are never offered to an all-windows viewer,
    // which could not open them (`originCatalogStore` refuses them as remote); only local windows are entries
    @Test func anAllWindowsViewerIsNeverOfferedARemoteWindow() throws {
        let live = NativeControl.serverKey("mac", origin: UUID())
        let saved = WindowBook(entries: [WindowEntry(id: open, name: "work", isOpen: true)], servers: ["ubuntu", live],
                               closedServers: [mirror], serverNames: [live: "mac · work", mirror: "mac · later"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try saved.save(stateDirectory: directory)
        for book in [saved, WindowBook.load(stateDirectory: directory)] {
            #expect(book.originWindowEntries { _ in true } == [CatalogWindowEntry(id: open, name: "work")])
        }
    }
}
