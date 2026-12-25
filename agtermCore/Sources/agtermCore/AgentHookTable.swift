import Foundation

/// AgentHookOutcome is what one agent event sets by itself, before that agent's own rules refine it (`AgentHookRules`).
public enum AgentHookOutcome: Equatable, Sendable {
    case status(AgentStatus, blink: Bool = false, autoReset: Bool = false)
    case ignore
}

/// AgentHookTable is the simple half of the hook rules: an agent and its event, as the installer writes them after
/// `agtermctl agent-hook`, mapped to a status. `agent_hooks.conf` lines override the built-in rows and may add any agent.
public struct AgentHookTable: Equatable, Sendable {
    public struct Key: Hashable, Sendable {
        public let agent: String
        public let event: String

        public init(agent: String, event: String) {
            self.agent = agent.lowercased()
            self.event = event.lowercased()
        }
    }

    public private(set) var outcomes: [Key: AgentHookOutcome]
    /// userKeys are the rows an `agent_hooks.conf` line set.
    public private(set) var userKeys: Set<Key> = []

    public init(_ rows: [(agent: String, event: String, outcome: AgentHookOutcome)]) {
        outcomes = Dictionary(rows.map { (Key(agent: $0.agent, event: $0.event), $0.outcome) }) { _, last in last }
    }

    public func outcome(agent: String, event: String) -> AgentHookOutcome? { outcomes[Key(agent: agent, event: event)] }

    /// overlaid is this table with `lines` over it, a line replacing the row of its agent and event.
    public func overlaid(with lines: [AgentHookLine]) -> AgentHookTable {
        var table = self
        for line in lines {
            table.outcomes[line.key] = line.outcome
            table.userKeys.insert(line.key)
        }
        return table
    }

    public func isUserLine(agent: String, event: String) -> Bool { userKeys.contains(Key(agent: agent, event: event)) }

    private static let working = AgentHookOutcome.status(.active, blink: true)
    private static let finished = AgentHookOutcome.status(.completed, autoReset: true)

    /// builtIn is every agent agterm-win installs hooks for, with each event named as the agent's config names it, in
    /// kebab case. The order is the starter file's.
    public static let builtIn: [(agent: String, event: String, outcome: AgentHookOutcome)] = [
        ("claude", "user-prompt-submit", working), ("claude", "post-tool-use", working), ("claude", "stop", finished),
        ("claude", "interrupt", .status(.idle)), ("claude", "permission-request", .status(.blocked)),
        ("claude", "notification", .status(.blocked)),
        ("codex", "session-start", .status(.idle)), ("codex", "user-prompt-submit", working), ("codex", "pre-tool-use", working),
        ("codex", "post-tool-use", working), ("codex", "permission-request", .ignore), ("codex", "stop", finished),
        ("copilot", "user-prompt-submitted", working), ("copilot", "post-tool-use", working),
        ("copilot", "post-tool-use-failure", working), ("copilot", "notification", .status(.blocked)),
        ("copilot", "agent-stop", finished), ("copilot", "session-end", .status(.idle)),
        ("agy", "pre-invocation", working), ("agy", "pre-tool-use", .status(.blocked)), ("agy", "stop", finished),
        ("agy", "status-line", .ignore),
        ("grok", "user-prompt-submit", working), ("grok", "post-tool-use", working), ("grok", "post-tool-use-failure", working),
        ("grok", "notification", .status(.blocked)), ("grok", "stop", finished), ("grok", "session-end", .status(.idle)),
        ("cursor", "before-submit-prompt", working), ("cursor", "post-tool-use", working), ("cursor", "after-agent-thought", .ignore),
        ("cursor", "stop", finished), ("cursor", "session-end", .status(.idle)),
    ]

    public static let standard = AgentHookTable(builtIn)
}

/// AgentHookLine is one `agent_hooks.conf` line: `<agent> <event> <status> [--blink] [--auto-reset]`.
public struct AgentHookLine: Equatable, Sendable {
    public let key: AgentHookTable.Key
    public let outcome: AgentHookOutcome
    public let line: Int
}

