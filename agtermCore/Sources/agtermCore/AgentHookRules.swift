import Foundation

/// AgentHookEffect is one thing an agent event does to its session; `AgentHookEngine` carries it out.
public enum AgentHookEffect: Equatable, Sendable {
    case status(AgentStatus, blink: Bool = false, autoReset: Bool = false, ifIdle: Bool = false)
    /// renameIfAutomatic names the session this, only while its name is automatic or one this rule gave it.
    case renameIfAutomatic(String, prefix: String)
    case info(String, hideAfter: Double)
    case infoClear
    /// codexWatch starts the pane's approval watcher, replacing any running one; it ends at `clearsTo`.
    case codexWatch(clearsTo: AgentStatus)
    /// codexForget ends the watcher and forgets the turn.
    case codexForget
    case agyMarker(AgentHookAgyMarker)
    /// cursorStopped records that this pane's Cursor sends `stop`, so its working status ends with the turn.
    case cursorStopped
}

/// AgentHookCodexTurn is what agterm knows of a pane's Codex turn: none recorded, one with no watcher, or one watched.
public enum AgentHookCodexTurn: Equatable, Sendable {
    case none
    case unwatched
    case watched(clearsTo: AgentStatus)
}

/// AgentHookAgyMarker is agy's tool-confirmation state between its status-line calls.
public enum AgentHookAgyMarker: Equatable, Sendable {
    case none, pending, resumed
}

/// AgentHookContext is what the rules read besides the event: the agent's `AGTERM_*` variables, the pane's state kept
/// between events, and the nearest agent among the hook's ancestors.
public struct AgentHookContext: Sendable {
    public var env: [String: String]
    public var codexTurn: AgentHookCodexTurn
    public var agyMarker: AgentHookAgyMarker
    public var ancestorAgent: String?
    public var cursorStops: Bool

    public init(env: [String: String] = [:], codexTurn: AgentHookCodexTurn = .none, agyMarker: AgentHookAgyMarker = .none,
                ancestorAgent: String? = nil, cursorStops: Bool = false) {
        self.env = env
        self.codexTurn = codexTurn
        self.agyMarker = agyMarker
        self.ancestorAgent = ancestorAgent
        self.cursorStops = cursorStops
    }
}

/// AgentHookPayload is a hook's stdin, parsed once; an empty or unparseable body is nil, as the PowerShell adapters read it.
public struct AgentHookPayload {
    let object: [String: Any]

    public init?(_ text: String?) {
        guard let data = text?.data(using: .utf8), !data.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        self.object = object
    }

    func has(_ key: String) -> Bool { object[key] != nil }
    func isNull(_ key: String) -> Bool { object[key] is NSNull }
    func string(_ key: String) -> String? { object[key] as? String }
    /// truthy is PowerShell's truth for a field the adapters tested bare: present, not null, and not "" or false.
    func truthy(_ key: String) -> Bool {
        switch object[key] {
        case nil, is NSNull: false
        case let text as String: !text.isEmpty
        case let number as NSNumber: number.boolValue
        default: true
        }
    }
    func bool(_ key: String) -> Bool? { object[key] as? Bool }
    func array(_ key: String) -> [[String: Any]] { object[key] as? [[String: Any]] ?? [] }
}

/// AgentHookRules turns one event into effects: the table's outcome, then the cases each agent needs beyond it, ported
/// from agterm-win's PowerShell adapters. A worker (a second agent above the hook) is filtered out before this.
public enum AgentHookRules {
    public static func effects(agent: String, event: String, payload: AgentHookPayload?, table: AgentHookTable,
                               context: AgentHookContext) -> [AgentHookEffect] {
        let base = table.outcome(agent: agent, event: event) ?? .ignore
        switch agent.lowercased() {
        case "claude": return claude(event.lowercased(), base, payload, context)
        case "codex": return codex(event.lowercased(), base, payload, context)
        case "copilot": return copilot(event.lowercased(), base, payload)
        case "agy": return agy(event.lowercased(), base, payload, context)
        case "grok": return grok(event.lowercased(), base, payload)
        case "cursor": return cursor(event.lowercased(), base, payload, context, userLine: table.isUserLine(agent: agent, event: event))
        default: return status(base).map { [$0] } ?? []
        }
    }

    static func status(_ outcome: AgentHookOutcome, ifIdle: Bool = false) -> AgentHookEffect? {
        guard case .status(let state, let blink, let autoReset) = outcome else { return nil }
        return .status(state, blink: blink, autoReset: autoReset, ifIdle: ifIdle && state == .active)
    }

