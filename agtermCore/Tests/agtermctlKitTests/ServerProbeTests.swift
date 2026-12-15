import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct ServerProbeTests {
    private let docker = RemoteCommands.parse("box = docker exec -i box\n").commands
    private let linux = RemoteHostProbe.Platform(system: "Linux", architecture: "x86_64")

    @Test func theReportNamesThePlatformAndWhatTheServerOffers() {
        #expect(ServerProbe.report(host: "box", platform: linux, state: nil, json: false)
            == "system: Linux\narchitecture: x86_64\nagterm-server: linux-x86_64")
    }

    @Test func theReportCarriesWhatRunsAndTheStep() throws {
        let facts = RemoteHostState.Facts(running: .nothing, installedServer: "0.45.5-agw", terminalInstalled: true)
        let human = ServerProbe.report(host: "box", platform: linux, state: (facts, .startServerOrWait), json: false)
        #expect(human.hasSuffix("running: nothing\ninstalled server: 0.45.5-agw\nterminal installed: yes\n"
            + "action: ask: start agterm-server, or wait for agterm-linux"))
        let object = try #require(JSONSerialization.jsonObject(
            with: Data(ServerProbe.report(host: "box", platform: linux, state: (facts, .startServerOrWait), json: true).utf8)) as? [String: Any])
        #expect((object["running"] as? [String: Any])?["kind"] as? String == "nothing")
        #expect(object["installedServer"] as? String == "0.45.5-agw" && object["terminalInstalled"] as? Bool == true)
        #expect((object["action"] as? [String: Any])?["step"] as? String == "start-server-or-wait")
    }

    @Test func theReportCarriesTheSetupSteps() throws {
        let facts = RemoteHostState.Facts(running: .nothing, installedServer: "0.45.5-agw", terminalInstalled: false)
        let setup = RemoteSetup.report(server: .linux(architecture: "x86_64"), facts: facts, action: .startServer, userManager: .busHidden)
        let human = ServerProbe.report(host: "box", platform: linux, state: (facts, .startServer), setup: setup, json: false)
        #expect(human.hasSuffix("setup: next start\n  reachable: done\n  release: done\n  server: done 0.45.5-agw\n"
            + "  running: action stopped\n  userManager: needsRoot busHidden"))
        let object = try #require(JSONSerialization.jsonObject(
            with: Data(ServerProbe.report(host: "box", platform: linux, state: (facts, .startServer), setup: setup, json: true).utf8)) as? [String: Any])
        let json = try #require(object["setup"] as? [String: Any])
        #expect(json["next"] as? String == "start" && (json["steps"] as? [Any])?.count == 5)
    }

    @Test func aHostWithAReleaseAnswersItsUserManager() {
        let facts = RemoteHostState.Facts(running: .server(version: "0.46.0-agw"), installedServer: "0.46.0-agw", terminalInstalled: false)
        var asked: [[String]] = []
        let posix = ServerProbe.setup(.init(destination: "box"), platform: linux, state: (facts, .attach)) { argv in
            asked.append(argv)
            return (true, Data("agterm-user-manager 4\n".utf8))
        }
        #expect(posix.step(.userManager)?.state == .needsRoot && asked.count == 1)
    }

    @Test func aMacIsRefusedWithItsReasonBeforeAnythingElse() {
        let connection = TerminfoInstall.Connection(destination: "box")
        do {
            _ = try ServerProbe.architecture(connection) { _ in (true, Data("Darwin arm64\n".utf8)) }
            Issue.record("a Mac took a release")
        } catch {
            #expect("\(error)".contains("Live sessions"))
        }
    }

    @Test func anUnreadablePlatformNamesWhatItPrinted() {
        do {
            _ = try ServerProbe.platform(.init(destination: "box")) { _ in (false, Data("bad command\n".utf8)) }
            Issue.record("an unreadable platform was accepted")
        } catch {
            #expect("\(error)".contains("system and architecture: bad command"))
        }
    }
}
