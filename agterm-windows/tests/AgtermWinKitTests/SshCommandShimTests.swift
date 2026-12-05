import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct SshCommandShimTests {
    /// remote is the line ssh hands the far side, the last word of a `RemoteSession` invocation.
    private func remote(_ argv: [String]) throws -> String { try #require(argv.last) }

    @Test func treeAndPresentRunTheSiblingAgtermctl() throws {
        #expect(SshCommandShim.plan(try remote(RemoteSession.treeCommand(host: "h"))) == .agtermctl(["zmx", "tree", "--json"]))
        #expect(SshCommandShim.plan(try remote(RemoteSession.presentCommand(host: "h", session: "S1"))) == .agtermctl(["zmx", "present", "S1"]))
    }

    @Test func controlArgumentsSurviveTheAccountShellQuoting() throws {
        let line = try remote(RemoteSession.controlCommand(host: "h", arguments: ["session", "rename"], operands: [#"it's C:\work"#]))
        #expect(SshCommandShim.plan(line) == .agtermctl(["session", "rename", "--json", "--", #"it's C:\work"#]))
    }

    @Test func anAttachRunsZmxWinWithTheLocalNameAndACmdGuard() throws {
        let pane = UUID()
        let endpoint = ControlZmxEndpoint(executable: #"C:\Program Files\agterm\zmx\zmx.exe"#, socketDirectory: #"C:\Users\a\zmx"#)
        let line = try remote(RemoteSession.attachCommand(host: "h", endpoint: endpoint, daemon: ZmxSupport.daemonName(for: pane)))
        #expect(SshCommandShim.plan(line) == .program(
            executable: endpoint.executable,
            arguments: ["attach", ZmxSupport.localDaemonName(for: pane), "cmd.exe", "/d", "/c", "echo agterm: remote session is gone& exit /b 1"],
            assignments: ["ZMX_SESSION=", "ZMX_SESSION_PREFIX=", "ZMX_NO_DETACH_KEY=1", #"ZMX_DIR=C:\Users\a\zmx"#]))
    }

    @Test func theProbeExitsZero() throws {
        #expect(SshCommandShim.plan(try remote(RemoteSession.probeCommand(host: "h"))) == .exit(0))
    }

    @Test func otherLinesGoToCmdUnchanged() {
        for line in [#"dir C:\"#, "", "'unterminated", "/bin/sh -c 'agtermctl version; del x'", "/usr/bin/env A=1 zmx.exe list"] {
            #expect(SshCommandShim.plan(line) == .passthrough, "\(line)")
        }
    }

    @Test func wordsFollowPosixQuoting() {
        #expect(SshCommandShim.words(#"a 'b c' "d \"e\" \$f \g" h\ i"#) == ["a", "b c", #"d "e" $f \g"#, "h i"])
        #expect(SshCommandShim.words("''") == [""])
        #expect(SshCommandShim.words("a&&b ; c|d '&'&") == ["a", "&&", "b", ";", "c", "|", "d", "&", "&"])
        #expect(SshCommandShim.words(#""open"#) == nil)
    }

    @Test func commandLineQuotesOnlyWhatNeedsIt() {
        #expect(SshCommandShim.commandLine([#"C:\Program Files\zmx.exe"#, "attach", "", #"say "hi""#])
            == #""C:\Program Files\zmx.exe" attach "" "say \"hi\"""#)
    }
}
