@testable import agtermCore
import Foundation
import Testing

struct AgentHooksSetupShellTests {
    private let begin = "# >>> agterm agent-status >>>"
    private let source = #""$env:USERPROFILE\.config\agterm\agent-status\agterm-shell-integration.ps1""#

    private func block(_ newline: String) -> String {
        [begin, "if (Test-Path \(source)) { . \(source) }", "# <<< agterm agent-status <<<"].joined(separator: newline) + newline
    }

    private func appended(_ existing: Data) -> Data? {
        if case .append(let data) = AgentHooksSetup.powerShellProfile(existing: existing) { return data }
        return nil
    }

    private func utf16(_ text: String) -> Data {
        Data([0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    }

    @Test func bashShimRunsTheAgentStatusAdapter() {
        #expect(AgentHooksSetup.bashShim(folder: "C:/Users/me/.config/agterm/agent-status") == "#!/bin/sh\nexec powershell.exe -NoLogo -NoProfile "
            + #"-NonInteractive -ExecutionPolicy Bypass -File "C:/Users/me/.config/agterm/agent-status/agterm-agent-status.ps1" "$@""# + "\n")
    }

    @Test func installedScriptsIncludeThePowerShellIntegration() {
        #expect(AgentHooksSetup.scripts.contains(AgentHooksSetup.shellIntegrationScript))
    }

    @Test func powerShellBlockIsAppendedOnceInTheProfilesLineEndings() throws {
        #expect(appended(Data()) == Data(block("\r\n").utf8))
        let lf = try #require(appended(Data("Set-Alias g git\n".utf8)))
        #expect(lf == Data(("Set-Alias g git\n\n" + block("\n")).utf8))
        let crlf = try #require(appended(Data("Set-Alias g git\r\n".utf8)))
        #expect(crlf == Data(("Set-Alias g git\r\n\r\n" + block("\r\n")).utf8))
        #expect(AgentHooksSetup.powerShellProfile(existing: crlf) == .present)
        #expect(AgentHooksSetup.powerShellProfile(existing: Data("x\r\n# SIG # Begin signature block\r\n".utf8)) == .signed)
    }

    @Test func powerShellProfileKeepsItsEncoding() throws {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let utf8 = try #require(appended(Data(bom + Array("Import-Module posh-git\r\n".utf8))))
        #expect(utf8 == Data(bom + Array(("Import-Module posh-git\r\n\r\n" + block("\r\n")).utf8)))
        // an ANSI profile's bytes are not UTF-8, and stay as they were
        let ansi = try #require(appended(Data([0x23, 0x20, 0xE9, 0x0D, 0x0A])))
        #expect(ansi == Data([0x23, 0x20, 0xE9, 0x0D, 0x0A]) + Data(("\r\n" + block("\r\n")).utf8))
        let wide = try #require(appended(utf16("Set-Alias g git\r\n")))
        #expect(wide == utf16("Set-Alias g git\r\n\r\n" + block("\r\n")))
        #expect(AgentHooksSetup.powerShellProfile(existing: wide) == .present)
    }

    @Test func installAddsTheIntegrationWhereEachShellRunsIt() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: root) }
        let bundle = root.appendingPathComponent("bundle")
        try fileManager.createDirectory(at: bundle.appendingPathComponent("shell"), withIntermediateDirectories: true)
        for name in AgentHooksSetup.scripts {
            try "# \(name)\n".writeAtomically(to: bundle.appendingPathComponent(name))
        }
        try "# integration\r\n[ -n \"$AGTERM_SESSION_ID\" ] || return 0\r\n"
            .writeAtomically(to: bundle.appendingPathComponent("shell/integration.sh"))
        let home = root.appendingPathComponent("home")
        let documents = root.appendingPathComponent("Documents")
        let windowsPowerShell = documents.appendingPathComponent("WindowsPowerShell/Microsoft.PowerShell_profile.ps1")
        let powerShell7 = documents.appendingPathComponent("PowerShell/Microsoft.PowerShell_profile.ps1")
        try fileManager.createDirectory(at: windowsPowerShell.deletingLastPathComponent(), withIntermediateDirectories: true)
        let install = { (shells: AgentHooksSetup.Shells) in
            AgentHooksSetup.install(home: home, codexHome: nil, source: bundle, version: "1.0", tool: "agtermctl",
                                    claudeVersion: "2.1.101 (Claude Code)", shells: shells)
        }

        let first = install(AgentHooksSetup.Shells(documents: documents, gitBash: true, powerShell7: false))
        #expect(first.installed)
        let target = AgentHooksSetup.folder(home: home)
        let script = try String(contentsOf: target.appendingPathComponent("shell/integration.sh"), encoding: .utf8)
        #expect(script == "# integration\n[ -n \"$AGTERM_SESSION_ID\" ] || return 0\n")
        #expect(fileManager.fileExists(atPath: target.appendingPathComponent(AgentHooksSetup.bashShimScript).path))
        let bashrc = home.appendingPathComponent(".bashrc")
        let folder = target.path.replacingOccurrences(of: "\\", with: "/")
        #expect(try String(contentsOf: bashrc, encoding: .utf8) == AgentHooksInstall.appendShellRC(existing: "", scriptDir: folder).contents)
        #expect(first.lines.contains("Git Bash: shell integration added to \(bashrc.path)."))
        #expect(!fileManager.fileExists(atPath: windowsPowerShell.path) && !fileManager.fileExists(atPath: powerShell7.path))

        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        try Data(bom + Array("Import-Module posh-git\r\n".utf8)).write(to: windowsPowerShell)
        let second = install(AgentHooksSetup.Shells(documents: documents, gitBash: false, powerShell7: true))
        #expect(second.installed && second.lines.contains("Git Bash: shell integration already in \(bashrc.path)."))
        let profile = try Data(contentsOf: windowsPowerShell)
        #expect(profile == Data(bom + Array(("Import-Module posh-git\r\n\r\n" + block("\r\n")).utf8)))
        #expect(try Data(contentsOf: powerShell7) == Data(block("\r\n").utf8))

