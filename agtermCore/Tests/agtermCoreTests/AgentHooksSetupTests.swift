@testable import agtermCore
import Foundation
import Testing

struct AgentHooksSetupTests {
    private let folder = #"C:\Users\me\.config\agterm\agent-status"#
    private let prefix = #"powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""#

    @Test func commandRunsTheAdapterThroughPowerShell() {
        #expect(AgentHooksSetup.command(folder: folder, script: AgentHooksSetup.claudeScript, arguments: "active --blink")
            == prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-claude-status.ps1" active --blink"#)
    }

    @Test func libraryBakesTheToolPath() {
        let text = "x\n$AgtermCtl = 'agtermctl' # agterm-win installs its agtermctl path here\ny"
        #expect(AgentHooksSetup.library(text, tool: #"C:\O'Neil\agtermctl.exe"#) == "x\n$AgtermCtl = 'C:\\O''Neil\\agtermctl.exe'\ny")
    }

    @Test func claudeMergeKeepsOtherHooksAndIsIdempotent() throws {
        let existing = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
        let merged = try AgentHooksSetup.claudeSettings(existing: existing, folder: folder).get()
        #expect(merged.changed)
        let root = try #require(try JSONSerialization.jsonObject(with: Data(merged.text.utf8)) as? [String: Any])
        #expect(root["model"] as? String == "opus")
        let hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
        #expect(hooks["Stop"]?.count == 2)
        #expect(hooks["Notification"]?.first?["matcher"] as? String == "permission_prompt")
        #expect(merged.text.contains(#"agterm-claude-status.ps1\" completed --auto-reset"#))
        #expect(try AgentHooksSetup.claudeSettings(existing: merged.text, folder: folder).get().changed == false)
    }

