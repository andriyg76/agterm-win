import Foundation
import Testing
@testable import agtermCore

struct AgentHookConfTests {
    @Test func starterRepeatsTheBuiltInTableAndChangesNothing() {
        let starter = AgentHooksConf.starter
        #expect(AgentHooksConf.parse(starter) == ([], []))
        // every commented line that parses once uncommented is a table row
        let rows = starter.split(separator: "\n").filter { $0.hasPrefix("# ") }.map { AgentHooksConf.parse(String($0.dropFirst(2))) }
            .filter { $0.diagnostics.isEmpty }.flatMap(\.lines)
        #expect(rows.count == AgentHookTable.builtIn.count)
        #expect(AgentHookTable([]).overlaid(with: rows).outcomes == AgentHookTable.standard.outcomes)
    }

    @Test func aLineOverridesAddsAnAgentAndABadLineIsSkipped() {
        let parsed = AgentHooksConf.parse("""
        codex stop idle
        my-agent finished completed --auto-reset
        grok stop done
        claude
        codex stop blocked
        """)
        #expect(parsed.diagnostics.map(\.line) == [3, 4, 5])
        let table = AgentHookTable.standard.overlaid(with: parsed.lines)
        #expect(table.outcome(agent: "codex", event: "stop") == .status(.idle))
        #expect(table.outcome(agent: "my-agent", event: "finished") == .status(.completed, autoReset: true))
        #expect(table.outcome(agent: "grok", event: "stop") == .status(.completed, autoReset: true))
    }

    @Test func anUpdateRewritesOnlyAnUntouchedStarter() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("agent_hooks.conf")
        #expect(AgentHooksConf.ensure(at: path))
        #expect(try String(contentsOf: path, encoding: .utf8) == AgentHooksConf.starter)

        let older = "# an older starter\n"
        try Data((older + "# starter " + AgentHooksConf.hash(older) + "\n").utf8).write(to: path)
        #expect(AgentHooksConf.ensure(at: path))
        #expect(try String(contentsOf: path, encoding: .utf8) == AgentHooksConf.starter)

        let edited = AgentHooksConf.starter.replacingOccurrences(of: "# codex   ", with: "codex   ")
        try Data(edited.utf8).write(to: path)
        #expect(!AgentHooksConf.ensure(at: path))
        #expect(try String(contentsOf: path, encoding: .utf8) == edited)
    }

    @MainActor @Test func anEditBetweenTwoEventsAppliesAtTheSecond() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("agent_hooks.conf")
        let engine = AgentHookEngine(configFile: { path }, lineage: nil)
        var heard: [[Int]] = []
        engine.onDiagnostics = { heard.append($0.map(\.line)) }
        try Data("codex stop finished\n".utf8).write(to: path)
        #expect(engine.table().outcome(agent: "codex", event: "stop") == AgentHookTable.standard.outcome(agent: "codex", event: "stop"))
        try Data("codex stop idle\n".utf8).write(to: path)
        // the two writes can share a timestamp
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: path.path)
        #expect(engine.table().outcome(agent: "codex", event: "stop") == .status(.idle))
        #expect(heard == [[1], []])
    }
}

struct AgentHookRulesTests {
    private func effects(_ agent: String, _ event: String, _ payload: String? = nil,
                         _ context: AgentHookContext = AgentHookContext()) -> [AgentHookEffect] {
        AgentHookRules.effects(agent: agent, event: event, payload: AgentHookPayload(payload), table: .standard, context: context)
    }

