import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

/// WriteLog records the state writes a server makes, in the order they reach the disk.
private final class WriteLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(name: String, data: Data)] = []
    private var recording = false

    var entries: [(name: String, data: Data)] { lock.withLock { stored } }
    var count: Int { lock.withLock { stored.count } }

    func start() { lock.withLock { recording = true } }

    func append(_ name: String, _ data: Data) {
        lock.withLock { if recording { stored.append((name, data)) } }
    }
}

/// Where a session is after a restart: what a power cut may change, and what it must never lose.
private enum Place: String {
    case live, ended, recent, nowhere
}

/// PowerCutTests run a change on a server, then rebuild its state folder as a power cut after each single state write
/// would leave it, start a server on every one of them and check what it shows. A write after the cut never lands,
/// which is what an atomic write that lost power leaves; the daemons stay as they are.
@MainActor
@Suite(.serialized)
struct PowerCutTests {
    private let identity = AppIdentity(version: "1.2.3")

    private struct Run {
        let initial: [String: Data]
        let writes: [(name: String, data: Data)]
        /// acknowledged is the count of writes that had landed when the change was acknowledged, nil for none.
        let acknowledged: Int?
        let daemons: [ZmxSessionRecord]
    }

    private static func files(_ directory: String) -> [String: Data] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return Dictionary(uniqueKeysWithValues: names.compactMap { name -> (String, Data)? in
            guard name.hasSuffix(".json") || name == "catalog-id" else { return nil }
            return (try? Data(contentsOf: URL(fileURLWithPath: directory + "/" + name))).map { (name, $0) }
        })
    }

    private static func daemonRunner() -> FakeZmxRunner {
        let runner = FakeZmxRunner()
        runner.onCreate = { launch in runner.records = (runner.records ?? []) + [ZmxSessionRecord(name: launch.name, clients: 0)] }
        return runner
    }

    /// record starts a server, runs `setup` and then `act` with its writes logged, and returns what a cut needs.
    private func record(setup: (AgtermServer) async throws -> Void,
                        act: (AgtermServer, FakeZmxRunner) async throws -> Bool) async throws -> Run {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let log = WriteLog()
        let writer = QueuedFileWriter(put: { data, url in
            try data.writeAtomically(to: url)
            log.append(url.lastPathComponent, data)
        })
        let runner = Self.daemonRunner()
        let server = try AgtermServer.start(configuration: scratch.configuration(), identity: identity, runner: runner, writer: writer)
        try await setup(server)
        #expect(writer.drain(timeout: 30))
        let initial = Self.files(scratch.state)
        log.start()
        let acknowledges = try await act(server, runner)
        let acknowledged = acknowledges ? log.count : nil
        // past an undoable close's grace, so the finalizing writes are logged too
        try await Task.sleep(for: .seconds(AppStore.pendingCloseGraceInterval + 0.5))
        #expect(writer.drain(timeout: 30))
        let writes = log.entries
        // every state file the change touched went through the queue: the replay of all writes is the folder
        var replayed = initial
        for write in writes { replayed[write.name] = write.data }
        let actual = Self.files(scratch.state)
        for name in Set(actual.keys).union(replayed.keys) where name != "catalog-id" {
            #expect(actual[name] == replayed[name], "\(name) changed outside the queue")
        }
        let daemons = runner.records ?? []
        server.stop()
        return Run(initial: initial, writes: writes, acknowledged: acknowledged, daemons: daemons)
    }

    /// restart starts a server on the folder a cut after `count` writes leaves and reports where each session is.
    private func restart(_ run: Run, after count: Int, sessions: [UUID]) throws -> (places: [Place], unbooked: Int) {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        try FileManager.default.createDirectory(atPath: scratch.state, withIntermediateDirectories: true)
        for (name, data) in run.initial { try data.write(to: URL(fileURLWithPath: scratch.state + "/" + name)) }
        for write in run.writes.prefix(count) { try write.data.writeAtomically(to: URL(fileURLWithPath: scratch.state + "/" + write.name)) }
        let runner = FakeZmxRunner()
        runner.records = run.daemons
        let server = try AgtermServer.start(configuration: scratch.configuration(), identity: identity, runner: runner)
        defer { server.stop() }
        for session in server.store.workspaces.flatMap(\.sessions) where !session.ended {
            #expect(!session.daemonBackedPanes.isEmpty, "cut after \(count): \(session.id) is live with no daemon")
        }
        let panes = Set(server.store.workspaces.flatMap(\.sessions).flatMap(\.daemonBackedPanes).map(ZmxSupport.daemonName(for:)))
        let unbooked = run.daemons.filter { !panes.contains($0.name) }.count
        let recent = (try? String(contentsOfFile: scratch.state + "/recent-closed.json", encoding: .utf8)) ?? ""
        return (sessions.map { id in
            if let session = server.store.session(withID: id) { return session.ended ? .ended : .live }
            return recent.contains(id.uuidString) ? .recent : .nowhere
        }, unbooked)
    }

    /// cuts restarts after every write and checks the rules every cut keeps: the start succeeds, a session the
    /// finished change keeps somewhere is never lost, and an acknowledged change is there once its writes landed.
    private func cuts(_ name: String, _ run: Run, sessions: [UUID], acknowledged: (Place) -> Bool) throws {
        let before = try restart(run, after: 0, sessions: sessions).places
        let final = try restart(run, after: run.writes.count, sessions: sessions).places
        var table = ["\(name): " + run.writes.map(\.name).joined(separator: ", ")]
        for count in 0...run.writes.count {
            let (places, unbooked) = try restart(run, after: count, sessions: sessions)
            table.append("  after \(count): " + places.map(\.rawValue).joined(separator: " ") + (unbooked > 0 ? " (\(unbooked) daemon with no row)" : ""))
            // a session there before the change and kept by it is somewhere at every cut, if only in Recent Closed
            for (index, place) in places.enumerated() where before[index] != .nowhere && final[index] != .nowhere {
                #expect(place != .nowhere, "\(name), cut after \(count): a session the change keeps is lost")
            }
            if let acknowledgedAt = run.acknowledged, count >= acknowledgedAt {
                let kept = places.allSatisfy { acknowledged($0) }
                #expect(kept, "\(name), cut after \(count): the acknowledged change is missing")
            }
        }
        print(table.joined(separator: "\n"))
    }

    private func newSession(_ server: AgtermServer, workspace: String? = nil) async throws -> Session {
        var args = ControlArgs()
        args.workspace = workspace
        let reply = await server.actions.serve(ControlRequest(cmd: .sessionNew, args: args))
        let id = try #require(reply.result?.id.flatMap(UUID.init(uuidString:)), "\(reply)")
        return try #require(server.store.session(withID: id))
    }

    @Test func aNewSessionIsThereAfterACutOnceItsReplyCame() async throws {
        var created: UUID?
        let run = try await record(setup: { _ in }, act: { server, _ in
            created = try await newSession(server).id
            return true
        })
        try cuts("session.new", run, sessions: [try #require(created)]) { $0 == .live }
    }

    @Test func aPaneExitIsNeverLostByACut() async throws {
        var exited: Session?
        let run = try await record(setup: { server in exited = try await newSession(server) }, act: { server, runner in
            let session = try #require(exited)
            let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
            runner.records = runner.records?.filter { $0.name != daemon }
            for _ in 0..<100 where server.store.session(withID: session.id).map({ !$0.ended }) ?? false {
                await server.observer.tick()
            }
            return false
        })
        try cuts("pane exit", run, sessions: [try #require(exited?.id)]) { _ in true }
    }

    @Test func anAcknowledgedCloseIsNotUndoneByACut() async throws {
        var closed: Session?
        let run = try await record(setup: { server in closed = try await newSession(server) }, act: { server, _ in
            let reply = await server.actions.serve(ControlRequest(cmd: .sessionClose, target: try #require(closed).id.uuidString))
            #expect(reply.ok, "\(reply.error ?? "")")
            return true
        })
        try cuts("session.close", run, sessions: [try #require(closed?.id)]) { $0 != .live }
    }

    @Test func anAcknowledgedWorkspaceDeleteIsNotUndoneByACut() async throws {
        var workspace = ""
        var members: [UUID] = []
        let run = try await record(setup: { server in
            let reply = await server.actions.serve(ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "cut")))
            workspace = try #require(reply.result?.id, "\(reply)")
            for _ in 0..<2 { members.append(try await newSession(server, workspace: workspace).id) }
        }, act: { server, _ in
            let reply = await server.actions.serve(ControlRequest(cmd: .workspaceDelete, target: workspace))
            #expect(reply.ok, "\(reply.error ?? "")")
            return true
        })
        try cuts("workspace.delete", run, sessions: members) { $0 != .live }
    }
}
