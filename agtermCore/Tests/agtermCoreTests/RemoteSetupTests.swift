import Foundation
import Testing
@testable import agtermCore

struct RemoteSetupTests {
    private let linux = RemoteHostProbe.Server.linux(architecture: "x86_64")

    private func report(_ running: RemoteHostState.Running, installed: String? = nil, terminal: Bool = false, shipped: String? = "0.46.0-agw",
                        manager: UserManagerState? = .ready) -> RemoteSetup.Report {
        let facts = RemoteHostState.Facts(running: running, installedServer: installed, terminalInstalled: terminal)
        let action = RemoteHostState.action(facts, host: "box", target: .linux(architecture: "x86_64"), shipped: shipped, policy: .ask)
        return RemoteSetup.report(server: linux, facts: facts, action: action, userManager: manager)
    }

    private func states(_ report: RemoteSetup.Report) -> [String] {
        report.steps.map { "\($0.id.rawValue):\($0.state.rawValue)" + ($0.reason.map { ":\($0)" } ?? "") }
    }

    @Test func aFreshHostNeedsAnInstall() {
        let fresh = report(.nothing)
        #expect(fresh.next == .install)
        #expect(states(fresh) == ["reachable:done", "release:done", "server:action:notInstalled", "running:skipped:notInstalled", "userManager:done"])
    }

    @Test func aRunningServerOfTheShippedVersionIsDone() {
        let ready = report(.server(version: "0.46.0-agw"), installed: "0.46.0-agw")
        #expect(ready.next == .none)
        #expect(ready.steps.allSatisfy { $0.state == .done })
        #expect(ready.step(.server)?.detail == "0.46.0-agw")
    }

    @Test func aStoppedServerAsksForAStart() {
        let stopped = report(.nothing, installed: "0.46.0-agw")
        #expect(stopped.next == .start)
        #expect(stopped.step(.running) == RemoteSetup.Step(.running, .action, reason: "stopped"))
    }

    @Test func anOlderServerAsksAboutItsVersion() {
        let older = report(.server(version: "0.45.0-agw"), installed: "0.45.0-agw")
        #expect(older.next == .askVersion)
        #expect(older.step(.server) == RemoteSetup.Step(.server, .action, reason: "versionDiffers", detail: "0.45.0-agw 0.46.0-agw"))
    }

    @Test func aStoppedTerminalAsksAndARunningOneServes() {
        #expect(report(.nothing, terminal: true).next == .askTerminal)
        let terminal = report(.terminal(version: "0.46.0"), terminal: true)
        #expect(terminal.next == .none)
        #expect(terminal.step(.server)?.state == .skipped && terminal.step(.running)?.reason == "terminal")
    }

    @Test func aHiddenUserBusNeedsRoot() {
        let hidden = report(.nothing, installed: "0.46.0-agw", manager: .busHidden)
        #expect(hidden.step(.userManager) == RemoteSetup.Step(.userManager, .needsRoot, reason: "busHidden"))
        #expect(report(.nothing, manager: nil).step(.userManager)?.state == .skipped)
    }

    @Test func noReleaseRefusesAndSkipsTheRest() {
        let mac = RemoteSetup.report(server: .unavailable("a Mac serves its own"), facts: nil, action: nil, userManager: nil)
        #expect(mac.next == .refuse)
        #expect(states(mac) == ["reachable:done", "release:failed:noRelease", "server:skipped", "running:skipped", "userManager:skipped"])
        #expect(mac.step(.release)?.detail == "a Mac serves its own")
    }

    @Test func anUnansweredOrUnreachableHostRefuses() {
        let unanswered = RemoteSetup.report(server: linux, facts: nil, action: nil, userManager: nil)
        #expect(unanswered.next == .refuse && unanswered.step(.server)?.reason == "unanswered")
        let gone = RemoteSetup.unreachable("wsl.exe exited 1")
        #expect(states(gone) == ["reachable:failed:unreachable", "release:skipped", "server:skipped", "running:skipped", "userManager:skipped"])
    }

    @Test func theUserManagerProbeReadsItsMarker() {
        #expect(UserManagerState(probeOutput: Data("noise\nagterm-user-manager 4\n".utf8)) == .busHidden)
        #expect(UserManagerState(probeOutput: Data("agterm-user-manager 0\r\n".utf8)) == .ready)
        #expect(UserManagerState(probeOutput: Data("agterm-user-manager 3\n".utf8)) == .notRunning)
        #expect(UserManagerState(probeOutput: Data("sh: not found\n".utf8)) == .unreachable)
    }

    @Test func theInstallerExitNamesItsOutcome() {
        #expect([0, 3, 4, 1].map { RemoteSetup.InstallOutcome(exitCode: $0) } == [.installed, .hooksIncomplete, .notStarted, .failed])
    }

    @Test func theJSONCarriesIdsAndOmitsEmptyDetail() throws {
        let json = report(.nothing, installed: "0.46.0-agw").json
        #expect(json["next"] as? String == "start")
        let steps = try #require(json["steps"] as? [[String: Any]])
        #expect(steps.map { $0["id"] as? String } == RemoteSetup.StepID.allCases.map(\.rawValue))
        #expect(steps[0]["reason"] == nil && steps[0]["detail"] == nil)
        #expect(steps[3]["reason"] as? String == "stopped")
    }
}