        let third = install(AgentHooksSetup.Shells(documents: documents, gitBash: false, powerShell7: true))
        #expect(third.installed && third.lines.contains("PowerShell 7: shell integration already in \(powerShell7.path)."))
        #expect(try Data(contentsOf: windowsPowerShell) == profile)
        #expect(try String(contentsOf: bashrc, encoding: .utf8).components(separatedBy: begin).count == 2)
    }

    @Test func onlyAPolicyThatRunsLocalScriptsCreatesAWindowsPowerShellProfile() throws {
        for policy in ["RemoteSigned\r\n", "Unrestricted", "bypass"] { #expect(AgentHooksSetup.runsProfiles(executionPolicy: policy)) }
        for policy in ["Restricted\r\n", "AllSigned", "Undefined", "", nil] { #expect(!AgentHooksSetup.runsProfiles(executionPolicy: policy)) }
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try "# integration\n".writeAtomically(to: root.appendingPathComponent("integration.sh"))
        let documents = root.appendingPathComponent("Documents")
        var complete = true
        let lines = AgentHooksSetup.shellIntegration(home: root.appendingPathComponent("home"), target: root.appendingPathComponent("target"),
                                                     shellSource: root,
                                                     shells: AgentHooksSetup.Shells(documents: documents, gitBash: false, powerShell7: false,
                                                                                    windowsPowerShellRunsProfiles: true),
                                                     complete: &complete)
        let profile = documents.appendingPathComponent("WindowsPowerShell/Microsoft.PowerShell_profile.ps1")
        #expect(complete && lines.contains("Windows PowerShell: shell integration added to \(profile.path)."))
        #expect(try Data(contentsOf: profile) == Data(block("\r\n").utf8))
    }

    @Test func thePolicyProbeLeavesOutTheProcessScopeItWasStartedWith() {
        let probe = AgentHooksSetup.policyProbeEnvironment(["PSExecutionPolicyPreference": "Bypass", "Path": #"C:\Windows"#,
                                                            "psexecutionpolicypreference": "Unrestricted"])
        #expect(probe == ["Path": #"C:\Windows"#])
    }

    @Test func aMissingIntegrationSkipsTheBashrcAndAProfileNeedsItsShell() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let documents = root.appendingPathComponent("Documents")
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        var complete = true
        let lines = AgentHooksSetup.shellIntegration(home: home, target: root.appendingPathComponent("target"), shellSource: root,
                                                     shells: AgentHooksSetup.Shells(documents: documents, gitBash: true, powerShell7: false),
                                                     complete: &complete)
        #expect(!complete && lines.first?.hasPrefix("Git Bash: could not install shell/integration.sh") == true)
        let windowsPowerShell = documents.appendingPathComponent("WindowsPowerShell/Microsoft.PowerShell_profile.ps1").path
        let powerShell7 = documents.appendingPathComponent("PowerShell/Microsoft.PowerShell_profile.ps1").path
        #expect(lines.dropFirst() == ["Windows PowerShell: no profile (\(windowsPowerShell)), left alone.",
                                      "PowerShell 7: no profile (\(powerShell7)), left alone."])
        #expect(!fileManager.fileExists(atPath: home.appendingPathComponent(".bashrc").path))
    }

    // umputun/agterm c9bfaf5e (#627): a shell file the installer cannot read is left as it is, named, and the install is
    // incomplete; the other shells still get the integration
    @Test func anUnreadableBashrcOrProfileIsLeftAsItIs() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let documents = root.appendingPathComponent("Documents")
        let windowsPowerShell = documents.appendingPathComponent("WindowsPowerShell/Microsoft.PowerShell_profile.ps1")
        let powerShell7 = documents.appendingPathComponent("PowerShell/Microsoft.PowerShell_profile.ps1")
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: windowsPowerShell.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# integration\n".writeAtomically(to: root.appendingPathComponent("integration.sh"))
        // not UTF-8, which the bashrc merge reads it as
        let bashrc = home.appendingPathComponent(".bashrc")
        let bashrcBytes = Data([0x61, 0x6C, 0x69, 0x61, 0x73, 0x20, 0xC3, 0x28, 0x0A])
        try bashrcBytes.write(to: bashrc)
        // UTF-16LE by its BOM, with a lone high surrogate that does not decode
        let profileBytes = Data([0xFF, 0xFE, 0x23, 0x00, 0x00, 0xD8, 0x0D, 0x00, 0x0A, 0x00])
        try profileBytes.write(to: windowsPowerShell)
        var complete = true
        let lines = AgentHooksSetup.shellIntegration(home: home, target: root.appendingPathComponent("target"), shellSource: root,
                                                     shells: AgentHooksSetup.Shells(documents: documents, gitBash: true, powerShell7: true),
                                                     complete: &complete)
        #expect(!complete)
        #expect(lines.contains("Git Bash: \(bashrc.path) is unreadable, left alone."))
        #expect(lines.contains("Windows PowerShell: \(windowsPowerShell.path) is unreadable, left alone."))
        #expect(try Data(contentsOf: bashrc) == bashrcBytes)
        #expect(try Data(contentsOf: windowsPowerShell) == profileBytes)
        #expect(try Data(contentsOf: powerShell7) == Data(block("\r\n").utf8))
    }
}