    @Test func eachAgentsOwnCasesRefineTheTable() {
        let working = AgentHookEffect.status(.active, blink: true)
        let finished = AgentHookEffect.status(.completed, autoReset: true)
        let cases: [(String, String, String?, AgentHookContext, [AgentHookEffect])] = [
            ("claude", "post-tool-use", #"{"agent_id":"a1"}"#, AgentHookContext(), [.status(.active, blink: true, ifIdle: true)]),
            ("claude", "stop", #"{"hook_event_name":"Stop"}"#, AgentHookContext(ancestorAgent: "grok"), []),
            ("claude", "stop", #"{"hook_event_name":"Stop","background_tasks":[{"type":"shell","status":"running"}]}"#, AgentHookContext(), [working]),
            ("claude", "stop", #"{"hook_event_name":"Stop","background_tasks":[{"type":"shell","status":"running"}]}"#,
             AgentHookContext(env: ["AGTERM_CLAUDE_IGNORE_SHELLS": "1"]), [finished]),
            ("claude", "stop", #"{"hookEventName":"Stop"}"#, AgentHookContext(), []),
            ("copilot", "agent-stop", #"{"agentId":"s"}"#, AgentHookContext(), []),
            ("copilot", "session-end", #"{"reason":"complete"}"#, AgentHookContext(), []),
            ("grok", "stop", #"{"hook_event_name":"Stop"}"#, AgentHookContext(), []),
            ("grok", "notification", #"{"hookEventName":"Notification","message":"done"}"#, AgentHookContext(), []),
            ("grok", "notification", #"{"hookEventName":"Notification","notificationType":"permission_prompt"}"#, AgentHookContext(),
             [.status(.blocked)]),
            ("cursor", "stop", #"{"status":"completed"}"#, AgentHookContext(ancestorAgent: "grok"), []),
            ("cursor", "stop", #"{"status":"aborted"}"#, AgentHookContext(), [.cursorStopped, .status(.idle), .infoClear]),
            ("cursor", "before-submit-prompt", #"{"prompt":"fix\nthe build"}"#, AgentHookContext(),
             [.renameIfAutomatic("Cursor: fix the build", prefix: "Cursor: ")]),
            ("cursor", "before-submit-prompt", #"{"prompt":"fix"}"#, AgentHookContext(cursorStops: true),
             [working, .renameIfAutomatic("Cursor: fix", prefix: "Cursor: ")]),
            ("cursor", "post-tool-use", "{}", AgentHookContext(), []),
            ("agy", "stop", #"{"fullyIdle":false}"#, AgentHookContext(), [working]),
            ("agy", "pre-invocation", #"{"lastUserInput":""}"#, AgentHookContext(), [.status(.active, blink: true, ifIdle: true)]),
            ("agy", "status-line", #"{"tool_confirmation_pending":true}"#, AgentHookContext(), [.agyMarker(.pending), .status(.blocked)]),
            ("agy", "status-line", #"{"agent_state":"working"}"#, AgentHookContext(agyMarker: .pending),
             [.agyMarker(.resumed), working]),
            ("agy", "status-line", #"{"agent_state":"working"}"#, AgentHookContext(), []),
            ("codex", "user-prompt-submit", #"{"transcript_path":null}"#, AgentHookContext(), []),
            ("codex", "stop", #"{"last_assistant_message":"Should I push it?"}"#, AgentHookContext(), [.codexForget, .status(.blocked)]),
            ("codex", "permission-request", #"{"agent_id":"sub"}"#, AgentHookContext(), [.codexWatch(clearsTo: .completed)]),
            ("codex", "pre-tool-use", "{}", AgentHookContext(codexTurn: .watched(clearsTo: .active)), [working]),
            ("my-agent", "finished", nil, AgentHookContext(), []),
        ]
        for (agent, event, payload, context, expected) in cases {
            #expect(effects(agent, event, payload, context) == expected, "\(agent) \(event) \(payload ?? "")")
        }
        let mine = AgentHookTable.standard.overlaid(with: AgentHooksConf.parse("cursor post-tool-use active").lines)
        #expect(AgentHookRules.effects(agent: "cursor", event: "post-tool-use", payload: nil, table: mine, context: AgentHookContext())
            == [.status(.active)])
    }

    @Test func aQuestionIsProseEndingInAQuestionMark() {
        #expect(AgentHookRules.isQuestion("Done. Want me to open a PR?"))
        #expect(AgentHookRules.isQuestion("Which one (a or b)?)"))
        #expect(!AgentHookRules.isQuestion("Press \"? for shortcuts\" to see keys."))
        #expect(!AgentHookRules.isQuestion("Run `ls -la ?` to list."))
        #expect(!AgentHookRules.isQuestion("```\nwhat?\n```\nDone."))
        #expect(!AgentHookRules.isQuestion("````\n```\nstill code?\n````\nDone."))
        #expect(AgentHookRules.isQuestion("~~~\ncode\n~~~\nShall I continue?"))
    }

    @Test func aSecondAgentAboveTheHookMakesItAWorkers() {
        let processes = [
            AgentHookProcess(pid: 9, parent: 1, executable: "agterm.exe"),
            AgentHookProcess(pid: 10, parent: 9, executable: "pwsh.exe"),
            AgentHookProcess(pid: 11, parent: 10, executable: "node.exe"),
            AgentHookProcess(pid: 12, parent: 11, executable: "claude.exe"),
            AgentHookProcess(pid: 13, parent: 12, executable: "bash.exe"),
            AgentHookProcess(pid: 14, parent: 13, executable: "codex.exe"),
            AgentHookProcess(pid: 15, parent: 14, executable: "cmd.exe"),
        ]
        let lines = [11: #""C:\nodejs\node.exe" C:\npm\node_modules\@anthropic-ai\claude-code\cli.js"#]
        // node running claude.exe's npm shim and claude.exe itself are one run of the same agent
        #expect(AgentHookLineage.walk(from: 13, processes: processes) { lines[$0] } == AgentHookLineage(nearest: "claude", isWorker: false))
        #expect(AgentHookLineage.walk(from: 15, processes: processes) { lines[$0] } == AgentHookLineage(nearest: "codex", isWorker: true))
        #expect(AgentHookLineage.walk(from: 99, processes: processes) { _ in nil } == AgentHookLineage(nearest: nil, isWorker: false))
    }
}

@MainActor
struct AgentHookEngineTests {
    private final class Host {
        var screens: [String] = []
        var sent: [ControlRequest] = []

        func send(_ request: ControlRequest) -> ControlResponse {
            sent.append(request)
            guard request.cmd == .sessionText else { return ControlResponse(ok: true) }
            let screen = screens.count > 1 ? screens.removeFirst() : screens.first ?? ""
            return ControlResponse(ok: true, result: ControlResult(text: screen))
        }

        var statuses: [String] { sent.filter { $0.cmd == .sessionStatus }.compactMap(\.args?.status) }
    }

    private func hook(_ event: String, _ payload: String = "{}") -> ControlRequest {
        var args = ControlArgs()
        args.agentHook = ControlAgentHook(agent: "codex", event: event, payload: payload,
                                          env: ["AGTERM_PANE": "left", "AGTERM_CODEX_WATCH_MAX_CHECKS": "6"])
        return ControlRequest(cmd: .agentHook, target: "S1", args: args)
    }

    @Test func codexWatcherBlocksOnTheApprovalDialogAndReturnsToWorkWhenItCloses() async {
        let host = Host()
        let engine = AgentHookEngine(configFile: nil, lineage: nil)
        engine.sleep = { _ in await Task.yield() }
        host.screens = ["working", "Allow command? press enter to confirm", "Allow command? press enter to confirm", "working", "working"]
        _ = await engine.handle(hook("user-prompt-submit")) { host.send($0) }
        for _ in 0..<50 { await Task.yield() }
        #expect(host.statuses == ["active", "blocked", "active"])
    }

    @Test func stopEndsTheWatcherBeforeItCanRepaintTheFinishedTurn() async {
        let host = Host()
        let engine = AgentHookEngine(configFile: nil, lineage: nil)
        engine.sleep = { _ in await Task.yield() }
        host.screens = ["Allow command? press enter to confirm"]
        _ = await engine.handle(hook("permission-request")) { host.send($0) }
        _ = await engine.handle(hook("stop")) { host.send($0) }
        for _ in 0..<50 { await Task.yield() }
        #expect(host.statuses.last == "completed")
    }

    @Test func aWorkersHookChangesNothing() async {
        let host = Host()
        let engine = AgentHookEngine(configFile: nil, lineage: { _ in AgentHookLineage(nearest: "codex", isWorker: true) })
        var request = hook("stop")
        request.args?.agentHook?.ppid = 42
        _ = await engine.handle(request) { host.send($0) }
        #expect(host.sent.isEmpty)
    }
}
