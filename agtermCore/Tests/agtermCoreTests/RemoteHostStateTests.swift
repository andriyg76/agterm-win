import Foundation
import Testing
@testable import agtermCore

struct RemoteHostStateTests {
    private let linux = ServerInstall.Target.linux(architecture: "x86_64")
    private let windows = ServerInstall.Target.windows(architecture: "x86_64")
    private let serverReply = #"{"ok":true,"result":{"versions":{"server":"0.45.6-agw","protocol":1,"catalog":1}}}"#
    private let terminalReply = #"{"ok":true,"result":{"app":{"version":"0.45.6"},"macCatalog":{"server":"0.45.6","protocol":1,"catalog":1}}}"#
    private let oldReply = #"{"ok":true,"result":{"app":{"version":"0.40.0"}}}"#

    private func output(terminal: String = "", server: String = "", reply: String = "", serverReply: String = "") -> Data {
        Data("""
        Welcome\r
        agterm-probe-terminal\r
        \(terminal)
        agterm-probe-server
        \(server)
        agterm-probe-reply
        \(reply)
        agterm-probe-server-reply
        \(serverReply)
        agterm-probe-end
        """.utf8)
    }

    private func facts(_ data: Data, target: ServerInstall.Target? = nil, defined: Bool = false) -> RemoteHostState.Facts {
        RemoteHostState.facts(output: data, target: target ?? linux, definedRemote: defined)
    }

    @Test func theFactsNameWhatRunsAndWhatIsInstalled() {
        #expect(facts(output()) == .init(running: .nothing, installedServer: nil, terminalInstalled: false))
        #expect(facts(output(terminal: "/usr/bin/agterm-linux", server: "0.45.5-agw", serverReply: serverReply))
            == .init(running: .server(version: "0.45.6-agw"), installedServer: "0.45.5-agw", terminalInstalled: true))
        #expect(facts(output(reply: terminalReply, serverReply: serverReply)).running == .terminal(version: "0.45.6"))
        #expect(facts(output(reply: oldReply)).running == .cannotServe(version: "0.40.0"))
        #expect(facts(output(reply: oldReply, serverReply: serverReply)).running == .server(version: "0.45.6-agw"))
        #expect(facts(output(server: "'agterm-server-win.exe' is not recognized")).installedServer == nil)
    }

    @Test func onlyAWholeAnswerCounts() {
        #expect(RemoteHostState.answered(output()))
        #expect(!RemoteHostState.answered(Data()))
        #expect(!RemoteHostState.answered(Data("agterm-probe-terminal\r\nagterm-probe-server\r\n".utf8)))
    }

    @Test func aServerWindowReadsOnlyTheServer() {
        let data = output(reply: terminalReply, serverReply: serverReply)
        #expect(RemoteHostState.facts(output: data, target: windows, definedRemote: true, serverOnly: true).running == .server(version: "0.45.6-agw"))
        #expect(RemoteHostState.facts(output: output(reply: terminalReply), target: windows, definedRemote: true, serverOnly: true).running == .nothing)
    }

    @Test func aWindowsContainerOffersNoTerminalStart() {
        let data = output(terminal: #"C:\Program Files\agterm\agterm-win.exe"#)
        #expect(facts(data, target: windows).terminalInstalled)
        #expect(!facts(data, target: windows, defined: true).terminalInstalled)
        #expect(facts(data, defined: true).terminalInstalled)
    }

    private func action(_ facts: RemoteHostState.Facts, target: ServerInstall.Target? = nil, shipped: String? = "0.45.6-agw",
                        policy: ServerUpdatePolicy = .ask) -> RemoteHostState.Action {
        RemoteHostState.action(facts, host: "box", target: target ?? linux, shipped: shipped, policy: policy)
    }

    @Test func theActionFollowsTheTable() {
        #expect(action(.init(running: .terminal(version: "0.45.6"), installedServer: nil, terminalInstalled: true)) == .attach)
        #expect(action(.init(running: .server(version: "0.45.6-agw"), installedServer: "0.45.6-agw", terminalInstalled: false)) == .attach)
        if case .refuse(let reason) = action(.init(running: .cannotServe(version: "0.40.0"), installedServer: nil, terminalInstalled: false)) {
            #expect(reason.contains("box runs agterm 0.40.0"))
        } else {
            Issue.record("an agterm that cannot serve is refused")
        }
        #expect(action(.init(running: .nothing, installedServer: nil, terminalInstalled: false))
            == .install(reason: "agterm-server is not installed on box"))
        #expect(action(.init(running: .nothing, installedServer: "0.45.6-agw", terminalInstalled: false)) == .startServer)
        #expect(action(.init(running: .nothing, installedServer: nil, terminalInstalled: true)) == .startServerOrWait)
        #expect(action(.init(running: .nothing, installedServer: "0.45.6-agw", terminalInstalled: true), target: windows) == .startTerminal)
    }

    @Test func anotherServerVersionFollowsThePolicy() {
        let running = RemoteHostState.Facts(running: .server(version: "0.45.5-agw"), installedServer: "0.45.5-agw", terminalInstalled: false)
        let stopped = RemoteHostState.Facts(running: .nothing, installedServer: "0.45.5-agw", terminalInstalled: false)
        #expect(action(running, policy: .replace) == .install(reason: "agterm-server 0.45.5-agw is installed; updating to 0.45.6-agw"))
        #expect(action(running, policy: .older) == .install(reason: "agterm-server 0.45.5-agw is installed; updating to 0.45.6-agw"))
        let newer = RemoteHostState.Facts(running: .server(version: "0.45.7-agw"), installedServer: "0.45.7-agw", terminalInstalled: false)
        #expect(action(newer, policy: .older) == .attach)
        #expect(action(.init(running: .nothing, installedServer: "0.45.7-agw", terminalInstalled: false), policy: .older) == .startServer)
        guard case .askVersion(let installed, let shipped, _, let isRunning) = action(stopped) else {
            Issue.record("the default policy asks")
            return
        }
        #expect(installed == "0.45.5-agw" && shipped == "0.45.6-agw" && !isRunning)
        #expect(action(running, shipped: nil) == .attach)
    }

    @Test func theFactsCommandRunsInTheProbedShell() throws {
        let connection = TerminfoInstall.Connection(destination: "me@box")
        let prefix = try TerminfoInstall.sshCommand(connection, ssh: "ssh")
        #expect(try RemoteHostState.factsCommand(connection, target: linux, shell: .posix, remotes: .init())
            == prefix + ["sh -c '\(RemoteHostState.posixScript)'"])
        #expect(!RemoteHostState.posixScript.contains("'"))
        let line = RemoteHostState.windowsLine
        #expect(!line.contains("\"") && !line.contains("'"))
        #expect(try RemoteHostState.factsCommand(connection, target: windows, shell: .powershell, remotes: .init())
            == prefix + ["cmd /d /c '\(line)'"])
    }

    #if !os(Windows)
    @Test func thePosixScriptPrintsEveryMarkerOnAnEmptyHost() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", RemoteHostState.posixScript]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(facts(data) == .init(running: .nothing, installedServer: nil, terminalInstalled: false))
        #expect(String(decoding: data, as: UTF8.self).hasSuffix("agterm-probe-end\n"))
    }
    #endif
}