    // Grok runs Claude's hooks too (camelCase payloads, or Grok above the hook); a subagent only marks an idle session; Stop while a
    // background task runs is still work.
    private static func claude(_ event: String, _ base: AgentHookOutcome, _ payload: AgentHookPayload?,
                               _ context: AgentHookContext) -> [AgentHookEffect] {
        if payload?.has("hookEventName") == true || context.ancestorAgent == "grok" { return [] }
        var outcome = base
        if case .status(.completed, _, _) = base, payload?.string("hook_event_name") == "Stop", payload?.truthy("agent_id") != true {
            var holding: Set<String> = ["subagent", "workflow"]
            if context.env["AGTERM_CLAUDE_IGNORE_SHELLS"] != "1" { holding.insert("shell") }
            let running = payload?.array("background_tasks").contains {
                ($0["status"] as? String) == "running" && holding.contains($0["type"] as? String ?? "")
            } ?? false
            if running { outcome = .status(.active, blink: true) }
        }
        return status(outcome, ifIdle: payload?.truthy("agent_id") == true).map { [$0] } ?? []
    }

    private static func copilot(_ event: String, _ base: AgentHookOutcome, _ payload: AgentHookPayload?) -> [AgentHookEffect] {
        let subagent = payload?.truthy("agentId") == true
        if event == "agent-stop", subagent { return [] }
        if event == "session-end", subagent || payload?.string("reason") == "complete" { return [] }
        return status(base, ifIdle: subagent).map { [$0] } ?? []
    }

    // Claude's payloads reach Grok's hooks as well, snake_case; only a permission notification blocks.
    private static func grok(_ event: String, _ base: AgentHookOutcome, _ payload: AgentHookPayload?) -> [AgentHookEffect] {
        if let payload, !payload.has("hookEventName") { return [] }
        if event == "notification" {
            let kind = ["notificationType", "type", "message"].map { payload?.string($0) ?? "" }.joined(separator: " ")
            guard kind.range(of: "permission|approv", options: [.regularExpression, .caseInsensitive]) != nil else { return [] }
        }
        return status(base).map { [$0] } ?? []
    }

    static let cursorPrefix = "Cursor: "

    // Grok reads Cursor's hooks: a camelCase payload, or Grok above the hook, is Grok's own event. Cursor's command-line
    // agent (2026.12.23) sends no `stop`, so a built-in working status waits for the pane's first `stop`, or it never ends.
    private static func cursor(_ event: String, _ base: AgentHookOutcome, _ payload: AgentHookPayload?,
                               _ context: AgentHookContext, userLine: Bool) -> [AgentHookEffect] {
        if payload?.has("hookEventName") == true || context.ancestorAgent == "grok" { return [] }
        var base = base
        if case .status(.active, _, _) = base, !context.cursorStops, !userLine { base = .ignore }
        var effects: [AgentHookEffect] = event == "stop" && !context.cursorStops ? [.cursorStopped] : []
        switch event {
        case "before-submit-prompt":
            effects += status(base).map { [$0] } ?? []
            let prompt = oneLine(payload?.string("prompt") ?? "", limit: 48)
            if !prompt.isEmpty { effects.append(.renameIfAutomatic(cursorPrefix + prompt, prefix: cursorPrefix)) }
        case "after-agent-thought":
            effects += status(base).map { [$0] } ?? []
            let text = oneLine(payload?.string("text") ?? "", limit: 120)
            if !text.isEmpty { effects.append(.info(text, hideAfter: 120)) }
        case "stop":
            let done = payload == nil || payload?.string("status") == "completed"
            effects += status(done ? base : .status(.idle)).map { [$0] } ?? []
            effects.append(.infoClear)
        case "session-end":
            effects += status(base).map { [$0] } ?? []
            effects.append(.infoClear)
        default:
            effects += status(base).map { [$0] } ?? []
        }
        return effects
    }

    // agy's child agents run with an empty lastUserInput; its status line reports a pending tool confirmation, which no
    // hook does.
    private static func agy(_ event: String, _ base: AgentHookOutcome, _ payload: AgentHookPayload?,
                            _ context: AgentHookContext) -> [AgentHookEffect] {
        let marker = context.agyMarker
        if event == "status-line" {
            if payload?.bool("tool_confirmation_pending") == true {
                return marker == .pending ? [] : [.agyMarker(.pending), .status(.blocked)]
            }
            let state = payload?.string("agent_state")
            if state == "working" || state == "tool_use" {
                return marker == .pending ? [.agyMarker(.resumed), .status(.active, blink: true)] : []
            }
            guard marker == .pending || (marker == .resumed && state == "idle") else { return [] }
            return [.agyMarker(.none), .status(.idle)]
        }
        let child = payload?.string("lastUserInput") == ""
        var outcome = base
        if event == "stop" {
            if payload?.bool("fullyIdle") == false, context.env["AGTERM_AGY_IGNORE_BACKGROUND"] != "1" {
                outcome = .status(.active, blink: true)
            }
            if child, marker == .pending { return [] }
        }
        var effects: [AgentHookEffect] = []
        if (!child || event == "stop"), event != "pre-tool-use", marker != .none { effects.append(.agyMarker(.none)) }
        effects += status(outcome, ifIdle: child).map { [$0] } ?? []
        return effects
    }

