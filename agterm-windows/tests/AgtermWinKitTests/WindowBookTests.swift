import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct WindowBookTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-book-\(UUID().uuidString)")

    @Test func aStateDirectoryWithoutAnIndexHasTheFirstWindowOpen() {
        let book = WindowBook.load(stateDirectory: directory)
        #expect(book.entries == [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: true)])
        #expect(book.launchIDs == [LocalWindow.id])
    }

    @Test func savedLibraryLoadsBackWithoutServerWindows() throws {
        var book = WindowBook.load(stateDirectory: directory)
        let second = book.add(name: "build")
        book.setOpen(LocalWindow.id, false)
        try book.save(stateDirectory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let loaded = WindowBook.load(stateDirectory: directory)
        #expect(loaded == book)
        #expect(loaded.launchIDs == [second.id] && loaded.frontmost == second.id)
    }

    @Test func newWindowsAreNumberedAfterTheHighestAutomaticName() {
        var book = WindowBook(entries: [WindowEntry(id: UUID(), name: "window 1", isOpen: true),
                                        WindowEntry(id: UUID(), name: "window 4", isOpen: false),
                                        WindowEntry(id: UUID(), name: "notes", isOpen: true)])
        #expect(book.add().name == "window 5")
        #expect(book.add(name: "  logs ").name == "logs")
        #expect(book.add(name: "   ").name == "window 6")
    }

    @Test func aLibraryWithNothingOpenLaunchesItsFrontmostWindow() {
        let first = WindowEntry(id: UUID(), name: "window 1", isOpen: false)
        let second = WindowEntry(id: UUID(), name: "window 2", isOpen: false)
        #expect(WindowBook(entries: [first, second], frontmost: second.id).launchIDs == [second.id])
        #expect(WindowBook(entries: [first, second]).launchIDs == [first.id])
    }

    @Test func renameRefusesABlankName() {
        var book = WindowBook.load(stateDirectory: directory)
        #expect(!book.rename(LocalWindow.id, to: " \t"))
        #expect(book.rename(LocalWindow.id, to: " main "))
        #expect(book.entry(LocalWindow.id)?.name == "main")
    }

    @Test func theLastWindowIsNeverRemoved() {
        var book = WindowBook.load(stateDirectory: directory)
        #expect(!book.canRemove && !book.remove(LocalWindow.id))
        let second = book.add()
        #expect(book.remove(second.id) && book.entries.map(\.id) == [LocalWindow.id] && book.frontmost == nil)
    }

    @Test func steppingWrapsThroughOpenWindowsAndNeedsTwo() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(WindowBook.step(ids, from: ids[2], .next) == ids[0])
        #expect(WindowBook.step(ids, from: ids[0], .previous) == ids[2])
        #expect(WindowBook.step([ids[0]], from: ids[0], .next) == nil)
        #expect(WindowBook.step(ids, from: UUID(), .next) == nil)
    }
}