    @Test func claudeMergeRepointsAMovedFolder() throws {
        let first = try AgentHooksSetup.claudeSettings(existing: nil, folder: folder).get().text
        let moved = try AgentHooksSetup.claudeSettings(existing: first, folder: #"D:\home\.config\agterm\agent-status"#).get()
        #expect(moved.changed && !moved.text.contains("C:/Users/me") && moved.text.contains("D:/home/.config/agterm/agent-status/"))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(moved.text.utf8)) as? [String: [String: [[String: Any]]]])
        #expect(root["hooks"]?["Stop"]?.count == 1)
    }

    @Test func claudeMergeAddsTheQuestionHookOnceAndRepointsIt() throws {
        let user = #"{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"lint"}]}]}}"#
        let merged = try AgentHooksSetup.claudeSettings(existing: user, folder: folder).get()
        let root = try #require(try JSONSerialization.jsonObject(with: Data(merged.text.utf8)) as? [String: [String: [[String: Any]]]])
        let question = try #require(root["hooks"]?["PreToolUse"]?.first { $0["matcher"] as? String == "AskUserQuestion" })
        let hook = try #require((question["hooks"] as? [[String: Any]])?.first)
        #expect(hook["command"] as? String == prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-claude-question.ps1""#)
        #expect(hook["timeout"] as? Int == AgentHooksInstall.questionHookTimeout)
        #expect(root["hooks"]?["PreToolUse"]?.contains { $0["matcher"] as? String == "Bash" } == true)
        #expect(try AgentHooksSetup.claudeSettings(existing: merged.text, folder: folder).get().changed == false)
        let moved = try AgentHooksSetup.claudeSettings(existing: merged.text, folder: #"D:\status"#).get().text
        #expect(moved.components(separatedBy: "agterm-claude-question.ps1").count == 2 && moved.contains("D:/status/agterm-claude-question.ps1"))
    }

    @Test func claudeMergeRefusesWhatItCannotRead() {
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.claudeSettings(existing: "{oops", folder: folder).get() }
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.claudeSettings(existing: #"{"hooks":[]}"#, folder: folder).get() }
    }

    @Test func codexBlockAppendsRefreshesAndKeepsTrustState() throws {
        let first = try AgentHooksSetup.codexConfig(existing: "model = \"o3\"\n", folder: folder).get()
        #expect(first.changed && first.text.hasPrefix("model = \"o3\"\n\n" + AgentHooksSetup.codexBegin))
        #expect(first.text.contains(#"agterm-codex-status.ps1\" permission-request""#))
        #expect(try AgentHooksSetup.codexConfig(existing: first.text, folder: folder).get().changed == false)
        let trusted = first.text.replacingOccurrences(of: AgentHooksSetup.codexEnd, with: "[hooks.state.abc]\ntrusted = true\n" + AgentHooksSetup.codexEnd)
        let moved = try AgentHooksSetup.codexConfig(existing: trusted, folder: #"D:\status"#).get().text
        #expect(moved.contains(#"D:/status/agterm-codex-status.ps1\" stop""#) && !moved.contains("C:/Users/me"))
        #expect(moved.contains("[hooks.state.abc]\ntrusted = true\n" + AgentHooksSetup.codexEnd))
    }

    @Test func codexLeavesItsOwnHooksAlone() {
        #expect(throws: AgentHooksSetup.Refusal.self) {
            try AgentHooksSetup.codexConfig(existing: "[[hooks.Stop]]\ncommand = \"x\"\n", folder: folder).get()
        }
    }

    @Test func codexAppendsHooksAlongsideExistingTrustState() throws {
        let existing = "[hooks.state.abc]\ntrusted = true\n"
        let merged = try AgentHooksSetup.codexConfig(existing: existing, folder: folder).get().text
        #expect(merged.hasPrefix(existing))
        #expect(merged.contains("[[hooks.UserPromptSubmit]]"))
        #expect(try AgentHooksSetup.codexConfig(existing: merged, folder: folder).get().changed == false)
    }

    @Test func installCopiesAdaptersStampsOnceAndSkipsAMissingCodex() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("bundle")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for name in ["agterm-agent-status.ps1", AgentHooksSetup.claudeScript, AgentHooksSetup.claudeQuestionScript, AgentHooksSetup.codexScript, AgentHooksSetup.copilotScript,
                     AgentHooksSetup.agyScript, AgentHooksSetup.grokScript, AgentHooksSetup.cursorScript, AgentHooksSetup.shellIntegrationScript,
                     "shell/integration.sh"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try "# \(name)\n".writeAtomically(to: source.appendingPathComponent(name))
        }
        try "$AgtermCtl = 'agtermctl' # agterm-win installs its agtermctl path here\n"
            .writeAtomically(to: source.appendingPathComponent(AgentHooksSetup.libraryScript))
        let home = root.appendingPathComponent("home")
        let tool = #"C:\agterm\agtermctl.exe"#
        #expect(AgentHooksSetup.needsInstall(home: home, version: "1.0", tool: tool))
        let old = AgentHooksSetup.install(home: home, codexHome: nil, source: source, version: "1.0", tool: tool, claudeVersion: "2.1.100 (Claude Code)")
        #expect(!old.installed && old.lines.contains { $0.contains("interrupt hook was not added") })
        #expect(AgentHooksSetup.needsInstall(home: home, version: "1.0", tool: tool))
        let report = AgentHooksSetup.install(home: home, codexHome: nil, source: source, version: "1.0", tool: tool, claudeVersion: "2.1.101 (Claude Code)")
        #expect(report.installed && report.lines.contains { $0.hasPrefix("Codex: not installed") })
        #expect(report.lines.contains { $0.hasPrefix("Copilot CLI: not installed") } && report.lines.contains { $0.hasPrefix("Antigravity CLI: not installed") })
        #expect(report.lines.suffix(2).map { $0.components(separatedBy: ":").first } == ["Grok Build", "Cursor"]
            && report.lines.suffix(2).allSatisfy { $0.contains("not installed") })
        let library = try String(contentsOf: AgentHooksSetup.folder(home: home).appendingPathComponent(AgentHooksSetup.libraryScript), encoding: .utf8)
        #expect(library == "$AgtermCtl = 'C:\\agterm\\agtermctl.exe'\n")
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path))
        #expect(!AgentHooksSetup.needsInstall(home: home, version: "1.0", tool: tool))
        #expect(AgentHooksSetup.needsInstall(home: home, version: "1.1", tool: tool))
    }

    @Test func interruptIsWrittenOnlyWhenAskedAndLeftAloneOtherwise() throws {
        let without = try AgentHooksSetup.claudeSettings(existing: nil, folder: folder).get().text
        #expect(!without.contains("Interrupt") && !AgentHooksSetup.claudeSettingsHoldInterrupt(without))
        let with = try AgentHooksSetup.claudeSettings(existing: without, folder: folder, writesInterrupt: true).get()
        #expect(with.changed && with.text.contains(#"agterm-claude-status.ps1\" idle"#) && AgentHooksSetup.claudeSettingsHoldInterrupt(with.text))
        #expect(try AgentHooksSetup.claudeSettings(existing: with.text, folder: folder).get().changed == false)
    }

    @Test func claudeAndCodexHooksGiveUpAfterFiveSeconds() throws {
        let merged = try AgentHooksSetup.claudeSettings(existing: nil, folder: folder).get().text
        let root = try #require(try JSONSerialization.jsonObject(with: Data(merged.utf8)) as? [String: [String: [[String: Any]]]])
        let stop = try #require(root["hooks"]?["Stop"]?.first?["hooks"] as? [[String: Any]])
        #expect(stop.first?["timeout"] as? Int == 5)
        let custom = merged.replacingOccurrences(of: #""timeout" : 5"#, with: #""timeout" : 30"#)
        #expect(try AgentHooksSetup.claudeSettings(existing: custom, folder: folder).get().changed == false)
        let old = merged.replacingOccurrences(of: #","timeout" : 5"#, with: "").replacingOccurrences(of: "\"timeout\" : 5,", with: "")
        #expect(try AgentHooksSetup.claudeSettings(existing: old, folder: folder).get().changed)
        #expect(try AgentHooksSetup.codexConfig(existing: "", folder: folder).get().text.contains("timeout = 5\n"))
    }

    @Test func copilotFileIsWrittenRefreshedAndLeftAloneWhenForeign() throws {
        let first = try AgentHooksSetup.copilotHooks(existing: nil, folder: folder).get()
        let root = try #require(try JSONSerialization.jsonObject(with: Data(first.text.utf8)) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
        #expect(root["version"] as? Int == 1 && hooks.count == 6)
        #expect(hooks["notification"]?.first?["matcher"] as? String == "permission_prompt")
        #expect(hooks["agentStop"]?.first?["powershell"] as? String == prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-copilot-status.ps1" stop"#)
        #expect(hooks["sessionEnd"]?.first?["timeoutSec"] as? Int == 5)
        #expect(try AgentHooksSetup.copilotHooks(existing: first.text, folder: folder).get().changed == false)
        let moved = try AgentHooksSetup.copilotHooks(existing: first.text, folder: #"D:\status"#).get()
        #expect(moved.changed && moved.text.contains("D:/status/agterm-copilot-status.ps1"))
        let foreign = #"{"version":1,"hooks":{"agentStop":[{"type":"command","powershell":"say done"}]}}"#
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.copilotHooks(existing: foreign, folder: folder).get() }
        let chained = first.text.replacingOccurrences(of: #"ps1\" stop""#, with: #"ps1\" stop; rm x""#)
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.copilotHooks(existing: chained, folder: folder).get() }
    }

    @Test func grokFileIsWrittenRefreshedAndLeftAloneWhenForeign() throws {
        let first = try AgentHooksSetup.grokHooks(existing: nil, folder: folder).get()
        let root = try #require(try JSONSerialization.jsonObject(with: Data(first.text.utf8)) as? [String: [String: [[String: Any]]]])
        let hooks = try #require(root["hooks"])
        #expect(Set(hooks.keys) == ["UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "Notification", "Stop", "SessionEnd"])
        let stop = try #require(hooks["Stop"]?.first?["hooks"] as? [[String: Any]])
        #expect(stop.first?["command"] as? String == prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-grok-status.ps1" stop"#)
        #expect(stop.first?["timeout"] as? Int == 5)
        #expect(try AgentHooksSetup.grokHooks(existing: first.text, folder: folder).get().changed == false)
        #expect(try AgentHooksSetup.grokHooks(existing: first.text, folder: #"D:\status"#).get().changed)
        let foreign = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.grokHooks(existing: foreign, folder: folder).get() }
    }

    @Test func cursorEntriesJoinTheSharedHooksFileAndKeepTheUsers() throws {
        let existing = #"{"version":1,"hooks":{"stop":[{"command":"./hooks/audit.sh"}],"afterFileEdit":[{"command":"./hooks/fmt.sh"}]}}"#
        let merged = try AgentHooksSetup.cursorHooks(existing: existing, folder: folder).get()
        let root = try #require(try JSONSerialization.jsonObject(with: Data(merged.text.utf8)) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
        #expect(merged.changed && root["version"] as? Int == 1)
        #expect(hooks["stop"]?.map { $0["command"] as? String } == ["./hooks/audit.sh",
            prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-cursor-status.ps1" stop"#])
        #expect(hooks["afterFileEdit"]?.count == 1 && hooks["beforeSubmitPrompt"]?.count == 1 && hooks["sessionEnd"]?.count == 1)
        #expect(try AgentHooksSetup.cursorHooks(existing: merged.text, folder: folder).get().changed == false)
        let moved = try AgentHooksSetup.cursorHooks(existing: merged.text, folder: #"D:\status"#).get()
        #expect(moved.changed && !moved.text.contains("C:/Users") && moved.text.components(separatedBy: "agterm-cursor-status.ps1").count == 6)
        let earlierHooks = ["beforeSubmitPrompt": [["command": prefix + #"C:/old/agterm-cursor-status.ps1" work"#]]]
        let earlier = try #require(String(data: JSONSerialization.data(withJSONObject: ["version": 1, "hooks": earlierHooks]), encoding: .utf8))
        let upgraded = try #require(try JSONSerialization.jsonObject(with: Data(AgentHooksSetup.cursorHooks(existing: earlier, folder: folder).get().text.utf8))
            as? [String: Any])["hooks"] as? [String: [[String: Any]]]
        #expect(upgraded?["beforeSubmitPrompt"]?.compactMap { $0["command"] as? String }
            == [prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-cursor-status.ps1" prompt"#])
        #expect(upgraded?["afterAgentThought"]?.compactMap { $0["command"] as? String }
            == [prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-cursor-status.ps1" thought"#])
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.cursorHooks(existing: #"{"hooks":[]}"#, folder: folder).get() }
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.cursorHooks(existing: "not json", folder: folder).get() }
    }

    @Test func agyHookIsMergedBesideOtherNamedHooks() throws {
        let existing = #"{"mine":{"Stop":[{"type":"command","command":"say done"}]}}"#
        let merged = try AgentHooksSetup.agyHooks(existing: existing, folder: folder).get()
        let root = try #require(try JSONSerialization.jsonObject(with: Data(merged.text.utf8)) as? [String: [String: [[String: Any]]]])
        #expect(root["mine"] != nil)
        let block = try #require(root[AgentHooksSetup.agyHook])
        #expect(block["PreToolUse"]?.first?["matcher"] as? String == "ask_question|ask_permission")
        #expect(block["PreInvocation"]?.first?["command"] as? String == prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-agy-status.ps1" invocation"#)
        #expect(block["Stop"]?.first?["timeout"] as? Int == 5)
        #expect(try AgentHooksSetup.agyHooks(existing: merged.text, folder: folder).get().changed == false)
        #expect(try AgentHooksSetup.agyHooks(existing: merged.text, folder: #"D:\status"#).get().changed)
        let customized = #"{"agterm-status":{"Stop":[{"type":"command","command":"my-notifier"}]}}"#
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.agyHooks(existing: customized, folder: folder).get() }
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.agyHooks(existing: "[1]", folder: folder).get() }
    }

    @Test func agyStatusLineKeepsTheUsersSettingsAndOwnStatusLine() throws {
        let merged = try AgentHooksSetup.agyStatusLine(existing: #"{"theme":"dark"}"#, folder: folder).get()
        let root = try #require(try JSONSerialization.jsonObject(with: Data(merged.text.utf8)) as? [String: Any])
        #expect(root["theme"] as? String == "dark")
        #expect((root["statusLine"] as? [String: Any])?["command"] as? String
            == prefix + #"C:/Users/me/.config/agterm/agent-status/agterm-agy-status.ps1" statusline"#)
        #expect(try AgentHooksSetup.agyStatusLine(existing: merged.text, folder: folder).get().changed == false)
        let own = #"{"statusLine":{"type":"command","command":"my-line.cmd"}}"#
        #expect(throws: AgentHooksSetup.Refusal.self) { try AgentHooksSetup.agyStatusLine(existing: own, folder: folder).get() }
    }
}

struct AgentHooksSetupHookTests {
    private let folder = #"C:\Users\me\.config\agterm\agent-status"#
    private let tool = #"C:\Users\me\AppData\Local\Microsoft\WindowsApps\agtermctl.exe"#
    private let invoked = "C:/Users/me/AppData/Local/Microsoft/WindowsApps/agtermctl.exe agent-hook"
    private var hook: AgentHooksSetup.Form { .hook(tool: tool) }

    private typealias Merge = (String?, AgentHooksSetup.Form) -> Result<(text: String, changed: Bool), AgentHooksSetup.Refusal>

    // a file 0.49 wrote with the PowerShell adapters becomes the hook form in place, and a second run writes nothing
    @Test func eachAgentsFileMovesFromTheAdaptersToTheHook() throws {
        let merges: [(String, Merge)] = [
            ("claude", { AgentHooksSetup.claudeSettings(existing: $0, folder: folder, writesInterrupt: true, form: $1) }),
            ("codex", { AgentHooksSetup.codexConfig(existing: $0 ?? "", folder: folder, form: $1) }),
            ("copilot", { AgentHooksSetup.copilotHooks(existing: $0, folder: folder, form: $1) }),
            ("agy", { AgentHooksSetup.agyHooks(existing: $0, folder: folder, form: $1) }),
            ("agy", { AgentHooksSetup.agyStatusLine(existing: $0, folder: folder, form: $1) }),
            ("grok", { AgentHooksSetup.grokHooks(existing: $0, folder: folder, form: $1) }),
            ("cursor", { AgentHooksSetup.cursorHooks(existing: $0, folder: folder, form: $1) }),
        ]
        for (agent, merge) in merges {
            let old = try merge(nil, .adapter).get().text
            let moved = try merge(old, hook).get()
            #expect(moved.changed, "\(agent)")
            #expect(!moved.text.contains("powershell.exe"), "\(agent)")
            #expect(moved.text.contains(invoked + " " + agent + " "), "\(agent)")
            #expect(try merge(moved.text, hook).get().changed == false, "\(agent)")
        }
    }

    @Test func theUsersOwnEntriesStayAndTheQuestionCallsAgtermctl() throws {
        let existing = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}],"PreToolUse":[{"matcher":"AskUserQuestion","hooks":"#
            + #"[{"type":"command","command":"powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"C:/old/agterm-claude-question.ps1\"","#
            + #""timeout":3600}]}]}}"#
        let merged = try AgentHooksSetup.claudeSettings(existing: existing, folder: folder, form: hook).get().text
        #expect(merged.contains("say done"))
        #expect(merged.contains("C:/Users/me/AppData/Local/Microsoft/WindowsApps/agtermctl.exe agent-question"))
        #expect(!merged.contains("agterm-claude-question.ps1"))
        let cursor = #"{"version":1,"hooks":{"stop":[{"command":"notify-send done"}]}}"#
        #expect(try AgentHooksSetup.cursorHooks(existing: cursor, folder: folder, form: hook).get().text.contains("notify-send done"))
    }

    @Test func theEntryCarriesTheOlderAgtermsStatusAndAgysReply() {
        #expect(AgentHooksSetup.hookCommand(tool: tool, agent: "claude", event: "stop")
            == invoked + " claude stop --fallback completed+auto-reset")
        #expect(AgentHooksSetup.hookCommand(tool: tool, agent: "agy", event: "pre-tool-use")
            == invoked + " agy pre-tool-use --fallback blocked --print eyJkZWNpc2lvbiI6ImFsbG93In0=")
        #expect(AgentHooksSetup.event("userPromptSubmitted") == "user-prompt-submitted")
    }

    // Git Bash, cmd and PowerShell each run some agent's hooks, and a quoted path breaks one of them
    @Test func aPathWithASpaceTakesItsShortNameElseThePowerShellQuote() {
        let spaced = #"C:\Program Files\agterm\agtermctl.exe"#
        #expect(AgentHooksSetup.hookCommand(tool: spaced, agent: "codex", event: "stop", powerShell: true, shortName: { _ in #"C:\PROGRA~1\agterm\AGTERM~1.EXE"# })
            == "C:/PROGRA~1/agterm/AGTERM~1.EXE agent-hook codex stop --fallback completed+auto-reset")
        #expect(AgentHooksSetup.hookCommand(tool: spaced, agent: "codex", event: "stop", powerShell: true, shortName: { _ in nil })
            == #"& "C:/Program Files/agterm/agtermctl.exe" agent-hook codex stop --fallback completed+auto-reset"#)
        #expect(AgentHooksSetup.isHook("C:/PROGRA~1/agterm/AGTERM~1.EXE agent-hook codex stop", agent: "codex"))
    }
}

struct AgentHooksSetupSharedProfileTests {
    private let folder = #"C:\Users\me\.config\agterm\agent-status"#
    private let app = #"C:\Users\me\AppData\Local\Microsoft\WindowsApps\agtermctl.exe"#
    private let server = #"C:\Users\me\.local\bin\agtermctl.exe"#

    // agterm-server 0.49.1 knows only the adapters, so its install adds its own Stop and question entries beside ours
    @Test func entriesAnOlderServerAddedBesideOursAreDroppedAtTheNextInstall() throws {
        let ours = try AgentHooksSetup.claudeSettings(existing: nil, folder: folder, form: .hook(tool: app)).get().text
        var root = try #require(AgentHooksSetup.object(ours))
        var hooks = try #require(root["hooks"] as? [String: Any])
        let adapter = AgentHooksSetup.command(folder: folder, script: AgentHooksSetup.claudeScript, arguments: "completed --auto-reset")
        let question = AgentHooksSetup.command(folder: folder, script: AgentHooksSetup.claudeQuestionScript, arguments: "")
        hooks["Stop"] = (hooks["Stop"] as? [[String: Any]] ?? []) + [["hooks": [["type": "command", "command": adapter]]]]
        hooks["PreToolUse"] = (hooks["PreToolUse"] as? [[String: Any]] ?? [])
            + [["matcher": "AskUserQuestion", "hooks": [["type": "command", "command": question]]]]
        root["hooks"] = hooks
        let merged = try AgentHooksSetup.claudeSettings(existing: AgentHooksSetup.json(root), folder: folder, form: .hook(tool: app)).get().text
        #expect(merged.components(separatedBy: "agent-hook claude stop").count == 2)
        #expect(merged.components(separatedBy: "agent-question").count == 2)
        #expect(!merged.contains("powershell.exe"))
    }

    // the app and a Windows agterm-server each install with their own agtermctl; rewriting the other's would make Codex ask
    // for /hooks approval again after each of them
    @Test func anInstallKeepsTheAgtermctlAnotherInstallWroteWhileItExists() throws {
        let theirs = try AgentHooksSetup.codexConfig(existing: "", folder: folder, form: .hook(tool: app)).get().text
        #expect(AgentHooksSetup.hookTool(server, existing: [nil, theirs], works: { _ in true }) == app.replacingOccurrences(of: "\\", with: "/"))
        #expect(AgentHooksSetup.hookTool(server, existing: [nil, theirs], works: { _ in false }) == server)
        let spaced = try AgentHooksSetup.claudeSettings(existing: nil, folder: folder, form: .hook(tool: #"C:\Program Files\agterm\agtermctl.exe"#)).get().text
        #expect(AgentHooksSetup.hookTool(server, existing: [spaced], works: { _ in true }) == "C:/Program Files/agterm/agtermctl.exe")
    }
}