/// AgentHooksConf is `agent_hooks.conf`: its parser, the starter written from the built-in table, and the rule that
/// an update rewrites the file only while it is still that starter.
public enum AgentHooksConf {
    /// parse skips blank lines and `#` comments, as `parseHooksConf` does; a malformed or repeated line is diagnosed and
    /// skipped without stopping later lines.
    public static func parse(_ text: String) -> (lines: [AgentHookLine], diagnostics: [KeymapDiagnostic]) {
        var lines: [AgentHookLine] = []
        var seen: Set<AgentHookTable.Key> = []
        var diagnostics: [KeymapDiagnostic] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for (index, rawLine) in normalized.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 3 else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "expected <agent> <event> <status>"))
                continue
            }
            if let bad = words[0...1].first(where: { !isName($0) }) {
                diagnostics.append(KeymapDiagnostic(line: number, message: "'\(bad)' is not an agent or event name"))
                continue
            }
            let parsed: AgentHookOutcome
            switch outcome(words[2...]) {
            case .failure(let rejection):
                diagnostics.append(KeymapDiagnostic(line: number, message: rejection.message))
                continue
            case .success(let outcome): parsed = outcome
            }
            let key = AgentHookTable.Key(agent: words[0], event: words[1])
            guard seen.insert(key).inserted else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "'\(words[0]) \(words[1])' is already defined; line skipped"))
                continue
            }
            lines.append(AgentHookLine(key: key, outcome: parsed, line: number))
        }
        return (lines, diagnostics)
    }

    private static func isName(_ word: String) -> Bool {
        !word.isEmpty && !word.hasPrefix("-") && word.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) }
    }

    private static func outcome(_ words: ArraySlice<String>) -> Result<AgentHookOutcome, Rejection> {
        let status = words.first!.lowercased()
        var blink = false, autoReset = false
        for flag in words.dropFirst() {
            switch flag {
            case "--blink": blink = true
            case "--auto-reset": autoReset = true
            default: return .failure(Rejection(message: "unknown flag '\(flag)' (--blink, --auto-reset)"))
            }
        }
        if status == "ignore" {
            return blink || autoReset ? .failure(Rejection(message: "ignore takes no flags")) : .success(.ignore)
        }
        guard let state = AgentStatus(rawValue: status) else {
            return .failure(Rejection(message: "unknown status '\(status)' (active, blocked, completed, idle, ignore)"))
        }
        return .success(.status(state, blink: blink, autoReset: autoReset))
    }

    struct Rejection: Error { let message: String }

    /// line is `outcome` written as the file takes it.
    static func text(_ outcome: AgentHookOutcome) -> String {
        guard case .status(let state, let blink, let autoReset) = outcome else { return "ignore" }
        return ([state.rawValue] + (blink ? ["--blink"] : []) + (autoReset ? ["--auto-reset"] : [])).joined(separator: " ")
    }

    /// starter is the file written when there is none: every built-in row, commented, then a last line holding the
    /// hash of everything above it, which tells an untouched starter from an edited file.
    public static var starter: String {
        let agentWidth = AgentHookTable.builtIn.map(\.agent.count).max()! + 1
        let eventWidth = AgentHookTable.builtIn.map(\.event.count).max()! + 1
        let rows = AgentHookTable.builtIn.map { row in
            "# \(row.agent.padding(toLength: agentWidth, withPad: " ", startingAt: 0))"
                + "\(row.event.padding(toLength: eventWidth, withPad: " ", startingAt: 0))\(text(row.outcome))"
        }.joined(separator: "\n")
        let body = """
        # agterm agent hooks: what each agent hook event sets on its session. An agent's hook runs
        # `agtermctl agent-hook <agent> <event>`; agterm looks the pair up here, then in its built-in table,
        # which the commented lines below repeat. Uncomment and edit a line to change it; a saved change
        # applies from the next agent event. Blank lines and lines starting with `#` are ignored.
        #
        #   <agent> <event> <status> [--blink] [--auto-reset]
        #
        # Statuses: active, blocked, completed, idle, and ignore, which sets nothing. --blink makes the
        # glyph blink; --auto-reset clears the status once you visit the session. Any agent and event name
        # is allowed, so an agent of your own reports with `agtermctl agent-hook my-agent finished` and a line
        # `my-agent finished completed --auto-reset`.
        # Not in this file: the rules for subagents, background tasks, a question in the agent's last
        # message, Codex's approval prompt and agy's status line, which refine these statuses in agterm.
        # Cursor's built-in working status waits for its first `stop` in the pane, since its command-line
        # agent sends none; a cursor line you uncomment applies at once.
        # A line with an error is skipped and the rest apply. An update rewrites this file while it is
        # unchanged; once you edit it, it stays yours.
        #
        \(rows)

        """
        return body + templateMark + hash(body) + "\n"
    }

    private static let templateMark = "# starter "

    /// isUntouchedStarter is whether `text` is a starter some version wrote, unedited: its last line's hash matches the
    /// text above it.
    public static func isUntouchedStarter(_ text: String) -> Bool {
        let trimmed = text.hasSuffix("\n") ? String(text.dropLast()) : text
        guard let cut = trimmed.range(of: "\n" + templateMark, options: .backwards) else { return false }
        let body = String(trimmed[..<cut.lowerBound]) + "\n"
        return String(trimmed[cut.upperBound...]) == hash(body)
    }

    /// ensure writes the starter at `path` when there is no file, and replaces an untouched older starter; an edited
    /// file is left alone. It reports whether it wrote.
    @discardableResult
    public static func ensure(at path: URL) -> Bool {
        let current = starter
        if let existing = try? String(contentsOf: path, encoding: .utf8) {
            guard existing != current, isUntouchedStarter(existing) else { return false }
        } else if FileManager.default.fileExists(atPath: path.path) {
            return false
        }
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? Data(current.utf8).write(to: path, options: .atomic)) != nil
    }

    /// hash is FNV-1a over the UTF-8 bytes, a mark of the exact text rather than a security check.
    static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}
