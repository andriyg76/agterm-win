import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct ServerProbeTests {
    private let docker = RemoteCommands.parse("box = docker exec -i box\n").commands
    private let linux = RemoteHostProbe.Platform(shell: .posix, system: "Linux", architecture: "x86_64")
    private let windows = RemoteHostProbe.Platform(shell: .cmd, system: "Windows_NT", architecture: "ARM64")

    @Test func theReportNamesThePlatformAndWhatTheServerOffers() {
        #expect(ServerProbe.report(host: "box", platform: linux, state: nil, json: false)
            == "shell: posix\nsystem: Linux\narchitecture: x86_64\nagterm-server: linux-x86_64")
        #expect(ServerProbe.report(host: "win", platform: windows, state: nil, json: false)
            .hasSuffix("agterm-server: windows-aarch64"))
    }

    @Test func theJSONReportCarriesTheVerdict() throws {
        let object = try #require(JSONSerialization.jsonObject(
            with: Data(ServerProbe.report(host: "win", platform: windows, state: nil, json: true).utf8)) as? [String: Any])
        #expect(object["shell"] as? String == "cmd" && object["architecture"] as? String == "ARM64")
        let server = try #require(object["server"] as? [String: Any])
        #expect(server["available"] as? Bool == true && server["asset"] as? String == "windows-aarch64")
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

    @Test func aMacIsRefusedWithItsReasonBeforeAnythingElse() {
        let connection = TerminfoInstall.Connection(destination: "box")
        do {
            _ = try ServerProbe.target(connection) { argv in
                (true, Data((argv.last == RemoteHostProbe.shellLine ? "agterm-probe %OS%\n" : "Darwin arm64\n").utf8))
            }
            Issue.record("a Mac took a release")
        } catch {
            #expect("\(error)".contains("Live sessions"))
        }
    }

    @Test func aWindowsHostTakesTheZipAndKeepsItsShell() throws {
        let found = try ServerProbe.target(.init(destination: "win")) { argv in
            (true, Data((argv.last == RemoteHostProbe.shellLine ? "agterm-probe 'Windows_NT'\r\n" : "Windows_NT AMD64 %PROCESSOR_ARCHITEW6432%\r\n").utf8))
        }
        #expect(found.target == .windows(architecture: "x86_64") && found.shell == .cmd)
    }

    @Test func anUnknownShellNamesWhatItPrinted() {
        do {
            _ = try ServerProbe.platform(.init(destination: "box")) { _ in (false, Data("bad command\n".utf8)) }
            Issue.record("an unknown shell was accepted")
        } catch {
            #expect("\(error)".contains("agterm speaks sh and cmd: bad command"))
        }
    }
}
