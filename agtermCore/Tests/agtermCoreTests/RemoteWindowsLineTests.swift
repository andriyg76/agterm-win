import Foundation
import Testing
@testable import agtermCore

struct RemoteWindowsLineTests {
    private let server = RemoteWindowsHosts.Reach(shell: .cmd, target: .server)

    private func hosts(_ reach: RemoteWindowsHosts.Reach?, for host: String = "winbox") -> RemoteWindowsHosts {
        let hosts = RemoteWindowsHosts()
        hosts.set(reach, for: host)
        return hosts
    }

    private func words(_ line: String) throws -> [String] {
        let encoded = try #require(line.components(separatedBy: " ").last)
        return try #require(RemoteWindowsLine.expanded([RemoteWindowsLine.argvFlag, encoded]))
    }

    @Test func aServerLineNamesTheServersSocketAndCarriesNoQuote() throws {
        let line = RemoteWindowsLine.line(.server, words: ["session", "rename", #"50% "done" & more"#])
        #expect(line.hasPrefix(#"set AGTERM_STATE_DIR=%USERPROFILE%\.local\state\agterm-server&& %USERPROFILE%\.local\bin\agtermctl.exe --argv-base64 "#))
        #expect(!line.contains("\"") && !line.contains("'") && line.filter { $0 == "%" }.count == 4)
        #expect(try words(line) == ["session", "rename", #"50% "done" & more"#])
        #expect(RemoteWindowsLine.line(.terminal, words: ["tree"]).hasPrefix("agtermctl.exe --argv-base64 "))
    }

    @Test func agtermctlKeepsArgumentsItDoesNotExpand() {
        #expect(RemoteWindowsLine.expanded(["tree", "--json"]) == ["tree", "--json"])
        #expect(RemoteWindowsLine.expanded([RemoteWindowsLine.argvFlag]) == [RemoteWindowsLine.argvFlag])
        #expect(RemoteWindowsLine.expanded([RemoteWindowsLine.argvFlag, "not base64!"]) == nil)
    }

    @Test func aWindowsHostGetsCmdLinesAndAPosixOneKeepsItsOwn() throws {
        let tree = try RemoteSession.treeCommand(host: "winbox", remotes: .init(), windows: hosts(server))
        #expect(tree.prefix(2) == ["ssh", "-T"] && tree[tree.count - 2] == "winbox")
        #expect(try words(tree.last ?? "") == ["zmx", "tree", "--json"])
        let powershell = try RemoteSession.catalogCommand(host: "winbox", remotes: .init(),
                                                          windows: hosts(.init(shell: .powershell, target: .server)))
        #expect(powershell.last?.hasPrefix("cmd /d /c 'set AGTERM_STATE_DIR=") == true && powershell.last?.hasSuffix("'") == true)
        #expect(try RemoteSession.treeCommand(host: "other", remotes: .init(), windows: hosts(server)).last?.contains("/bin/sh") == true)
        let control = try RemoteSession.controlCommand(host: "winbox", arguments: ["session", "rename", "a b"], operands: ["-x"],
                                                       remotes: .init(), windows: hosts(server))
        #expect(try words(control.last ?? "") == ["session", "rename", "a b", "--json", "--", "-x"])
        #expect(try RemoteSession.probeCommand(host: "winbox", remotes: .init(), windows: hosts(server)).last == "exit 0")
    }

    @Test func aDefinedWindowsRemoteRunsTheLineInCmd() throws {
        let remotes = RemoteCommands.parse("self = cmd /d /c").commands
        let tree = try RemoteSession.treeCommand(host: "self", remotes: remotes, windows: hosts(server, for: "self"))
        #expect(tree.prefix(7) == ["cmd", "/d", "/c", "cmd", "/d", "/c", tree[6]])
        #expect(tree.count == 7)
    }

    @Test func theAttachRunsZmxThroughRemoteExecWithThePortableName() throws {
        let daemon = ZmxSupport.daemonName(for: UUID())
        let endpoint = ControlZmxEndpoint(executable: #"C:\Users\me\.local\lib\agterm-server\zmx.exe"#,
                                          socketDirectory: #"C:\Users\me\.local\state\agterm-win\zmx"#)
        let argv = try RemoteSession.attachCommand(host: "winbox", endpoint: endpoint, daemon: daemon, remotes: .init(),
                                                   windows: hosts(server))
        #expect(argv.prefix(2) == ["ssh", "-tt"] && argv.contains("LogLevel=ERROR"))
        #expect(try words(argv.last ?? "") == ["remote-exec", "--set", "ZMX_SESSION=", "--set", "ZMX_SESSION_PREFIX=",
                                               "--set", "ZMX_NO_DETACH_KEY=1", "--set", "ZMX_DIR=" + endpoint.socketDirectory,
                                               "--", endpoint.executable, "attach", daemon] + RemoteWindowsLine.goneGuard)
    }

    @Test func remoteExecMapsOnlyAnAttachedPortableName() {
        let identity = UUID()
        let daemon = ZmxSupport.daemonName(for: identity)
        #expect(RemoteWindowsLine.localAttach(["zmx", "attach", daemon, "cmd"]) == ["zmx", "attach", ZmxSupport.localDaemonName(for: identity), "cmd"])
        #expect(RemoteWindowsLine.localAttach(["zmx", "list", daemon]) == ["zmx", "list", daemon])
        #expect(RemoteWindowsLine.localAttach(["zmx", "attach", "other"]) == ["zmx", "attach", "other"])
        let scratch = ZmxSupport.scratchDaemonName(for: identity)
        #expect(RemoteWindowsLine.localAttach(["zmx", "attach", scratch]) == ["zmx", "attach", ZmxSupport.hostDaemonName(scratch)])
        #expect(ZmxSupport.hostDaemonName(scratch, opaque: true) != scratch)
    }
}
