import Foundation
import Testing
@testable import agtermCore
@testable import AgtermServerKit

struct ServerHookInstallTests {
    private let toolPath = "/home/u/.local/lib/agterm-server/agtermctl"

    private struct Fixture {
        let root: URL
        var home: URL { root.appendingPathComponent("home") }
        var resources: URL { root.appendingPathComponent("resources") }
        var bin: URL { root.appendingPathComponent("bin") }

        func directory(_ relative: String) throws {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(relative), withIntermediateDirectories: true)
        }

        func tool(_ name: String, printing output: String) throws {
            let path = bin.appendingPathComponent(name)
            try writeExecutable(path.path, "#!/bin/sh\necho '\(output)'\n")
        }

        func read(_ relative: String) throws -> String {
            try String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8)
        }
    }

    private func makeFixture() throws -> Fixture {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = Fixture(root: FileManager.default.temporaryDirectory.appendingPathComponent("server-hooks-\(UUID().uuidString)"))
        let fm = FileManager.default
        for directory in [fixture.home, fixture.bin, fixture.resources.appendingPathComponent("skill")] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try DirectoryCopy.copy(repository.appendingPathComponent("agterm/Resources/agent-status"),
                               to: fixture.resources.appendingPathComponent("agent-status"))
        try DirectoryCopy.copy(repository.appendingPathComponent("plugins/agterm/skills/agterm"),
                               to: fixture.resources.appendingPathComponent("skill/agterm"))
        return fixture
    }

    private func install(_ fixture: Fixture, environment: [String: String] = [:],
                         openCode: AgentHooksInstall.OpenCode.Version? = nil) throws -> ServerHookInstall.Report {
        try ServerHookInstall(resourcesDirectory: fixture.resources.path, home: fixture.home, toolPath: toolPath,
                              environment: environment.merging(["PATH": fixture.bin.path]) { own, _ in own },
                              openCode: openCode).run()
    }

    @Test func installsHooksAndSkillWithTheServerTool() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".codex")
        try fixture.tool("jq", printing: "")

        let report = try install(fixture)

        #expect(report.complete)
        #expect(try fixture.read(".config/agterm/agent-status/\(AgentHooksInstall.wrapperName)").contains(toolPath))
        #expect(try fixture.read(".config/agterm/agent-status/\(AgentHooksInstall.codexWrapperName)").contains(toolPath))
        #expect(try fixture.read(".codex/config.toml").contains(".config/agterm/agent-status"))
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".claude/settings.json").path))
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/skills/agterm/SKILL.md").path))
        #expect(report.lines.contains { $0.hasPrefix("agterm skill installed for Codex") })
    }

    @Test(arguments: [("2.1.335 (Claude Code)", true), ("2.1.100 (Claude Code)", false), (nil, false)] as [(String?, Bool)])
    func interruptHookFollowsTheClaudeOnPath(version: String?, written: Bool) throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        if let version { try fixture.tool("claude", printing: version) }

        let report = try install(fixture)

        #expect(try fixture.read(".claude/settings.json").contains("\"Interrupt\"") == written)
        #expect(report.lines.contains { $0.contains("interrupt hook was not added") } == !written)
    }

    @Test func failingClaudeVersionSkipsTheInterruptHook() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeExecutable(fixture.bin.appendingPathComponent("claude").path, "#!/bin/sh\necho '2.1.335 (Claude Code)'\nexit 1\n")

        _ = try install(fixture)

        #expect(try !fixture.read(".claude/settings.json").contains("\"Interrupt\""))
    }

    @Test func claudeVersionOutputAChildStillHoldsSkipsTheInterruptHook() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let hold = fixture.root.appendingPathComponent("hold").path
        FileManager.default.createFile(atPath: hold, contents: Data())
        try writeExecutable(fixture.bin.appendingPathComponent("claude").path,
                            "#!/bin/sh\necho '2.1.335 (Claude Code)'\n(while [ -e '\(hold)' ]; do /bin/sleep 0.05; done) &\n")
        let release = Thread { Thread.sleep(forTimeInterval: 15); try? FileManager.default.removeItem(atPath: hold) }
        release.start()
        defer { try? FileManager.default.removeItem(atPath: hold) }
        let clock = ContinuousClock()
        let start = clock.now

        _ = try install(fixture)

        #expect(clock.now - start < .seconds(4))
        #expect(try !fixture.read(".claude/settings.json").contains("\"Interrupt\""))
    }

    @Test func grokBuildAndCursorGetShellHooksThatAnswerOnlyTheirOwnPayload() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".grok")
        try fixture.directory(".cursor")
        try fixture.tool("jq", printing: "")
        let report = try install(fixture)
        #expect(report.complete)
        let scripts = fixture.home.appendingPathComponent(".config/agterm/agent-status").path
        #expect(try fixture.read(".grok/hooks/agterm-status.json").contains("'\(scripts)/agterm-grok-status.sh' stop"))
        #expect(try fixture.read(".cursor/hooks.json").contains("'\(scripts)/agterm-cursor-status.sh' work"))
        #expect(FileManager.default.fileExists(atPath: fixture.home.path + "/.grok/skills/agterm/SKILL.md"))
        #expect(try install(fixture).lines.filter { $0.hasPrefix("Grok Build:") || $0.hasPrefix("Cursor:") }
            .allSatisfy { $0.hasSuffix("hooks already installed.") })

        let calls = fixture.root.appendingPathComponent("calls")
        let recorder = fixture.root.appendingPathComponent("record.sh")
        try writeExecutable(recorder.path, "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(calls.path)'\n")
        func run(_ script: String, _ action: String, _ payload: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "\(scripts)/\(script)")
            process.arguments = [action]
            process.environment = ["AGTERM_SESSION_ID": "s1", "AGTERM_STATUS_WRAPPER": recorder.path, "PATH": "/usr/bin:/bin"]
            let input = Pipe()
            process.standardInput = input
            try process.run()
            input.fileHandleForWriting.write(Data(payload.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        try run("agterm-grok-status.sh", "work", #"{"hookEventName":"UserPromptSubmit"}"#)
        try run("agterm-grok-status.sh", "stop", #"{"hook_event_name":"stop","status":"completed"}"#)
        try run("agterm-cursor-status.sh", "stop", #"{"hookEventName":"Stop"}"#)
        try run("agterm-claude-status.sh", "completed", #"{"hookEventName":"Stop"}"#)
        try run("agterm-cursor-status.sh", "stop", #"{"hook_event_name":"stop","status":"aborted"}"#)
        try run("agterm-grok-status.sh", "end", #"{"hookEventName":"SessionEnd"}"#)
        #expect(try String(contentsOf: calls, encoding: .utf8) == "active --blink\nidle\nidle\n")
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/jq")))
    func cursorPromptNamesOnlyAnAutomaticallyNamedSessionAndThoughtsFillTheInfoLine() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".cursor")
        let calls = fixture.root.appendingPathComponent("calls")
        let tree = fixture.root.appendingPathComponent("tree.json")
        let tool = fixture.bin.appendingPathComponent("agtermctl")
        try writeExecutable(tool.path, "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(calls.path)'\n[ \"$1\" = tree ] && cat '\(tree.path)'\nexit 0\n")
        _ = try ServerHookInstall(resourcesDirectory: fixture.resources.path, home: fixture.home, toolPath: tool.path,
                                  environment: ["PATH": fixture.bin.path], openCode: nil).run()
        let hooks = try fixture.read(".cursor/hooks.json")
        #expect(hooks.contains("agterm-cursor-status.sh' prompt") && hooks.contains("agterm-cursor-status.sh' thought"))

        let recorder = fixture.root.appendingPathComponent("record.sh")
        try writeExecutable(recorder.path, "#!/bin/sh\nprintf 'status %s\\n' \"$*\" >> '\(calls.path)'\n")
        func run(_ action: String, _ payload: String, name: String) throws {
            try Data(#"{"windows":[{"sessions":[{"id":"s1","name":"\#(name)","cwd":"/srv/app/","title":"bash"}]}]}"#.utf8).write(to: tree)
            let process = Process()
            process.executableURL = fixture.home.appendingPathComponent(".config/agterm/agent-status/agterm-cursor-status.sh")
            process.arguments = [action]
            process.environment = ["AGTERM_SESSION_ID": "s1", "AGTERM_STATUS_WRAPPER": recorder.path, "PATH": "/usr/bin:/bin"]
            let input = Pipe()
            process.standardInput = input
            try process.run()
            input.fileHandleForWriting.write(Data(payload.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        try run("prompt", #"{"prompt":"-fix the\nflaky test"}"#, name: "app")
        try run("prompt", #"{"prompt":"next"}"#, name: "Cursor: -fix the flaky test")
        try run("prompt", #"{"prompt":"ignored"}"#, name: "release work")
        try run("thought", #"{"text":"Reading\tthe log"}"#, name: "app")
        try run("stop", #"{"status":"completed"}"#, name: "app")
        #expect(try String(contentsOf: calls, encoding: .utf8).components(separatedBy: "\n").filter { !$0.hasPrefix("tree ") } == [
            "status active --blink", "session rename --target s1 -- Cursor: -fix the flaky test",
            "status active --blink", "session rename --target s1 -- Cursor: next",
            "status active --blink",
            "session info --hide-after 120 --target s1 -- Reading the log",
            "status completed --auto-reset", "session info --clear --target s1", "",
        ])
    }

    @Test func installedWrapperCallsTheBakedServerTool() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let calls = fixture.root.appendingPathComponent("calls")
        let tool = fixture.bin.appendingPathComponent("agtermctl")
        try writeExecutable(tool.path, "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(calls.path)'\n")
        _ = try ServerHookInstall(resourcesDirectory: fixture.resources.path, home: fixture.home, toolPath: tool.path,
                                  environment: ["PATH": fixture.bin.path], openCode: nil).run()

        let process = Process()
        process.executableURL = fixture.home.appendingPathComponent(".config/agterm/agent-status/\(AgentHooksInstall.wrapperName)")
        process.arguments = ["active"]
        let socket = fixture.root.appendingPathComponent("agterm.sock").path
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": fixture.home.path, "AGTERM_SESSION_ID": "s1", "AGTERM_SOCKET": socket]
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try #require(finished.wait(timeout: .now() + 5) == .success)

        #expect(process.terminationStatus == 0)
        #expect(try String(contentsOf: calls, encoding: .utf8) == "session status active --target s1 --socket \(socket)\n")
    }

    @Test func missingJqSkipsCodexAndReportsIncomplete() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".codex")

        let report = try install(fixture)

        #expect(!report.complete)
        #expect(report.lines.contains(AgentHooksFiles.CodexResult.noJq.text))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/config.toml").path))
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".claude/settings.json").path))
    }

    @Test func codexHomeReceivesTheHooksAndTheSkill() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".codex")
        try fixture.directory("custom-codex")
        try fixture.tool("jq", printing: "")
        let codexHome = fixture.home.appendingPathComponent("custom-codex").path

        let report = try install(fixture, environment: ["CODEX_HOME": codexHome])

        #expect(report.complete)
        #expect(report.lines.contains(AgentHooksFiles.CodexResult.merged.text(codexHome: codexHome)))
        #expect(try fixture.read("custom-codex/config.toml").contains(".config/agterm/agent-status"))
        #expect(FileManager.default.fileExists(atPath: codexHome + "/skills/agterm/SKILL.md"))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/config.toml").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/skills").path))
    }

    @Test func missingCodexHomeIsReportedWithoutFallingBackToTheDefault() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".codex")
        try fixture.tool("jq", printing: "")
        let codexHome = fixture.home.appendingPathComponent("absent-codex").path

        let report = try install(fixture, environment: ["CODEX_HOME": codexHome])

        #expect(!report.complete)
        #expect(report.lines.contains(AgentHooksFiles.CodexResult.noCodex.text(codexHome: codexHome)))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/config.toml").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/skills").path))
    }

    @Test func emptyCodexHomeUsesTheDefault() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".codex")
        try fixture.tool("jq", printing: "")

        let report = try install(fixture, environment: ["CODEX_HOME": ""])

        #expect(report.complete)
        #expect(report.lines.contains(AgentHooksFiles.CodexResult.merged.text))
        #expect(try fixture.read(".codex/config.toml").contains(".config/agterm/agent-status"))
    }

    @Test func copilotHomeReceivesTheHooks() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".copilot")
        try fixture.directory("custom-copilot")
        let copilotHome = fixture.home.appendingPathComponent("custom-copilot").path

        let report = try install(fixture, environment: ["COPILOT_HOME": copilotHome])

        #expect(report.lines.contains(AgentHooksFiles.CopilotResult.installed.text(copilotHome: copilotHome)))
        #expect(try fixture.read("custom-copilot/hooks/agterm-status.json").contains("agterm-copilot-status.sh"))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".copilot/hooks").path))
    }

    @Test func missingCopilotHomeIsReportedWithoutFallingBackToTheDefault() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".copilot")
        let copilotHome = fixture.home.appendingPathComponent("absent-copilot").path

        let report = try install(fixture, environment: ["COPILOT_HOME": copilotHome])

        #expect(report.lines.contains(AgentHooksFiles.CopilotResult.noCopilot.text(copilotHome: copilotHome)))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".copilot/hooks").path))
    }

    @Test func openCodeVersionComesFromItsCommand() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".config/opencode")
        try fixture.tool("opencode", printing: "1.4.2")

        let report = try install(fixture)

        let plugin = AgentHooksInstall.OpenCode.pluginPath(configurationDirectory: fixture.home.path + "/.config/opencode", version: .v1)
        #expect(report.complete)
        #expect(report.lines.contains(AgentHooksFiles.OpenCodeResult.installed(.v1, path: plugin).text))
    }

    @Test func openCodeWithUnknownVersionIsSkippedNamingTheFlag() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory(".config/opencode")

        let report = try install(fixture)

        #expect(!report.complete)
        #expect(report.lines.contains { $0.contains("--opencode v1") })
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".config/opencode/plugins").path))
    }

    @Test func openCodeFlagInstallsV2IntoItsConfigDirectory() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.directory("oc2")
        let config = fixture.home.appendingPathComponent("oc2").path

        let report = try install(fixture, environment: ["OPENCODE_CONFIG_DIR": config], openCode: .v2)

        let plugin = AgentHooksInstall.OpenCode.pluginPath(configurationDirectory: config, version: .v2)
        #expect(report.lines.contains(AgentHooksFiles.OpenCodeResult.installed(.v2, path: plugin).text))
        #expect(FileManager.default.fileExists(atPath: plugin))
    }

    @Test func noOpenCodeConfigLeavesOpenCodeAlone() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let report = try install(fixture, openCode: .v1)

        #expect(report.complete)
        #expect(report.lines.contains(AgentHooksFiles.OpenCodeResult.noOpenCode(directory: fixture.home.path + "/.config/opencode").text))
    }
}
