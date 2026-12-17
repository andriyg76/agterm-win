import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct WindowsLiveResetTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-reset-\(UUID().uuidString)")
    private let cutoff = Date(timeIntervalSince1970: 1000)

    private func store(sessions: Int) -> (AppStore, [String]) {
        let store = AppStore(persistence: PersistenceStore(directory: directory, fileName: "window.json"), recentClosedStore: nil,
                             paneFinalizer: nil)
        store.ensureRoot()
        let daemons = (0..<sessions).map { _ in
            let session = store.addSession(toWorkspace: store.rootWorkspace!.id, cwd: "", command: "cmd.exe", select: false)!
            return ZmxSupport.localDaemonName(for: session.paneIdentity)
        }
        return (store, daemons)
    }

    private func client(_ listing: @escaping () -> String, calls: @escaping ([String]) -> Void = { _ in }) -> ZmxClient {
        ZmxClient(executablePath: #"C:\zmx\1.0.0-0123456789ab\zmx.exe"#, socketDirectory: #"C:\zmx"#) { _, invocation in
            calls(invocation.arguments)
            return invocation.arguments == ["list"] ? (0, listing()) : (0, "killed\n")
        }
    }

    @Test func onlyAPaneCreatedBeforeTheZmxChangeIsSelected() throws {
        let (store, daemons) = store(sessions: 2)
        let records = try #require(client({ "name=\(daemons[0])\tpid=10\tclients=1\tcreated=999\nname=\(daemons[1])\tpid=11\tclients=1\tcreated=1001\n" }).listSessions())
        let selection = WindowsLiveReset.select(claims: NativeZmx.claims(store), records: records, outdatedBefore: cutoff)
        #expect(selection.inventoryComplete)
        #expect(selection.targets.map(\.daemon) == [daemons[0]] && selection.targets.map(\.reason) == [.outdated])
        #expect(WindowsLiveReset.select(claims: NativeZmx.claims(store), records: records, outdatedBefore: nil).targets.isEmpty)
    }

    @Test func aRequestRefusesInTheMacOrderBeforeAsking() {
        let target = LiveReset.Target(paneIdentity: UUID(), sessionID: UUID(), daemon: "d", leaderPID: 10, reason: .outdated)
        let ready = LiveReset.Selection(targets: [target], inventoryComplete: true)
        var asked = 0
        func request(live: Bool = true, _ selection: LiveReset.Selection?, answer: Bool = true) -> WindowsLiveReset.Request {
            WindowsLiveReset.request(live: live, selection: { selection }, confirm: { _ in asked += 1; return answer })
        }
        #expect(request(live: false, ready) == .refused(.notLive))
        #expect(request(nil) == .refused(.listingFailed))
        #expect(request(LiveReset.Selection(targets: [target], inventoryComplete: false)) == .refused(.inventoryIncomplete))
        #expect(request(LiveReset.Selection(targets: [], inventoryComplete: true)) == .refused(.nothingToReset))
        #expect(asked == 0)
        #expect(request(ready, answer: false) == .cancelled)
        #expect(request(ready) == .confirmed(ready))
    }

    @Test func aConfirmedReplyCarriesTheCountsAndTheDialogBody() {
        let session = UUID()
        let targets = [UUID(), UUID()].map { LiveReset.Target(paneIdentity: $0, sessionID: session, daemon: $0.uuidString, leaderPID: 10, reason: .outdated) }
        let response = WindowsLiveReset.response(.confirmed(LiveReset.Selection(targets: targets, inventoryComplete: true)))
        #expect(response.ok)
        #expect(response.result?.liveReset == ControlLiveResetStatus(sessions: 1, panes: 2, pending: true, outdated: 1))
        #expect(response.result?.text?.hasPrefix("1 live session will be reset. It predates the last Live sessions update") == true)
        #expect(response.result?.text?.contains("agterm quits and reopens itself") == true)
        #expect(WindowsLiveReset.response(.refused(.nothingToReset)).error == "zmx.reset found no live session to reset")
    }

    @Test func zmxResetNeedsForceAndThenAsksTheApp() async {
        let (store, _) = store(sessions: 0)
        var asked = 0
        let context = NativeZmx.Context(store: store, client: nil, decision: RestoreMode.live.launchDecision(liveUnavailableReason: nil),
                                        configured: .live, setConfigured: { _ in true },
                                        resetLive: { asked += 1; return WindowsLiveReset.response(.refused(.nothingToReset)) })
        #expect(await NativeZmx.dispatch(ControlRequest(cmd: .zmxReset), context: context).error == "zmx.reset requires --force")
        let forced = await NativeZmx.dispatch(ControlRequest(cmd: .zmxReset, args: ControlArgs(force: true)), context: context)
        #expect(asked == 1 && forced.error == "zmx.reset found no live session to reset")
    }

    @Test func theBundledZmxIDIsTheStagedRevisionFolder() {
        #expect(WindowsLiveReset.bundledZmxID(executablePath: #"C:\agterm\zmx\1.0.0-0123456789ab\zmx.exe"#) == "1.0.0-0123456789ab")
        #expect(WindowsLiveReset.bundledZmxID(executablePath: #"C:\src\vendor\zmx\zmx.exe"#) == nil)
    }

    @Test func theNextLiveLaunchKillsOnlyWhatStillQualifiesAndDropsTheMarker() throws {
        let (store, daemons) = store(sessions: 3)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let claims = NativeZmx.claims(store).claims
        // daemons[1] was replaced since the confirmation (another leader); daemons[2] is gone
        let targets = zip(claims, daemons).map { LiveReset.Target(paneIdentity: $0.paneIdentity, sessionID: $0.sessionID, daemon: $1,
                                                                   leaderPID: 10, reason: .outdated) }
        let markers = LiveResetMarkerStore(directory: directory)
        try markers.write(LiveReset.Marker(targets: targets))
        var calls: [[String]] = []
        let zmx = client({ "name=\(daemons[0])\tpid=10\tclients=1\tcreated=999\nname=\(daemons[1])\tpid=12\tclients=1\tcreated=999\n" }, calls: { calls.append($0) })
        var alive: Set<Int32> = [10]
        let outcome = try #require(WindowsLiveReset.consume(markers, live: true, claims: NativeZmx.claims(store), client: zmx, outdatedBefore: cutoff,
                                                            isAlive: { alive.contains($0) }, pause: { alive = [] }))
        #expect(calls.filter { $0.first == "kill" } == [["kill", daemons[0], "--force"]])
        #expect(outcome.panes == LiveReset.PaneCounts(confirmed: 3, killed: 1, gone: 1, skipped: 1) && outcome.unconfirmed.isEmpty)
        #expect(WindowsLiveReset.notificationText(outcome)?.contains("Edit ▸ Preferences ▸ Reset Live Sessions…") == true)
        #expect(try markers.consume() == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(LiveReset.consumedFilename).path))
    }

    @Test func aLaunchThatIsNotLiveDiscardsTheMarkerAndKillsNothing() throws {
        let (store, daemons) = store(sessions: 1)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let claim = try #require(NativeZmx.claims(store).claims.first)
        let markers = LiveResetMarkerStore(directory: directory)
        try markers.write(LiveReset.Marker(targets: [LiveReset.Target(paneIdentity: claim.paneIdentity, sessionID: claim.sessionID,
                                                                       daemon: daemons[0], leaderPID: 10, reason: .outdated)]))
        var calls: [[String]] = []
        let zmx = client({ "name=\(daemons[0])\tpid=10\tclients=1\tcreated=999\n" }, calls: { calls.append($0) })
        #expect(WindowsLiveReset.consume(markers, live: false, claims: NativeZmx.claims(store), client: zmx, outdatedBefore: cutoff,
                                         isAlive: { _ in true }) == nil)
        #expect(calls.isEmpty)
        #expect(try markers.consume() == nil)
    }
}
