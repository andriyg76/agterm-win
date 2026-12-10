import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

struct ServerRestoreProgramTests {
    private func program(pin: String? = nil, captured: [String]? = nil, initial: String? = nil, wait: Bool = false,
                         denylist: Set<String> = CommandRestore.defaultDenylist) -> ServerShell.Program {
        ServerRestore.program(pin: pin, captured: captured, initial: initial, wait: wait, shell: "zsh", denylist: denylist)
    }

    @Test func aPinWinsOverTheCaptureAndTheCreationCommand() {
        #expect(program(pin: "claude --resume abc", captured: ["htop"], initial: "make") == .returning("claude --resume abc"))
    }

    @Test func aPinToNothingStartsAPlainShell() {
        #expect(program(pin: "", captured: ["htop"], initial: "make") == .loginShell)
    }

    @Test func aPinWithAControlCharacterStartsAPlainShell() {
        #expect(program(pin: "ls\nrm -rf x") == .loginShell)
    }

    @Test func aCaptureReplaysBeforeTheCreationCommand() {
        #expect(program(captured: ["claude", "--continue"], initial: "make") == .replay(["claude", "--continue"]))
    }

    @Test func withNothingCapturedTheCreationCommandRunsAsCreated() {
        #expect(program(initial: "make", wait: true) == .command("make", wait: true))
        #expect(program() == .loginShell)
    }

    @Test(arguments: [["tmux", "attach"], ["vim", "a\u{1B}b"], ["cat", "caf\u{FFFD}"]])
    func aRefusedCaptureStillPreemptsTheCreationCommand(argv: [String]) {
        #expect(program(captured: argv, initial: "make") == .loginShell)
    }

    @Test func theDenylistIsTheOneGiven() {
        #expect(program(captured: ["tmux"], denylist: []) == .replay(["tmux"]))
        #expect(program(captured: ["htop"], denylist: ["htop"]) == .loginShell)
    }

    @Test func aCaptureTooLongToReplayStartsAPlainShell() {
        #expect(program(captured: ["echo", String(repeating: "x", count: ControlSessionRestartOptions.maxCommandBytes)]) == .loginShell)
    }

    @Test func captureRecordsAProgramAndClearsForAShell() {
        let program = RestartReplay.Observation(foreground: .program(["htop"]), isDaemonLeader: false, workingDirectory: nil)
        let shell = RestartReplay.Observation(foreground: .foregroundShell("zsh"), isDaemonLeader: true, workingDirectory: nil)
        let wrapper = RestartReplay.Observation(foreground: .program(["/bin/zsh", "-lic", "script"]), isDaemonLeader: true,
                                                workingDirectory: nil)
        let unreadable = RestartReplay.Observation(foreground: nil, isDaemonLeader: false, workingDirectory: nil)

        #expect(ServerRestore.capture(program, shell: "zsh") == .program(["htop"]))
        #expect(ServerRestore.capture(shell, shell: "zsh") == ServerRestore.Capture.none)
        #expect(ServerRestore.capture(wrapper, shell: "zsh") == ServerRestore.Capture.none)
        #expect(ServerRestore.capture(unreadable, shell: "zsh") == .keep)
    }
}

@MainActor
struct ServerRestoreTests {
    private let harness: ServerHarness
    private let foregrounds = ForegroundBox()
    private let observer: PaneObserver

    final class ForegroundBox: @unchecked Sendable {
        var value: [Int32: CommandRestore.PaneForeground] = [:]
        func observation(_ leader: Int32, _: String?) -> RestartReplay.Observation {
            RestartReplay.Observation(foreground: value[leader], isDaemonLeader: false, workingDirectory: nil)
        }
    }

    init() throws {
        harness = try ServerHarness()
        let foregrounds = foregrounds
        observer = PaneObserver(store: harness.store, panes: harness.panes, cwd: { _ in nil }, observe: foregrounds.observation)
        harness.actions.replayObservation = foregrounds.observation
    }

