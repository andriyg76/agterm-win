import Foundation
import Testing
@testable import agtermCore

struct RemoteSessionWindowsTests {
    private let windows = RemoteCommands().withHostKinds(Remotes(entries: [
        RemoteEntry(destination: "winbox", label: "winbox", line: 1, kind: .windows),
    ]))
    private let daemon = ZmxSupport.daemonName(for: UUID())
    private let endpoint = ControlZmxEndpoint(executable: #"C:\Program Files\agterm\zmx.exe"#,
                                              socketDirectory: #"C:\Users\me\AppData\Local\agterm\zmx"#)

    @Test func aHostRemotesConfDoesNotTagIsUnix() {
        #expect(windows.kind(for: "winbox") == .windows)
        #expect(windows.kind(for: "other") == .unix)
    }

    @Test func aRemotePropertiesNameIsUnixWhateverRemotesConfSays() {
        let both = RemoteCommands(entries: [RemoteCommands.Entry(name: "winbox", argv: ["wsl.exe", "-e"], line: 1)])
            .withHostKinds(Remotes(entries: [RemoteEntry(destination: "winbox", label: "winbox", line: 1, kind: .windows)]))
        #expect(both.kind(for: "winbox") == .unix)
    }

    @Test func treeRunsTheCliAsACmdLine() throws {
        let argv = try RemoteSession.treeCommand(host: "winbox", remotes: windows)
        #expect(argv == ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "winbox", "agtermctl zmx tree --json"])
    }

    @Test func everyCliCommandIsACmdLineWithNoPosixShell() throws {
        let lines = try [
            RemoteSession.presentCommand(host: "winbox", session: "s1", remotes: windows),
            RemoteSession.catalogCommand(host: "winbox", remotes: windows),
            RemoteSession.runJobCommand(host: "winbox", job: "j1", token: "t1", remotes: windows),
            RemoteSession.pageServeCommand(host: "winbox", token: "t1", remotes: windows),
            RemoteSession.pasteReceiveCommand(host: "winbox", remotes: windows),
        ].map { try #require($0.last) }
        #expect(lines == [
            "agtermctl zmx present s1",
            "agtermctl catalog subscribe",
            "agtermctl session overlay run-job j1 --token t1",
            "agtermctl session overlay page-serve t1",
            "agtermctl paste receive",
        ])
    }

    @Test func controlQuotesAWordCmdWouldSplit() throws {
        let line = try #require(try RemoteSession.controlCommand(host: "winbox", arguments: ["session", "rename"],
                                                                 operands: ["a & b"], remotes: windows).last)
        #expect(line == #"agtermctl session rename --json -- "a & b""#)
    }

    @Test(arguments: [#"say "hi""#, "100%", "a\u{1B}b"])
    func controlRefusesAWordCmdWouldExpand(_ operand: String) {
        #expect(throws: RemoteSession.InvocationError.notCmdSafe) {
            try RemoteSession.controlCommand(host: "winbox", arguments: ["session", "rename"], operands: [operand], remotes: windows)
        }
    }

    @Test func attachSetsTheZmxVariablesAndGuardsWithCmd() throws {
        let argv = try RemoteSession.attachCommand(host: "winbox", endpoint: endpoint, daemon: daemon, remotes: windows)
        #expect(argv.prefix(9) == ["ssh", "-tt", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                                   "-o", "LogLevel=ERROR", "winbox"])
        #expect(argv.last == #"set "ZMX_SESSION="& set "ZMX_SESSION_PREFIX="& set "ZMX_NO_DETACH_KEY=1"& "#
            + #"set "ZMX_DIR=C:\Users\me\AppData\Local\agterm\zmx"& "#
            + #""C:\Program Files\agterm\zmx.exe" attach \#(daemon) cmd.exe /d /c "echo agterm: remote session is gone& exit /b 1""#)
    }

    @Test func attachSetsTheLeadVariables() throws {
        let lead = ZmxLeadAttachment(nonce: "abc123", claim: true)
        let line = try #require(try RemoteSession.attachCommand(host: "winbox", endpoint: endpoint, daemon: daemon, lead: lead,
                                                                remotes: windows).last)
        #expect(line.contains(#"set "ZMX_MANAGED=abc123"& set "ZMX_MANAGED_CLAIM=1"& "C:\"#))
    }

    @Test func attachRefusesAnEndpointCmdWouldExpand() {
        let bad = ControlZmxEndpoint(executable: #"C:\%TEMP%\zmx.exe"#, socketDirectory: #"C:\z"#)
        #expect(throws: RemoteSession.InvocationError.notCmdSafe) {
            try RemoteSession.attachCommand(host: "winbox", endpoint: bad, daemon: daemon, remotes: windows)
        }
    }

    @Test func aQuotedWordKeepsItsTrailingBackslashOutOfTheClosingQuote() throws {
        #expect(try RemoteSession.cmdLine([#"C:\a b\"#]) == #""C:\a b\\""#)
    }

    @Test func theProbeAsksCmdToAnswer() throws {
        #expect(try RemoteSession.probeCommand(host: "winbox", remotes: windows).last == "exit 0")
    }

    @Test func aServerInstallOnAWindowsHostIsRefused() {
        #expect(throws: ServerInstall.Failure.windowsHost("winbox")) {
            try ServerInstall.probeCommand(TerminfoInstall.Connection(destination: "winbox"), remotes: windows)
        }
    }
}
