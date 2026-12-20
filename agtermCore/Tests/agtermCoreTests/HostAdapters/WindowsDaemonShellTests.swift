import Foundation
import Testing
@testable import agtermCore

@Suite struct WindowsDaemonShellTests {
    private let daemon = ProcessRecord(pid: 40, started: 1_000, parent: 4, executable: "zmx.exe")

    private func child(_ pid: Int32, _ executable: String, started: Int64 = 1_100, parent: Int32 = 40) -> ProcessRecord {
        ProcessRecord(pid: pid, started: started, parent: parent, executable: executable)
    }

    @Test func theDaemonsOneChildBesideItsConsoleHostIsTheShell() {
        let table = [daemon, child(41, "conhost.exe"), child(42, "pwsh.exe", started: 1_200), child(43, "git.exe", parent: 42)]

        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: table) == DaemonShell(pid: 42, started: 1_200))
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [daemon, child(41, "OpenConsole.exe"), child(42, "cmd.exe")])?.pid == 42)
    }

    @Test func aChildOfAnEarlierHolderOfTheDaemonsPidIsNotItsShell() {
        let table = [daemon, child(41, "conhost.exe"), child(39, "cmd.exe", started: 900), child(42, "pwsh.exe")]

        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: table)?.pid == 42)
    }

    @Test func anAmbiguousOrUnreadableTableNamesNoShell() {
        // the shell ended while the daemon still runs
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [daemon, child(41, "conhost.exe")]) == nil)
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [daemon, child(42, "pwsh.exe"), child(44, "cmd.exe")]) == nil)
        // a start that could not be read, the daemon's or a child's
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [daemon, child(42, "pwsh.exe", started: 0)]) == nil)
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [daemon, child(42, "pwsh.exe"), child(44, "cmd.exe", started: 0)]) == nil)
        let unread = ProcessRecord(pid: 40, started: 0, parent: 4, executable: "zmx.exe")
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [unread, child(42, "pwsh.exe")]) == nil)
        #expect(WindowsDaemonShell.shell(ofDaemon: 40, in: [child(42, "pwsh.exe")]) == nil)
    }

    @Test func aCreationTimeReadsAsMicrosecondsSinceTheEpoch() {
        // 2026-01-01T00:00:00Z as a FILETIME
        let ticks: Int64 = (11_644_473_600 + 1_767_225_600) * 10_000_000 + 15
        #expect(WindowsDaemonShell.started(fileTimeTicks: ticks) == 1_767_225_600 * 1_000_000 + 1)
    }
}

@MainActor
@Suite struct LaunchCompletionsTests {
    @Test func aStoreKeepsASavedCompletionOnlyWhereItsOwnProbeFindsTheSameShell() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil, daemonProbe: { _ in .running(42) })
        let workspace = store.addWorkspace(name: "work")
        func completed() throws -> Session {
            let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
            session.surface = SpySurface(backedByZmx: true)
            store.setAgentIndicator(AgentIndicator(status: .completed), forSession: session.id)
            return session
        }
        let kept = try completed(), replaced = try completed(), unread = try completed(), gone = try completed()
        func relaunch(_ probe: ((UUID) -> DaemonProbe)?) throws -> [AgentStatus?] {
            let restored = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil, daemonProbe: probe)
            restored.restore(from: try restored.persistence.loadChecked(), launchRestore: true)
            restored.settleRestoredCompletions()
            return [kept, replaced, unread, gone].map { restored.session(withID: $0.id)?.agentIndicator.status }
        }

        let statuses = try relaunch { pane in
            switch pane {
            case kept.paneIdentity: .running(42)
            case replaced.paneIdentity: .running(42, started: 2)
            case unread.paneIdentity: .unknown
            default: .absent
            }
        }

        #expect(statuses == [.completed, .idle, .idle, .idle])
        // the drop was saved, and a launch with no probe keeps none
        #expect(try relaunch { _ in .running(42) } == [.completed, .idle, .idle, .idle])
        #expect(try relaunch(nil) == [.idle, .idle, .idle, .idle])
    }
}
