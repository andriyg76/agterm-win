import AgtermWinKit
import Foundation
import Testing
import agtermCore

/// A window file that did not read at launch is never written over: it is moved aside when it is broken, and kept as it
/// is, with no saves, when it is busy or a newer agterm's.
@MainActor
struct LocalWindowFileTests {
    private let state = FileManager.default.temporaryDirectory.appendingPathComponent("local-window-file-\(UUID().uuidString)")
    private var windows: URL { state.appendingPathComponent("windows") }
    // its own window per test: `LocalWindow.problems` is shared, and the tests run at once
    private let id = UUID()
    private var file: URL { LocalWindow.file(stateDirectory: state, window: id) }

    private func write(_ text: String) throws -> Data {
        try FileManager.default.createDirectory(at: windows, withIntermediateDirectories: true)
        let data = Data(text.utf8)
        try data.write(to: file)
        return data
    }

    /// everyFile is each file under `windows/` with its bytes.
    private func everyFile() throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: windows.path)
        return try names.reduce(into: [:]) { files, name in
            var directory: ObjCBool = false
            let url = windows.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue else { return }
            files[name] = try Data(contentsOf: url)
        }
    }

    /// A saved window from a working build with one session, then broken by hand.
    private func savedWindow() throws -> String {
        let first = LocalWindow.load(stateDirectory: state, window: id).store
        _ = try #require(first.addSession(toWorkspace: first.rootWorkspace!.id, cwd: "", command: "cmd.exe", select: false))
        #expect(first.saveChecked())
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    // only the API before the fix, so it also shows the overwrite on a build without it
    @Test func aQuitAfterABrokenFileLeavesItsBytesInTheWindowsFolder() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        let saved = try savedWindow()
        let broken = try write(saved.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : \"one\""))
        let store = LocalWindow.load(stateDirectory: state, window: id).store
        // what a normal quit does to an open window
        _ = store.saveChecked()
        #expect(try everyFile().values.contains(broken))
    }

    @Test func aBrokenFileIsMovedAsideAndTheWindowStartsEmptyAndSaves() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        let broken = try write(#"{"version":1,"workspaces":[{"id":"not a uuid"}]}"#)
        let loaded = LocalWindow.load(stateDirectory: state, window: id)
        #expect(loaded.paneIdentities == nil)
        let problem = try #require(LocalWindow.problems[id])
        guard case .broken(_, _, let keptAs?) = problem else { Issue.record("expected a moved file, got \(problem)"); return }
        #expect(URL(fileURLWithPath: keptAs).lastPathComponent.hasPrefix("\(id.uuidString).unreadable-"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: keptAs)) == broken)
        #expect(loaded.store.workspaces.flatMap(\.sessions).isEmpty)
        #expect(loaded.store.saveChecked())
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: URL(fileURLWithPath: keptAs)) == broken)
        #expect(problem.notice.contains("kept as") && problem.notice.contains("starts empty"))
        // later loads in this run read the new file, and the notice stays until agterm starts again
        _ = LocalWindow.load(stateDirectory: state, window: id)
        #expect(LocalWindow.problems[id] == problem)
    }

    @Test func aNewerAgtermsFileStaysWhereItIsAndNothingIsSavedOverIt() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        let saved = try savedWindow()
        let newer = try write(saved.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 7"))
        #expect(newer != Data(saved.utf8))
        let loaded = LocalWindow.load(stateDirectory: state, window: id)
        #expect(LocalWindow.problems[id] == .newer(path: file.path, format: 7))
        #expect(!loaded.store.saveChecked())
        _ = loaded.store.addSession(toWorkspace: loaded.store.rootWorkspace!.id, cwd: "", command: "cmd.exe", select: false)
        loaded.store.save()
        #expect(try everyFile() == ["\(id.uuidString).json": newer])
        #expect(LocalWindow.problems[id]?.notice.contains("newer agterm") == true)
    }

    @Test func aFileThatCannotBeReadIsTriedAgainThenKeptWithNoSaves() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        // a folder in the file's place fails every read, as a file another program holds does
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let started = Date()
        let loaded = LocalWindow.load(stateDirectory: state, window: id)
        #expect(Date().timeIntervalSince(started) >= 0.5)
        guard case .busy(let path, _)? = LocalWindow.problems[id] else {
            Issue.record("expected busy, got \(String(describing: LocalWindow.problems[id]))"); return
        }
        #expect(path == file.path)
        #expect(!loaded.store.saveChecked())
        var directory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.path, isDirectory: &directory) && directory.boolValue)
    }

    @Test func aBrokenFilesNoticeLastsTheRunAfterTheWindowSavedANewFile() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        _ = try write("not json")
        let first = LocalWindow.load(stateDirectory: state, window: id).store
        _ = try #require(first.addSession(toWorkspace: first.rootWorkspace!.id, cwd: "", command: "cmd.exe", select: false))
        #expect(first.saveChecked())
        let again = LocalWindow.load(stateDirectory: state, window: id)
        #expect(again.store.workspaces.flatMap(\.sessions).count == 1)
        #expect(again.paneIdentities == nil)
        guard case .broken(_, _, .some)? = LocalWindow.problems[id] else { Issue.record("the notice lasts the run"); return }
        #expect(!NativeZmx.claims(again.store, window: id).complete)
    }

    @Test func aHeldFileThatGoesAwayIsNotWrittenInThisRun() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        let saved = try savedWindow()
        _ = try write(saved.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 7"))
        _ = LocalWindow.load(stateDirectory: state, window: id)
        try FileManager.default.removeItem(at: file)
        let again = LocalWindow.load(stateDirectory: state, window: id)
        #expect(!again.store.saveChecked())
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func onlyANotFoundLookupIsAMissingFile() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        #expect(LocalWindow.isMissing(file))
        _ = try write("{}")
        #expect(!LocalWindow.isMissing(file))
        #expect(LocalWindow.isNotFound(CocoaError(.fileNoSuchFile)))
        #expect(LocalWindow.isNotFound(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                                               userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))])))
        #expect(!LocalWindow.isNotFound(CocoaError(.fileReadNoPermission)))
        #expect(!LocalWindow.isNotFound(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
    }

    @Test func aHeldFileStaysHeldWhenTheWindowOpensAgainAndItsInventoryIsIncomplete() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let first = LocalWindow.load(stateDirectory: state, window: id)
        #expect(!NativeZmx.claims(first.store, window: id).complete)
        // the file reads now, but this run keeps it as the notice said
        try FileManager.default.removeItem(at: file)
        let saved = try write(#"{"version":1}"#)
        let again = LocalWindow.load(stateDirectory: state, window: id)
        #expect(LocalWindow.problems[id]?.keepsFile == true)
        #expect(!again.store.saveChecked())
        #expect(try Data(contentsOf: file) == saved)
    }

    @Test func aBrokenFileMovedAsideKeepsItsNoticeWhenTheWindowOpensLater() throws {
        defer { try? FileManager.default.removeItem(at: state) }
        _ = try write("not json")
        // an inventory walk loads the closed window first
        _ = LocalWindow.load(stateDirectory: state, window: id)
        let opened = LocalWindow.load(stateDirectory: state, window: id)
        guard case .broken(_, _, .some)? = LocalWindow.problems[id] else { Issue.record("the notice is kept"); return }
        #expect(!NativeZmx.claims(opened.store, window: id).complete)
    }
}
