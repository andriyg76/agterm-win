import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

/// DiskGate stands in for the disk: each write waits until the gate opens, then is recorded or fails as told.
final class DiskGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var open = false
    private var failing: Set<String> = []
    private(set) var written: [String] = []
    private(set) var reports: [String] = []

    init(open: Bool = false) { self.open = open }

    func hold() {
        condition.lock()
        open = false
        condition.unlock()
    }

    func release() {
        condition.lock()
        open = true
        condition.broadcast()
        condition.unlock()
    }

    func fail(_ name: String, _ on: Bool = true) {
        condition.lock()
        if on { failing.insert(name) } else { failing.remove(name) }
        condition.unlock()
    }

    var log: [String] {
        condition.lock()
        defer { condition.unlock() }
        return written
    }

    var reported: [String] {
        condition.lock()
        defer { condition.unlock() }
        return reports
    }

    func writer() -> QueuedFileWriter {
        QueuedFileWriter(put: { [self] data, url in try put(data, url) }, report: { [self] message in
            condition.lock()
            reports.append(message)
            condition.unlock()
        })
    }

    private struct Refused: Error {}

    private func put(_ data: Data, _ url: URL) throws {
        condition.lock()
        defer { condition.unlock() }
        // a ceiling only, for a test that fails to open the gate
        let deadline = Date().addingTimeInterval(30)
        while !open { guard condition.wait(until: deadline) else { break } }
        if failing.contains(url.lastPathComponent) { throw Refused() }
        written.append("\(url.lastPathComponent)=\(String(decoding: data, as: UTF8.self))")
        try data.writeAtomically(to: url)
    }
}