    private func session(split: Bool = false, command: String? = nil) throws -> Session {
        let session = try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: "/tmp", workspace: nil, workspaceName: nil, createWorkspace: nil, command: command, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
        if split { _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on") }
        return session
    }

    private func record(_ identity: UUID, pid: Int32) -> ZmxSessionRecord {
        ZmxSessionRecord(name: ZmxSupport.daemonName(for: identity), clients: 0, leaderPID: pid)
    }

    private var later: Date { Date().addingTimeInterval(1) }

    private func replay(_ argv: [String]) -> String {
        ZmxReplayScript.render(argv: argv, integrationDirectory: harness.panes.configuration.resourcesDirectory + "/shell-integration/zsh",
                               inheritedZdotdir: nil, shell: "/bin/zsh")
    }

    private func saved(_ session: Session) -> SessionSnapshot? {
        (try? PersistenceStore(directory: URL(fileURLWithPath: harness.scratch.state)).loadChecked())?
            .workspaces.flatMap(\.sessions).first { $0.id == session.id }
    }

    @Test func aListingCapturesEachPanesProgramAndSavesIt() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)
        foregrounds.value = [100: .program(["claude", "--continue"]), 101: .foregroundShell("zsh")]

        observer.apply([record(session.paneIdentity, pid: 100), record(split, pid: 101)], listedAt: later)

        #expect(session.foregroundCommand == ["claude", "--continue"])
        #expect(session.splitForegroundCommand == nil)
        #expect(saved(session)?.foregroundCommand == ["claude", "--continue"])
    }

    @Test func captureWaitsForItsIntervalAndKeepsWhatItCannotRead() throws {
        let session = try session()
        let listing = [record(session.paneIdentity, pid: 100)]
        let start = later
        foregrounds.value = [100: .program(["htop"])]
        observer.apply(listing, listedAt: start)

        foregrounds.value = [100: .foregroundShell("zsh")]
        observer.apply(listing, listedAt: start.addingTimeInterval(observer.captureInterval / 2))
        #expect(session.foregroundCommand == ["htop"])

        foregrounds.value = [:]
        observer.apply(listing, listedAt: start.addingTimeInterval(observer.captureInterval))
        #expect(session.foregroundCommand == ["htop"])
    }

    @Test func aLostPaneAtStartReplaysItsCaptureInALoginShell() throws {
        let session = try session()
        session.foregroundCommand = ["claude", "--continue"]
        session.daemonBackedPanes.removeAll()
        let launches = harness.runner.launches.count

        observer.apply([], listedAt: later, replayingLost: true)

        #expect(!session.ended)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
        #expect(harness.runner.launches.count == launches + 1)
        #expect(harness.runner.launches.last?.argv.last == replay(["claude", "--continue"]))
        #expect(harness.runner.launches.last?.directory == "/tmp")
    }

    @Test func aLostSplitAtStartReplaysItsPinAndKeepsTheSplit() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)
        harness.store.setRestoreCommand("npm run dev", pane: .right, forSession: session.id)
        session.splitForegroundCommand = ["htop"]

        observer.apply([record(session.paneIdentity, pid: 100)], listedAt: later, replayingLost: true)

        #expect(session.hasSplit)
        #expect(session.daemonBackedPanes.contains(split))
        let script = ZmxReplayScript.render(commandLine: "npm run dev", integrationDirectory: harness.panes.configuration.resourcesDirectory
                                                + "/shell-integration/zsh", inheritedZdotdir: nil, shell: "/bin/zsh")
        #expect(harness.runner.launches.last?.argv.last == script)
    }

    @Test func anExitedPaneAtStartClosesAsBefore() throws {
        let session = try session()
        session.foregroundCommand = ["htop"]
        FileManager.default.createFile(atPath: harness.panes.exitRecord(session.paneIdentity), contents: nil)
        let launches = harness.runner.launches.count

        observer.apply([], listedAt: later, replayingLost: true)

        #expect(harness.store.session(withID: session.id) == nil)
        #expect(harness.runner.launches.count == launches)
    }

    @Test func aLostPaneAfterStartStillEndsItsSession() throws {
        let session = try session()
        session.foregroundCommand = ["htop"]

        observer.apply([], listedAt: later)

        #expect(session.ended)
    }

    @Test func theDenylistFileReplacesTheDefault() throws {
        let config = harness.scratch.root + "/.config/agterm"
        try FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
        try "# mine\nhtop\n".write(toFile: config + "/restore-denylist.conf", atomically: true, encoding: .utf8)
        let denied = try session(), allowed = try session()
        denied.foregroundCommand = ["htop"]
        allowed.foregroundCommand = ["tmux", "attach"]
        denied.daemonBackedPanes.removeAll()
        allowed.daemonBackedPanes.removeAll()

        observer.apply([], listedAt: later, replayingLost: true)

        let scripts = harness.runner.launches.suffix(2).map { $0.argv.last }
        #expect(scripts.contains(replay(["tmux", "attach"])))
        #expect(!scripts.contains(replay(["htop"])))
    }

    @Test func sessionRestorePinsAPaneAndTreeReadsItBack() async throws {
        let session = try session(split: true)
        var args = ControlArgs(pane: "right")
        args.mode = "set"
        args.command = "claude --resume abc"

        let reply = await harness.actions.serve(ControlRequest(cmd: .sessionRestore, target: session.id.uuidString, args: args))

        #expect(reply.ok)
        #expect(reply.result?.pane == "right")
        let node = harness.actions.tree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.splitRestoreCommand == "claude --resume abc")
        #expect(node?.restoreCommand == nil)
        #expect(saved(session)?.splitRestoreCommand == "claude --resume abc")
    }

    @Test func sessionRestoreNoneAndClearByPaneID() async throws {
        let session = try session()
        var args = ControlArgs()
        args.mode = "none"
        args.paneID = session.paneIdentity.uuidString
        _ = await harness.actions.serve(ControlRequest(cmd: .sessionRestore, target: session.id.uuidString, args: args))
        #expect(session.restoreCommand == "")

        args.mode = "clear"
        _ = await harness.actions.serve(ControlRequest(cmd: .sessionRestore, target: session.id.uuidString, args: args))
        #expect(session.restoreCommand == nil)
    }

    @Test(arguments: [("right" as String?, nil as String?, "session has no split"),
                      ("scratch", nil, "the scratch terminal is never restored"), (nil, "bogus", "unknown pane id: bogus")])
    func sessionRestoreRefusesAPaneItCannotPin(pane: String?, paneID: String?, error: String) async throws {
        let session = try session()
        var args = ControlArgs(pane: pane)
        args.mode = "set"
        args.command = "htop"
        args.paneID = paneID

        let reply = await harness.actions.serve(ControlRequest(cmd: .sessionRestore, target: session.id.uuidString, args: args))

        #expect(reply.error == error)
        #expect(session.restoreCommand == nil)
    }

    @Test func restoreCaptureCountsProgramsAndRestoreClearDropsThem() async throws {
        let busy = try session(), idle = try session()
        harness.runner.records = [record(busy.paneIdentity, pid: 100), record(idle.paneIdentity, pid: 101)]
        foregrounds.value = [100: .program(["htop"]), 101: .foregroundShell("zsh")]

        let capture = await harness.actions.serve(ControlRequest(cmd: .restoreCapture))

        #expect(capture.result?.count == 1)
        #expect(capture.result?.text == "captured 1 pane")
        #expect(saved(busy)?.foregroundCommand == ["htop"])

        let clear = await harness.actions.serve(ControlRequest(cmd: .restoreClear))

        #expect(clear.ok)
        #expect(busy.foregroundCommand == nil)
        #expect(saved(busy)?.foregroundCommand == nil)
    }
}