    // Codex fires PermissionRequest before Auto Review decides whether a person must approve, so a watcher reads the
    // footer for the dialog instead; Stop checks the last message for a question.
    private static func codex(_ event: String, _ base: AgentHookOutcome, _ payload: AgentHookPayload?,
                              _ context: AgentHookContext) -> [AgentHookEffect] {
        // a subagent never sets the pane's status (upstream #1350), but its approval prompt is still watched for
        if payload?.truthy("agent_id") == true {
            guard event == "permission-request" else { return [] }
            switch context.codexTurn {
            case .none: return [.codexWatch(clearsTo: .completed)]
            case .unwatched: return [.codexWatch(clearsTo: .active)]
            case .watched: return []
            }
        }
        // the memory consolidation thread reaches the working hooks but never a Stop; its transcript_path is null
        let working: Set<String> = ["session-start", "user-prompt-submit", "pre-tool-use", "post-tool-use"]
        if working.contains(event), payload?.isNull("transcript_path") == true { return [] }
        let own = status(base).map { [$0] } ?? []
        switch event {
        case "session-start":
            // a compaction in the middle of a turn keeps its status and watcher
            if payload?.string("source") == "compact" { return [] }
            return [.codexForget] + own
        case "user-prompt-submit":
            return [.codexWatch(clearsTo: .active)] + own
        case "pre-tool-use", "post-tool-use":
            // a structured question fires no permission request, so a turn that lost its watcher gets one here
            switch context.codexTurn {
            case .watched(clearsTo: .active): return own
            default: return [.codexWatch(clearsTo: .active)] + own
            }
        case "permission-request":
            return [.codexWatch(clearsTo: .active)] + own
        case "stop":
            if let message = payload?.string("last_assistant_message"), isQuestion(message) {
                return [.codexForget, .status(.blocked)]
            }
            return [.codexForget] + own
        default:
            return own
        }
    }

    /// codexPromptPhrases are the footer lines of Codex's approval and question dialogs, in lower case.
    static let codexPromptPhrases = ["press enter to confirm", "enter to submit answer", "enter to submit all", "allow command?"]

    static func codexPromptVisible(_ footer: String) -> Bool { codexPromptPhrases.contains { footer.contains($0) } }

    /// isQuestion is whether prose outside code asks something: a `?` ending a word, not one opening quoted text
    /// (`"? for shortcuts"`). A fence closes only at a bare fence of its own character at least as long.
    static func isQuestion(_ message: String) -> Bool {
        var prose: [Substring] = []
        var fence = ""
        for line in message.split(separator: "\n", omittingEmptySubsequences: false) {
            if let match = firstMatch(#"^\s*(`{3,}|~{3,})(.*)$"#, in: String(line)) {
                let mark = match[0], rest = match[1]
                if fence.isEmpty {
                    if mark.first == "~" || !rest.contains("`") { fence = mark; continue }
                } else if mark.hasPrefix(fence), rest.allSatisfy(\.isWhitespace) {
                    fence = ""
                    continue
                }
            }
            if fence.isEmpty { prose.append(line) }
        }
        var text = replace(#"`[^`]*`"#, in: prose.joined(separator: "\n"), with: "code")
        let open = "[\"'\u{201C}\u{2018}(\\[*_]+"
        let close = "[\\]\"')*_!\u{2019}\u{201D}]*"
        text = replace("(?m)(^|\\s)(" + open + ")\\?", in: text, with: "$1$2")
        return firstMatch("[^\\s]\\?" + close + "(\\s|$)", in: text) != nil
    }

    /// oneLine is `text` as one line agterm accepts: control characters become spaces, runs of space collapse, and
    /// past `limit` characters it is cut and ends in an ellipsis.
    static func oneLine(_ text: String, limit: Int) -> String {
        let spaced = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}" ? " " : $0
        }))
        let line = spaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        return line.prefix(limit).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<max(match.numberOfRanges, 1)).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
