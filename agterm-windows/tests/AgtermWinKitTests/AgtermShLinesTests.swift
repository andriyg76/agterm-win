import Foundation
import Testing
import agtermCore

/// agterm-sh (Go, `agterm-sh/`) is tested against the lines its testdata pins; these producers must still send them.
struct AgtermShLinesTests {
    private struct Pinned: Decodable {
        struct Program: Decodable { let arguments: [String] }
        let name: String
        let line: String
        let program: Program?
    }

    private static let pane = UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")!

    private func produced(_ remotes: RemoteCommands) throws -> [String: String] {
        func last(_ argv: [String]) throws -> String { try #require(argv.last) }
        let endpoint = ControlZmxEndpoint(executable: #"C:\Program Files\agterm\zmx\zmx.exe"#, socketDirectory: #"C:\Users\a\zmx"#)
        let pane = Self.pane.uuidString
        let lead = ["session", "lead"] + RemoteSession.optionArgument("--pane-id", pane) + RemoteSession.optionArgument("--target", "S1")
        let presence = ["question", "presence", "--pane-id", pane, "--viewer", "iphone 1", "--close"]
        let key = "ecdsa-sha2-nistp256 AAAA"
        return [
            "tree": try last(RemoteSession.treeCommand(host: "h", remotes: remotes)),
            "present": try last(RemoteSession.presentCommand(host: "h", session: "S1", remotes: remotes)),
            "catalog": try last(RemoteSession.catalogCommand(host: "h", remotes: remotes)),
            "run-job": try last(RemoteSession.runJobCommand(host: "h", job: "J1", token: "T1", remotes: remotes)),
            "page-serve": try last(RemoteSession.pageServeCommand(host: "h", token: "P1", remotes: remotes)),
            "paste-receive": try last(RemoteSession.pasteReceiveCommand(host: "h", remotes: remotes)),
            "phone-push": try last(RemoteSession.phonePushCommand(host: "h", key: key, clear: true)),
            "phone-upgrade": try last(RemoteSession.phoneUpgradeCommand(host: "h", key: key)),
            "control-version": try last(RemoteSession.controlCommand(host: "h", arguments: ["version"], remotes: remotes)),
            "control-rename": try last(RemoteSession.controlCommand(host: "h", arguments: ["session", "rename"], operands: [#"it's C:\work"#],
                                                                    remotes: remotes)),
            "control-lead": try last(RemoteSession.controlCommand(host: "h", arguments: lead, remotes: remotes)),
            "control-presence": try last(RemoteSession.controlCommand(host: "h", arguments: presence, remotes: remotes)),
            "attach": try last(RemoteSession.attachCommand(host: "h", endpoint: endpoint, daemon: ZmxSupport.daemonName(for: Self.pane),
                                                           remotes: remotes)),
            "attach-scratch": try last(RemoteSession.attachCommand(host: "h", endpoint: endpoint,
                                                                   daemon: ZmxSupport.scratchDaemonName(for: Self.pane), remotes: remotes)),
            "attach-lead": try last(RemoteSession.attachCommand(host: "h", endpoint: endpoint, daemon: ZmxSupport.daemonName(for: Self.pane),
                                                                lead: ZmxLeadAttachment(nonce: "n1", claim: true), remotes: remotes)),
            "probe": try last(RemoteSession.probeCommand(host: "h", remotes: remotes)),
            "platform": try last(RemoteHostProbe.platformCommand(TerminfoInstall.Connection(destination: "h"), remotes: remotes)),
        ]
    }

    @Test func everyProducerSendsTheLineAgtermShPins() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("agterm-sh").appendingPathComponent("testdata").appendingPathComponent("lines.json")
        let pinned = try JSONDecoder().decode([Pinned].self, from: Data(contentsOf: url))
        let lines = Dictionary(uniqueKeysWithValues: pinned.map { ($0.name, $0.line) })
        for (form, remotes) in [("ssh", RemoteCommands()), ("cmd", RemoteCommands(takesDestinations: true))] {
            for (name, line) in try produced(remotes) {
                #expect(lines["\(name)/\(form)"] == line, "\(name)/\(form)")
            }
        }
        // agterm-sh maps a portable daemon name to agterm-win's opaque one on its own
        for (name, portable) in ["attach/ssh": ZmxSupport.daemonName(for: Self.pane), "attach-scratch/ssh": ZmxSupport.scratchDaemonName(for: Self.pane)] {
            let local = pinned.first { $0.name == name }?.program?.arguments.dropFirst().first
            #expect(local == ZmxSupport.hostDaemonName(portable, opaque: true), "\(name)")
        }
    }
}
