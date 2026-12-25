import Foundation

/// AgentHookProcess is one row of the process table the worker check walks.
public struct AgentHookProcess: Sendable, Equatable {
    public let pid: Int
    public let parent: Int
    public let executable: String

    public init(pid: Int, parent: Int, executable: String) {
        self.pid = pid
        self.parent = parent
        self.executable = executable
    }
}

/// AgentHookLineage is what the hook's ancestors say: the nearest agent, and whether a second agent sits above it,
/// which makes the hook a worker's (`claude -p` from a tool call, a Codex reviewer) that inherited the pane's variables.
public struct AgentHookLineage: Sendable, Equatable {
    public let nearest: String?
    public let isWorker: Bool

    /// agents are the CLIs the macOS adapters count, the shell integration's `AGTERM_AGENT_RE`.
    static let agents: Set<String> = ["claude", "codex", "agy", "copilot", "kimi", "opencode", "pi", "gemini", "cursor-agent",
                                      "aider", "crush", "goose", "grok"]
    static let hosts: Set<String> = ["node", "bun", "deno", "python", "python3"]

    /// walk climbs from `ppid`, the hook's parent, to agterm, counting a run of one agent once. A node- or bun-hosted CLI
    /// is named by its package folder, so only those rows pay for a command line. An unreadable table answers "not a
    /// worker", since a false silence has no symptom.
    public static func walk(from ppid: Int, processes: [AgentHookProcess], commandLine: (Int) -> String?) -> AgentHookLineage {
        let table = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
        var nearest: String?, previous: String?, count = 0
        var id = ppid
        for _ in 0..<12 {
            guard let process = table[id] else { break }
            let program = Self.stem(process.executable)
            if let name = agentName(stem: program, commandLine: { commandLine(process.pid) }) {
                if name != previous { count += 1 }
                nearest = nearest ?? name
                previous = name
            } else {
                previous = nil
            }
            if count > 1 { return AgentHookLineage(nearest: nearest, isWorker: true) }
            if program == "agterm" || process.parent == process.pid { break }
            id = process.parent
        }
        return AgentHookLineage(nearest: nearest, isWorker: false)
    }

    static func stem(_ executable: String) -> String {
        let name = executable.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? executable
        return (name.lowercased().hasSuffix(".exe") ? String(name.dropLast(4)) : name).lowercased()
    }