@MainActor
struct ServerRestoreLifecycleTests {
    private func listingRunner() -> FakeZmxRunner {
        let runner = FakeZmxRunner()
        runner.onCreate = { launch in
            runner.records = (runner.records ?? []) + [ZmxSessionRecord(name: launch.name, clients: 0, leaderPID: 100)]
        }
        return runner
    }

    @Test func aCaptureOutlivesTheServerAndReplaysWhenTheHostLostTheDaemon() throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let identity = AppIdentity(version: "1.2.3")
        let first = try AgtermServer.start(configuration: scratch.configuration(), identity: identity, environment: scratch.environment,
                                           runner: listingRunner())
        let reply = first.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false))
        let id = try #require(reply.result?.id.flatMap(UUID.init(uuidString:)))
        try #require(first.store.session(withID: id)).foregroundCommand = ["claude", "--continue"]
        first.stop()

        let runner = listingRunner()
        let second = try AgtermServer.start(configuration: scratch.configuration(), identity: identity, environment: scratch.environment,
                                            runner: runner)
        defer { second.stop() }

        let session = try #require(second.store.session(withID: id))
        #expect(!session.ended)
        #expect(session.foregroundCommand == ["claude", "--continue"])
        let script = ZmxReplayScript.render(argv: ["claude", "--continue"], integrationDirectory: second.configuration.resourcesDirectory
                                                + "/shell-integration/zsh", inheritedZdotdir: nil, shell: "/bin/zsh")
        #expect(runner.launches.map { $0.argv.last } == [script])
    }
}
