import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct WindowBookTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-book-\(UUID().uuidString)")

    @Test func aStateDirectoryWithoutAnIndexLaunchesTheFirstWindowUnlessAServerOpens() {
        let book = WindowBook.load(stateDirectory: directory)
        #expect(book.entries == [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: false)])
        #expect(book.launchIDs == [LocalWindow.id] && book.launchIDs(serversOpening: true).isEmpty)
    }

    @Test func savedLibraryLoadsBackWithoutServerWindows() throws {
        var book = WindowBook.load(stateDirectory: directory)
        let second = book.add(name: "build")
        try book.save(stateDirectory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let loaded = WindowBook.load(stateDirectory: directory)
        #expect(loaded == book)
        #expect(loaded.launchIDs == [second.id] && loaded.frontmost == second.id)
    }

    @Test func aStateDirectoryWithoutAnIndexOpensAWindowThatHoldsSessions() throws {
        #expect(WindowBook.load(stateDirectory: directory, legacySessions: true).openIDs == [LocalWindow.id])
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("windows"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("{}".utf8).write(to: LocalWindow.file(stateDirectory: directory))
        #expect(WindowBook.load(stateDirectory: directory).launchIDs(serversOpening: true) == [LocalWindow.id])
    }

    @Test func openServerWindowsLoadBackAndKeepTheLocalFallbackShut() throws {
        var book = WindowBook.load(stateDirectory: directory)
        book.setServerOpen(ServerWindow(host: "Ubuntu"), true)
        book.setServerOpen(ServerWindow(host: "Debian"), true)
        book.setServerOpen(ServerWindow(host: "Debian"), false)
        try book.save(stateDirectory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let loaded = WindowBook.load(stateDirectory: directory)
        #expect(loaded == book && loaded.servers == [ServerWindow(host: "Ubuntu")])
        #expect(loaded.launchIDs(serversOpening: true).isEmpty && loaded.launchIDs == [LocalWindow.id])
    }

    @Test func aHostWindowsMirrorLoadsBackUnderItsOwnIDAndTitle() throws {
        var book = WindowBook.load(stateDirectory: directory)
        let mirror = ServerWindow(host: "mac", origin: UUID(), originName: "work")
        book.setServerOpen(ServerWindow(host: "mac"), true)
        book.setServerOpen(mirror, true)
        try book.save(stateDirectory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let loaded = WindowBook.load(stateDirectory: directory)
        #expect(loaded.servers == [ServerWindow(host: "mac"), mirror] && mirror.title == "mac · work")
        #expect(mirror.id != ServerWindow(host: "mac").id && ServerWindow(host: "mac").id == NativeControl.remoteWindowID("mac"))
    }

    @Test func aClosedHostWindowMirrorStaysListedAndAClosedServerWindowDoesNot() throws {
        var book = WindowBook.load(stateDirectory: directory)
        let mirror = ServerWindow(host: "mac", origin: UUID(), originName: "work")
        book.setServerOpen(ServerWindow(host: "box"), true)
        book.setServerOpen(mirror, true)
        book.setServerOpen(ServerWindow(host: "box"), false)
        book.setServerOpen(mirror, false)
        try book.save(stateDirectory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        var loaded = WindowBook.load(stateDirectory: directory)
        #expect(loaded.servers.isEmpty && loaded.closedServers == [mirror] && loaded.liveWindows == [mirror])
        loaded.setServerOpen(mirror, true)
        #expect(loaded.servers == [mirror] && loaded.closedServers.isEmpty)
        loaded.forgetServer(mirror)
        #expect(loaded.liveWindows.isEmpty)
    }

    @Test func anOpenLocalWindowLaunchesBesideServerWindows() {
        let book = WindowBook(entries: [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: true)], servers: [ServerWindow(host: "Ubuntu")])
        #expect(book.launchIDs(serversOpening: true) == [LocalWindow.id])
    }

    @Test func newWindowsAreNumberedAfterTheHighestAutomaticName() {
        var book = WindowBook(entries: [WindowEntry(id: UUID(), name: "window 1", isOpen: true),
                                        WindowEntry(id: UUID(), name: "window 4", isOpen: false),
                                        WindowEntry(id: UUID(), name: "notes", isOpen: true)])
        let numbered = book.add(), named = book.add(name: "  logs "), blank = book.add(name: "   ")
        #expect([numbered.name, named.name, blank.name] == ["window 5", "logs", "window 6"])
    }

    @Test func aLibraryWithNothingOpenLaunchesItsFrontmostWindow() {
        let first = WindowEntry(id: UUID(), name: "window 1", isOpen: false)
        let second = WindowEntry(id: UUID(), name: "window 2", isOpen: false)
        #expect(WindowBook(entries: [first, second], frontmost: second.id).launchIDs == [second.id])
        #expect(WindowBook(entries: [first, second]).launchIDs == [first.id])
    }

    @Test func renameRefusesABlankName() {
        var book = WindowBook.load(stateDirectory: directory)
        let blank = book.rename(LocalWindow.id, to: " \t"), renamed = book.rename(LocalWindow.id, to: " main ")
        #expect(!blank && renamed && book.entry(LocalWindow.id)?.name == "main")
    }

    @Test func theLastWindowIsNeverRemoved() {
        var book = WindowBook.load(stateDirectory: directory)
        let last = book.remove(LocalWindow.id)
        #expect(!book.canRemove && !last)
        let second = book.add()
        let removed = book.remove(second.id)
        #expect(removed && book.entries.map(\.id) == [LocalWindow.id] && book.frontmost == nil)
    }

    @Test func steppingWrapsThroughOpenWindowsAndNeedsTwo() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(WindowBook.step(ids, from: ids[2], .next) == ids[0])
        #expect(WindowBook.step(ids, from: ids[0], .previous) == ids[2])
        #expect(WindowBook.step([ids[0]], from: ids[0], .next) == nil)
        #expect(WindowBook.step(ids, from: UUID(), .next) == nil)
    }
}