    static func agentName(stem: String, commandLine: () -> String?) -> String? {
        if agents.contains(stem) { return stem }
        guard hosts.contains(stem), let line = commandLine() else { return nil }
        let path = line.replacingOccurrences(of: "\\", with: "/")
        if path.contains("/@anthropic-ai/claude-code/") { return "claude" }
        if path.contains("/@openai/codex/") { return "codex" }
        if path.contains("/@github/copilot/") { return "copilot" }
        // `node "C:\...\cursor-agent\index.js"`: the script after the host names the agent
        let words = line.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count > 1 else { return nil }
        let script = Self.stem(String(words[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        let hosted = script.split(separator: ".").first.map(String.init) ?? script
        return agents.contains(hosted) ? hosted : nil
    }
}

/// AgentHookEngine serves `agent.hook` for agterm-win and the Windows agterm-server: it reads `agent_hooks.conf`, runs
/// `AgentHookRules`, and carries the effects out as the host's own control requests, so a server window's session gets
/// them as it gets an agtermctl call. It keeps the per-pane state the PowerShell adapters kept in temp files, and runs
/// Codex's approval watcher as a task instead of a process that had to outlive the agent's job.
@MainActor
public final class AgentHookEngine {
    public typealias Send = @MainActor (ControlRequest) async -> ControlResponse

    private let configFile: (() -> URL)?
    private let lineage: ((Int) -> AgentHookLineage?)?
    /// sleep waits between watcher checks; tests replace it.
    var sleep: @Sendable (Double) async -> Void = { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    /// onDiagnostics hears the file's diagnostics each time it is read again.
    public var onDiagnostics: (([KeymapDiagnostic]) -> Void)?
    public private(set) var diagnostics: [KeymapDiagnostic] = []

    private var cached: (path: URL, stamp: Date?, table: AgentHookTable)?
    private var codexTurns: [String: AgentHookCodexTurn] = [:]
    private var watchers: [String: (generation: Int, task: Task<Void, Never>)] = [:]
    private var generation = 0
    private var agyMarkers: [String: AgentHookAgyMarker] = [:]
    private var cursorStops: Set<String> = []

    /// `configFile` nil uses the built-in table alone; `lineage` nil (off Windows) never finds a worker.
    public init(configFile: (() -> URL)?, lineage: ((Int) -> AgentHookLineage?)?) {
        self.configFile = configFile
        self.lineage = lineage
    }

    public func handle(_ request: ControlRequest, send: @escaping Send) async -> ControlResponse {
        guard let hook = request.args?.agentHook else { return ControlResponse(ok: false, error: "agent.hook requires an agent and an event") }
        guard let session = request.target, !session.isEmpty else { return ControlResponse(ok: false, error: "agent.hook requires a target") }
        let env = hook.env ?? [:]
        let ancestors = hook.ppid.flatMap { lineage?($0) }
        if ancestors?.isWorker == true { return ControlResponse(ok: true, result: ControlResult(count: 0)) }
        let place = Place(session: session, pane: env["AGTERM_PANE"].flatMap { StatusPane(controlName: $0) == nil ? nil : $0 },
                          paneID: env["AGTERM_PANE_ID"].flatMap { $0.isEmpty ? nil : $0 },
                          key: session + "-" + (env["AGTERM_PANE_ID"] ?? env["AGTERM_PANE"] ?? "left"))
        let context = AgentHookContext(env: env, codexTurn: codexTurns[place.key] ?? .none, agyMarker: agyMarkers[place.key] ?? .none,
                                       ancestorAgent: ancestors?.nearest, cursorStops: cursorStops.contains(place.key))
        let effects = AgentHookRules.effects(agent: hook.agent, event: hook.event, payload: AgentHookPayload(hook.payload),
                                             table: table(), context: context)
        for effect in effects { await apply(effect, at: place, env: env, send: send) }
        return ControlResponse(ok: true, result: ControlResult(count: effects.count))
    }

    struct Place {
        let session: String
        let pane: String?
        /// paneID follows the pane when it moves to another slot, which `pane`, fixed at the shell's start, does not.
        let paneID: String?
        let key: String
    }

    /// table is the built-in table with the file's lines over it, read again when the file changed.
    @discardableResult public func table() -> AgentHookTable {
        guard let path = configFile?() else { return .standard }
        let stamp = (try? FileManager.default.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date
        if let cached, cached.path == path, cached.stamp == stamp { return cached.table }
        let parsed = AgentHooksConf.parse((try? String(contentsOf: path, encoding: .utf8)) ?? "")
        let table = AgentHookTable.standard.overlaid(with: parsed.lines)
        cached = (path, stamp, table)
        diagnostics = parsed.diagnostics
        onDiagnostics?(parsed.diagnostics)
        return table
    }

    private func apply(_ effect: AgentHookEffect, at place: Place, env: [String: String], send: @escaping Send) async {
        switch effect {
        case .status(let state, let blink, let autoReset, let ifIdle):
            await setStatus(state, blink: blink, autoReset: autoReset, ifIdle: ifIdle, at: place, send: send)
        case .renameIfAutomatic(let name, let prefix):
            guard let node = await sessionNode(place.session, send: send), let current = node["name"] as? String else { return }
            func leaf(_ path: String) -> String {
                path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? "/"
            }
            let cwd = (node["cwd"] as? String).flatMap { $0.isEmpty ? nil : leaf($0) } ?? "~"
            let automatic = [node["title"] as? String, cwd, (node["splitCwd"] as? String).map(leaf)]
                .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard current.hasPrefix(prefix) || automatic.contains(current) else { return }
            var args = ControlArgs()
            args.name = name
            _ = await send(ControlRequest(cmd: .sessionRename, target: place.session, args: args))
        case .info(let text, let hideAfter):
            var args = ControlArgs()
            args.mode = "set"
            args.text = text
            args.hideAfter = hideAfter
            _ = await send(ControlRequest(cmd: .sessionInfo, target: place.session, args: args))
        case .infoClear:
            var args = ControlArgs()
            args.mode = "clear"
            _ = await send(ControlRequest(cmd: .sessionInfo, target: place.session, args: args))
        case .codexWatch(let clearsTo):
            startWatch(at: place, clearsTo: clearsTo, env: env, send: send)
        case .codexForget:
            watchers.removeValue(forKey: place.key)?.task.cancel()
            codexTurns[place.key] = nil
        case .agyMarker(let marker):
            agyMarkers[place.key] = marker == .none ? nil : marker
        case .cursorStopped:
            cursorStops.insert(place.key)
        }
    }

    private func setStatus(_ state: AgentStatus, blink: Bool = false, autoReset: Bool = false, ifIdle: Bool = false, at place: Place,
                           send: Send) async {
        var args = ControlArgs()
        args.status = state.rawValue
        args.blink = blink ? true : nil
        args.autoReset = autoReset ? true : nil
        args.ifIdle = ifIdle ? true : nil
        args.pane = place.pane
        args.paneID = place.paneID
        _ = await send(ControlRequest(cmd: .sessionStatus, target: place.session, args: args))
    }

    /// sessionNode is the session's node in the tree as JSON, the current window's first and then each window's.
    private func sessionNode(_ session: String, send: Send) async -> [String: Any]? {
        func find(_ tree: ControlTree?) -> [String: Any]? {
            guard let tree, let data = try? JSONEncoder().encode(tree), let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
            var pending: [Any] = [root]
            while let node = pending.popLast() {
                if let list = node as? [Any] { pending += list; continue }
                guard let object = node as? [String: Any] else { continue }
                if (object["id"] as? String)?.caseInsensitiveCompare(session) == .orderedSame, object["name"] != nil { return object }
                pending += object.values
            }
            return nil
        }
        if let node = find(await send(ControlRequest(cmd: .tree)).result?.tree) { return node }
        for window in await send(ControlRequest(cmd: .windowList)).result?.windows ?? [] {
            var args = ControlArgs()
            args.window = window.id
            if let node = find(await send(ControlRequest(cmd: .tree, args: args)).result?.tree) { return node }
        }
        return nil
    }

    // One watcher per pane reads the footer for Codex's approval dialog: blocked once it shows, then active (or
    // completed, for a subagent's prompt with no main turn) once it closes, since a denied request fires no later hook.
    private func startWatch(at place: Place, clearsTo: AgentStatus, env: [String: String], send: @escaping Send) {
        watchers[place.key]?.task.cancel()
        generation += 1
        let mine = generation
        codexTurns[place.key] = .watched(clearsTo: clearsTo)
        let maxChecks = env["AGTERM_CODEX_WATCH_MAX_CHECKS"].flatMap { Int($0) }.map { max($0, 0) } ?? 5400
        let interval = env["AGTERM_CODEX_WATCH_INTERVAL"].flatMap { Double($0) }.map { max($0, 0) } ?? 2
        let task = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.watch(at: place, generation: mine, clearsTo: clearsTo, maxChecks: maxChecks, interval: interval, send: send)
        }
        watchers[place.key] = (mine, task)
    }

    private func watch(at place: Place, generation mine: Int, clearsTo: AgentStatus, maxChecks: Int, interval: Double,
                       send: Send) async {
        func current() -> Bool { !Task.isCancelled && watchers[place.key]?.generation == mine }
        var visible = false
        var check = 0
        while check < maxChecks, current() {
            guard let screen = await footer(at: place, lines: nil, send: send) else { break }
            guard current() else { return }
            if AgentHookRules.codexPromptVisible(screen) {
                if !visible {
                    await setStatus(.blocked, at: place, send: send)
                    visible = true
                    // a prompt that opens near the end of the watch gets a full one, or it would stay blocked once answered
                    check = 0
                }
            } else if visible, let tail = await footer(at: place, lines: 12, send: send) {
                // a scrolled pane hides an open prompt, so the end of the buffer confirms it closed
                guard current() else { return }
                if !AgentHookRules.codexPromptVisible(tail) {
                    if clearsTo == .completed {
                        await setStatus(.completed, autoReset: true, at: place, send: send)
                    } else {
                        await setStatus(.active, blink: true, at: place, send: send)
                    }
                    visible = false
                }
            }
            check += 1
            if check < maxChecks, interval > 0 { await sleep(interval) }
        }
        guard current() else { return }
        watchers[place.key] = nil
        codexTurns[place.key] = clearsTo == .completed ? nil : .unwatched
    }

    /// footer is the pane's last 12 lines in lower case, nil when they cannot be read; `lines` reads the end of the
    /// buffer instead of the screen.
    private func footer(at place: Place, lines: Int?, send: Send) async -> String? {
        var args = ControlArgs()
        args.pane = place.pane
        args.paneID = place.paneID
        args.lines = lines
        let response = await send(ControlRequest(cmd: .sessionText, target: place.session, args: args))
        guard response.ok, let text = response.result?.text else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(12).joined(separator: "\n").lowercased()
    }
}
