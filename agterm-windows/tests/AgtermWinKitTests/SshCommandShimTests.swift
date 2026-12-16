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
        let scratch = ZmxSupport.scratchDaemonName(for: pane)
        let scratchLine = try remote(RemoteSession.attachCommand(host: "h", endpoint: endpoint, daemon: scratch))
        guard case let .program(_, arguments, _) = SshCommandShim.plan(scratchLine) else {
            Issue.record("not an attach: \(scratchLine)")
            return
        }
        #expect(arguments.prefix(2) == ["attach", ZmxSupport.hostDaemonName(scratch)] && ZmxSupport.hostDaemonName(scratch) != scratch)
    }

    @Test func thePhoneLinesRunTheSiblingAgtermctl() throws {
        let pane = UUID().uuidString
        #expect(SshCommandShim.plan(try remote(RemoteSession.phonePushCommand(host: "h", key: "ecdsa-sha2-nistp256 AAAA", clear: true)))
            == .agtermctl(["phone", "push", "--key", "ecdsa-sha2-nistp256 AAAA", "--clear"]))
        // the phone's key upgrade before a localhost page forward (umputun/agterm#1215, #626)
        #expect(SshCommandShim.plan(try remote(RemoteSession.phoneUpgradeCommand(host: "h", key: "ecdsa-sha2-nistp256 AAAA")))
            == .agtermctl(["phone", "upgrade", "--key", "ecdsa-sha2-nistp256 AAAA"]))
        #expect(SshCommandShim.plan(try remote(RemoteSession.catalogCommand(host: "h"))) == .agtermctl(["catalog", "subscribe"]))
        let lead = ["session", "lead"] + RemoteSession.optionArgument("--pane-id", pane) + RemoteSession.optionArgument("--target", "S1")
        #expect(SshCommandShim.plan(try remote(RemoteSession.controlCommand(host: "h", arguments: lead))) == .agtermctl(lead + ["--json"]))
        let presence = ["question", "presence", "--pane-id", pane, "--viewer", "iphone 1", "--close"]
        #expect(SshCommandShim.plan(try remote(RemoteSession.controlCommand(host: "h", arguments: presence))) == .agtermctl(presence + ["--json"]))
    }

    @Test func aLeadAttachKeepsItsVariables() throws {
        let pane = UUID()
        let endpoint = ControlZmxEndpoint(executable: #"C:\agterm\zmx.exe"#, socketDirectory: #"C:\Users\a\zmx"#)
        let lead = ZmxLeadAttachment(nonce: "n1", claim: true)
        let line = try remote(RemoteSession.attachCommand(host: "h", endpoint: endpoint, daemon: ZmxSupport.daemonName(for: pane), lead: lead))
        guard case let .program(executable, arguments, assignments) = SshCommandShim.plan(line) else {
            Issue.record("not an attach: \(line)")
            return
        }
        #expect(executable == endpoint.executable)
        #expect(arguments.prefix(2) == ["attach", ZmxSupport.localDaemonName(for: pane)])
        #expect(assignments.suffix(2) == ["ZMX_MANAGED=n1", "ZMX_MANAGED_CLAIM=1"])
    }

    @Test func theProbeExitsZero() throws {
        #expect(SshCommandShim.plan(try remote(RemoteSession.probeCommand(host: "h"))) == .exit(0))
        #expect(SshCommandShim.plan("/bin/sh -c true") == .exit(0))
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
