import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct ServerStarterTests {
    private final class Host: @unchecked Sendable {
        var facts: [String]
        var ran: [[String]] = []
        var said: [String] = []
        var refused: [String] = []
        var clock = Date(timeIntervalSince1970: 0)

        init(facts: [String]) { self.facts = facts }

        func starter() -> ServerStarter {
            ServerStarter(
                capture: { argv in
                    let line = argv.last ?? ""
                    if line == RemoteHostProbe.shellLine { return (true, Data("agterm-probe %OS%\n".utf8)) }
                    if line == "uname -sm" { return (true, Data("Linux x86_64\n".utf8)) }
                    let next = self.facts.count > 1 ? self.facts.removeFirst() : self.facts[0]
                    return (true, Data(next.utf8))
                },
                run: { argv in
                    self.ran.append(argv)
                    return 0
                },
                say: { self.said.append($0) },
                refuse: { self.refused.append($0) },
                sleep: { self.clock.addTimeInterval($0) },
                now: { self.clock })
        }
    }

    private static func facts(terminal: String = "", server: String = "", reply: String = "") -> String {
        "agterm-probe-terminal\n\(terminal)\nagterm-probe-server\n\(server)\nagterm-probe-reply\n\(reply)\n"
            + "agterm-probe-server-reply\nagterm-probe-end\n"
    }

    private let connection = TerminfoInstall.Connection(destination: "box")
    private let terminalReply = #"{"ok":true,"result":{"app":{"version":"0.45.6"},"macCatalog":{"server":"0.45.6","protocol":1,"catalog":1}}}"#

    @Test func anInstalledStoppedServerIsStarted() throws {
        let host = Host(facts: [Self.facts(server: "0.45.6-agw")])
        #expect(try host.starter().start(connection, shipped: "0.45.6-agw", options: .init()) == 0)
        #expect(host.ran == [try ServerInstall.startCommand(connection, target: .linux(architecture: "x86_64"), shell: .posix)])
    }

    @Test func aRunningTerminalNeedsNothing() throws {
        let host = Host(facts: [Self.facts(terminal: "/usr/bin/agterm-linux", reply: terminalReply)])
        #expect(try host.starter().start(connection, shipped: nil, options: .init()) == 0)
        #expect(host.ran.isEmpty && host.said == ["box already runs its terminal (agterm 0.45.6)"])
    }

    @Test func anInstalledTerminalNeedsAFlag() throws {
        let host = Host(facts: [Self.facts(terminal: "/usr/bin/agterm-linux", server: "0.45.6-agw")])
        #expect(try host.starter().start(connection, shipped: nil, options: .init()) == ServerInstall.refusedExitCode)
        #expect(host.refused.first?.contains("--start-server") == true && host.ran.isEmpty)
        #expect(try host.starter().start(connection, shipped: nil, options: .init(startServer: true)) == 0)
        #expect(host.ran.count == 1)
    }

    @Test func waitingForTheTerminalPollsUntilItAnswersOrTimesOut() throws {
        let stopped = Self.facts(terminal: "/usr/bin/agterm-linux")
        let host = Host(facts: [stopped, stopped, stopped, Self.facts(terminal: "/usr/bin/agterm-linux", reply: terminalReply)])
        #expect(try host.starter().start(connection, shipped: nil, options: .init(waitTerminal: 10)) == 0)
        #expect(host.clock == Date(timeIntervalSince1970: 2) && host.ran.isEmpty)
        let never = Host(facts: [stopped])
        #expect(throws: SocketClientError.self) { try never.starter().start(connection, shipped: nil, options: .init(waitTerminal: 3)) }
    }

    @Test func nothingInstalledPointsAtTheInstall() {
        let host = Host(facts: [Self.facts()])
        #expect(throws: SocketClientError.self) { try host.starter().start(connection, shipped: nil, options: .init()) }
    }
}