struct QueuedFileWriterTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    @Test func writesLandInTheOrderTheyWereMadeAcrossFiles() throws {
        let gate = DiskGate()
        let writer = gate.writer()
        try writer.write(bytes("a1"), to: file("a"))
        try writer.write(bytes("b1"), to: file("b"))
        try writer.write(bytes("a2"), to: file("a"))
        gate.release()
        #expect(writer.flush(file("a")))
        #expect(gate.log == ["a=a1", "b=b1", "a=a2"])
        #expect(try String(contentsOf: file("a"), encoding: .utf8) == "a2")
    }

    @Test func backToBackWritesOfOneFileLandOnce() throws {
        let gate = DiskGate()
        let writer = gate.writer()
        try writer.write(bytes("x"), to: file("other"))
        try writer.write(bytes("a1"), to: file("a"))
        try writer.write(bytes("a2"), to: file("a"))
        gate.release()
        #expect(writer.flush(file("a")))
        #expect(gate.log == ["other=x", "a=a2"])
    }

    @Test func aReadGetsTheNewestQueuedContentUntilItLands() throws {
        let gate = DiskGate()
        let writer = gate.writer()
        try writer.write(bytes("a1"), to: file("a"))
        #expect(writer.pending(file("a")) == bytes("a1"))
        try writer.write(bytes("a2"), to: file("a"))
        #expect(writer.pending(file("a")) == bytes("a2"))
        #expect(writer.pending(file("b")) == nil)
        gate.release()
        #expect(writer.flush(file("a")))
        #expect(writer.pending(file("a")) == nil)
    }

    @Test func aFailedWriteIsReportedAndTheNextOneWritesTheNewestState() throws {
        let gate = DiskGate(open: true)
        let writer = gate.writer()
        gate.fail("a")
        try writer.write(bytes("a1"), to: file("a"))
        #expect(!writer.flush(file("a")))
        #expect(writer.failed(file("a")))
        #expect(gate.reported.count == 1)
        gate.fail("a", false)
        try writer.write(bytes("a2"), to: file("a"))
        #expect(writer.flush(file("a")))
        #expect(!writer.failed(file("a")))
        #expect(try String(contentsOf: file("a"), encoding: .utf8) == "a2")
    }

    @Test func aFailedWriteStaysReadableUntilALaterWriteOfItsFileLands() throws {
        let gate = DiskGate(open: true)
        let writer = gate.writer()
        gate.fail("a")
        try writer.write(bytes("a1"), to: file("a"))
        #expect(!writer.flush(file("a")))
        // Recent Closed reads before it saves: what the failed write carried is not dropped by the next save
        #expect(writer.pending(file("a")) == bytes("a1"))
        gate.fail("a", false)
        try writer.write(bytes("a2"), to: file("a"))
        #expect(writer.flush(file("a")))
        #expect(writer.pending(file("a")) == nil)
    }

    @MainActor @Test func theTreeShowsAQueuedSaveThatFailedAndClearsOnceOneLands() throws {
        let gate = DiskGate(open: true)
        let writer = gate.writer()
        let persistence = PersistenceStore(directory: directory, writer: writer)
        let store = AppStore(persistence: persistence)
        gate.fail("workspaces.json")
        store.save()
        _ = persistence.flush()
        // the save returned before its write failed: the tree learns it from the writer, not from the next save
        #expect(store.controlTree(paneForeground: { _ in nil }).snapshotUnsaved == true)
        gate.fail("workspaces.json", false)
        store.save()
        _ = persistence.flush()
        #expect(store.controlTree(paneForeground: { _ in nil }).snapshotUnsaved == nil)
    }

    @Test func aClosedWriterDropsItsQueueAndLaterWritesAndWaitsForNothing() async throws {
        let gate = DiskGate()
        let writer = gate.writer()
        try writer.write(bytes("a1"), to: file("a"))
        try writer.write(bytes("b1"), to: file("b"))
        let through = writer.writes
        #expect(!writer.drain(timeout: 0.05))
        writer.close()
        await writer.settled(through: through)
        try writer.write(bytes("c1"), to: file("c"))
        gate.release()
        #expect(writer.drain(timeout: 30))
        // a1 was already under way when the writer closed; the rest never reach the disk
        #expect(gate.log.allSatisfy { $0 == "a=a1" })
        #expect(!FileManager.default.fileExists(atPath: file("b").path))
        #expect(!FileManager.default.fileExists(atPath: file("c").path))
    }

    @Test func theJournalIsNotWrittenOverACatalogThatDidNotLand() throws {
        let gate = DiskGate(open: true)
        let writer = gate.writer()
        gate.fail("workspaces.json")
        try writer.write(bytes("c1"), to: file("workspaces.json"))
        writer.write(bytes("j1"), to: file("pending-closes.json"), unlessFailed: file("workspaces.json"))
        #expect(!writer.flush(file("pending-closes.json")))
        #expect(gate.log.isEmpty)
        gate.fail("workspaces.json", false)
        try writer.write(bytes("c2"), to: file("workspaces.json"))
        writer.write(bytes("j2"), to: file("pending-closes.json"), unlessFailed: file("workspaces.json"))
        #expect(writer.flush(file("pending-closes.json")))
        #expect(gate.log == ["workspaces.json=c2", "pending-closes.json=j2"])
    }

    @Test func settledSuspendsUntilTheWritesItNamesLand() async throws {
        let gate = DiskGate()
        let writer = gate.writer()
        try writer.write(bytes("a1"), to: file("a"))
        let through = writer.writes
        let waiting = Task { await writer.settled(through: through); return gate.log }
        try writer.write(bytes("b1"), to: file("b"))
        gate.release()
        let seen = await waiting.value
        #expect(seen.first == "a=a1")
        await writer.settled(through: 0)
    }

    @Test func aStoppingServerGivesUpOnADiskThatDoesNotAnswer() throws {
        let gate = DiskGate()
        let writer = gate.writer()
        try writer.write(bytes("a1"), to: file("a"))
        #expect(!writer.drain(timeout: 0.01))
        gate.release()
        #expect(writer.drain(timeout: 30))
    }

    @Test func theStoresReadWhatTheyQueuedBeforeItLands() throws {
        let gate = DiskGate()
        let writer = gate.writer()
        let recent = RecentClosedStore(directory: directory, writer: writer)
        let first = RecentClosedItem(kind: .session, title: "one", subtitle: nil)
        // another kind: two session entries without a snapshot count as the same session
        let second = RecentClosedItem(kind: .workspace, title: "two", subtitle: nil)
        recent.record(first)
        #expect(writer.pending(directory.appendingPathComponent("recent-closed.json")) != nil)
        #expect(recent.load().map(\.title) == ["one"])
        recent.record(second)
        #expect(recent.load().map(\.title) == ["two", "one"])
        let persistence = PersistenceStore(directory: directory, writer: writer)
        try persistence.save(Snapshot())
        #expect((try? persistence.loadChecked()) != nil)
        gate.release()
        #expect(persistence.flush())
        #expect(RecentClosedStore(directory: directory).load().map(\.title) == ["two", "one"])
    }
}

@MainActor
private final class Replied {
    var done = false
}

@MainActor
struct ServerStateWriteTests {
    @Test func aCloseRepliesOnceItsWritesLandWhileTheServerAnswersOthers() async throws {
        let gate = DiskGate(open: true)
        let writer = gate.writer()
        let harness = try ServerHarness(history: true, writer: writer)
        let session = try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: true)))
        #expect(writer.flush(URL(fileURLWithPath: harness.scratch.state + "/workspaces.json")))
        gate.hold()
        let before = writer.writes
        let replied = Replied()
        let closing = Task { @MainActor in
            let reply = await harness.actions.serve(ControlRequest(cmd: .sessionClose, target: session.id.uuidString))
            replied.done = true
            return reply
        }
        // the close has queued its writes and waits on them; a bound on yields, not a wait on time
        for _ in 0..<10_000 where writer.writes == before { await Task.yield() }
        #expect(writer.writes > before)
        // the disk holds every write, yet another request is answered meanwhile: the main actor is free
        let version = await harness.actions.serve(ControlRequest(cmd: .version))
        #expect(version.ok)
        #expect(!replied.done)
        gate.release()
        let closed = await closing.value
        #expect(closed.ok)
        let saved = try PersistenceStore(directory: URL(fileURLWithPath: harness.scratch.state)).loadChecked()
        #expect(!saved.workspaces.flatMap(\.sessions).contains { $0.id == session.id })
    }
}
