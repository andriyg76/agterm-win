import ArgumentParser
import Dispatch
import Foundation
import agtermCore

/// A tool call the model can read and correct: a refused request, a usage error, a denied confirmation.
struct McpToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// The tools `agtermctl mcp` serves. Each builds the CLI command's argv and parses it, so validation and
/// error text stay the CLI's own.
/// `@unchecked Sendable`: the HTTP transport calls tools from a thread per connection, and `allowedAll` is the only
/// state they share, behind `lock`.
final class McpTools: @unchecked Sendable {
    struct Effects {
        let send: (ControlRequest) throws -> SocketReply
        let sleep: (TimeInterval) -> Void
        /// Monotonic seconds.
        let now: () -> TimeInterval
        let log: (String) -> Void
    }

    static let maxWait: Double = 3600
    static let runQuiet: TimeInterval = 1
    static let runPoll: TimeInterval = 0.2

    private let effects: Effects
    private let window: String?
    private let confirm: Bool
    /// Set by the confirmation's "Allow all", for the rest of this server's run.
    private var allowedAll = false
    private let lock = NSLock()

    init(effects: Effects, window: String?, confirm: Bool) {
        self.effects = effects
        self.window = window
        self.confirm = confirm
    }

    var all: [McpTool] {
        [version, listSessions, readPane, waitStatus, notify, typeIntoPane, runCommand]
    }

    // MARK: - read

    private var version: McpTool {
        McpTool(name: "version",
                description: "The version of the agterm app serving the control socket, its platform and launch "
                    + "profiles, as JSON.",
                inputSchema: Self.schema([:]), access: .read) { [self] _ in
            try request(parse(Version.self, [])).line
        }
    }

    private var listSessions: McpTool {
        McpTool(name: "list_sessions",
                description: "List agterm's windows, workspaces and sessions with their ids, titles, working "
                    + "directories, foreground programs and agent status, as JSON.",
                inputSchema: Self.schema([:]), access: .read) { [self] _ in
            try request(parse(Tree.self, windowArgs([]))).line
        }
    }

    private var readPane: McpTool {
        McpTool(name: "read_pane",
                description: "Read a session's terminal text as plain text: the last `lines` lines (default 100) of "
                    + "screen and scrollback, or only the visible screen with `screen: true`.",
                inputSchema: Self.schema([
                    "target": Self.targetProperty,
                    "pane": Self.paneProperty,
                    "lines": .object(["type": .string("integer"), "minimum": .int(1)]),
                    "screen": .object(["type": .string("boolean")]),
                ]), access: .read) { [self] args in
            var argv = Self.common(args)
            if args["screen"] != .bool(true) { argv += ["--lines", String(args["lines"]?.int ?? 100)] }
            return try request(parse(Session.Text.self, windowArgs(argv))).response.result?.text ?? ""
        }
    }

    private var waitStatus: McpTool {
        McpTool(name: "wait_status",
                description: "Wait until a session's agent status is one of `until` (idle, active, completed, blocked). "
                    + "Answers the status reached, `closed` when the session closed, or `timed out`.",
                inputSchema: Self.schema([
                    "target": Self.targetProperty,
                    "until": .object(["type": .string("array"), "items": .object([
                        "type": .string("string"), "enum": .array(AgentStatus.allCases.map { .string($0.rawValue) }),
                    ])]),
                    "timeout": .object(["type": .string("number"), "description": .string("Seconds, default 300, at most 3600.")]),
                ], required: ["until"]), access: .read) { [self] args in
            let timeout = min(args["timeout"]?.double ?? 300, Self.maxWait)
            var argv = ["--target", args["target"]?.string ?? "active", "--timeout", String(timeout)]
            for status in args["until"]?.array ?? [] { argv += ["--until", status.string ?? ""] }
            let wait = try parse(Session.Wait.self, argv)
            let dependencies = SessionWaitDependencies(send: { try self.effects.send($0).response },
                                                       sleep: effects.sleep, now: effects.now)
            switch try wait.wait(dependencies: dependencies) {
            case .matched(_, let status): return status.rawValue
            case .closed: return "closed"
            case .timedOut: return "timed out"
            }
        }
    }

    private var notify: McpTool {
        McpTool(name: "notify",
                description: "Post a desktop notification from a session, marking it unseen in the sidebar.",
                inputSchema: Self.schema([
                    "body": .object(["type": .string("string")]),
                    "title": .object(["type": .string("string")]),
                    "target": Self.targetProperty,
                ], required: ["body"]), access: .notify) { [self] args in
            var argv = [args["body"]?.string ?? "", "--target", args["target"]?.string ?? "active"]
            if let title = args["title"]?.string { argv += ["--title", title] }
            let reply = try request(parse(Notify.self, windowArgs(argv)))
            return reply.response.result?.text ?? "posted"
        }
    }

    // MARK: - input

    private var typeIntoPane: McpTool {
        McpTool(name: "type_into_pane",
                description: "Type text into a session's pane as keystrokes; a trailing newline presses Return. "
                    + "The user confirms each call unless they allowed all.",
                inputSchema: Self.schema([
                    "text": .object(["type": .string("string")]),
                    "target": Self.targetProperty,
                    "pane": Self.paneProperty,
                ], required: ["text"]), access: .input) { [self] args in
            let text = args["text"]?.string ?? ""
            let command = try parse(Session.TypeText.self, windowArgs([text] + Self.common(args)))
            try approve("type into", target: command.target.target, text: text)
            _ = try request(command)
            return "typed"
        }
    }

    private var runCommand: McpTool {
        McpTool(name: "run_command",
                description: "Run a shell command line in a session's pane and return the pane's last lines once its "
                    + "output has been quiet for a second, or when `timeout` seconds (default 30) pass. For a long job, "
                    + "read_pane or wait_status afterwards. The user confirms each call unless they allowed all.",
                inputSchema: Self.schema([
                    "command": .object(["type": .string("string")]),
                    "target": Self.targetProperty,
                    "pane": Self.paneProperty,
                    "timeout": .object(["type": .string("number")]),
                ], required: ["command"]), access: .input) { [self] args in
            let line = args["command"]?.string ?? ""
            guard !line.contains("\n"), !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw McpToolError("command must be one non-empty line")
            }
            let type = try parse(Session.TypeText.self, windowArgs([line + "\n"] + Self.common(args)))
            let read = try parse(Session.Text.self, windowArgs(Self.common(args) + ["--lines", "200"]))
            try approve("run", target: type.target.target, text: line)
            _ = try request(type)
            return try settle(read, timeout: min(args["timeout"]?.double ?? 30, Self.maxWait))
        }
    }

    /// Polls the pane until two reads `runQuiet` apart agree, so output still arriving is not cut off.
    private func settle(_ read: Session.Text, timeout: TimeInterval) throws -> String {
        let deadline = effects.now() + timeout
        var last = try request(read).response.result?.text ?? ""
        var quietSince = effects.now()
        while effects.now() < deadline {
            effects.sleep(Self.runPoll)
            let text = try request(read).response.result?.text ?? ""
            if text != last {
                last = text
                quietSince = effects.now()
            } else if effects.now() - quietSince >= Self.runQuiet {
                break
            }
        }
        return last
    }

    private func approve(_ verb: String, target: String, text: String) throws {
        let action = "\(verb) \(target): \(text.debugDescription)"
        guard confirm, !lock.withLock({ allowedAll }) else { return effects.log(confirm ? "allowed all, \(action)" : "unconfirmed, \(action)") }
        let preview = text.count > 400 ? String(text.prefix(400)) + "…" : text
        let ask = try parse(Ask.Open.self, windowArgs([
            "An agent asks to \(verb) this session", "--message", preview, "--target", target,
            "--button", "allow=Allow", "--button", "all=Allow all", "--button", "deny=Deny",
            "--default", "deny", "--cancel", "deny", "--timeout", "120",
        ]))
        var answer: ControlAskResult?
        do {
            try ask.execute(send: effects.send, sleep: effects.sleep,
                            output: { answer = try? JSONDecoder().decode(ControlAskResult.self, from: Data($0.utf8)) },
                            errorOutput: { _ in })
        } catch {
            answer = nil
        }
        switch answer?.id {
        case "allow": effects.log("allowed, \(action)")
        case "all":
            lock.withLock { allowedAll = true }
            effects.log("allowed all, \(action)")
        default:
            effects.log("denied, \(action)")
            throw McpToolError("the user denied this")
        }
    }

    // MARK: - plumbing

    private func request<C: RequestCommand>(_ command: C) throws -> SocketReply {
        let reply = try effects.send(command.makeRequest())
        guard reply.response.ok else { throw McpToolError(reply.response.error ?? "request failed") }
        return reply
    }

    /// `parse` throws ArgumentParser errors whose description is empty; `fullMessage` is the CLI's text.
    private func parse<C: ParsableCommand>(_ type: C.Type, _ argv: [String]) throws -> C {
        do {
            return try type.parse(argv)
        } catch {
            throw McpToolError(type.fullMessage(for: error))
        }
    }

    private func windowArgs(_ argv: [String]) -> [String] {
        window.map { argv + ["--window", $0] } ?? argv
    }

    private static func common(_ args: McpJSON) -> [String] {
        var argv = ["--target", args["target"]?.string ?? "active"]
        if let pane = args["pane"]?.string { argv += ["--pane", pane] }
        return argv
    }

    private static let targetProperty: McpJSON = .object([
        "type": .string("string"),
        "description": .string("Session id or unique prefix from list_sessions, or `active` (default)."),
    ])

    private static let paneProperty: McpJSON = .object([
        "type": .string("string"), "enum": .array(["left", "right", "scratch"].map { .string($0) }),
        "description": .string("Split pane or the scratch shell; omit for the primary pane."),
    ])

    private static func schema(_ properties: [String: McpJSON], required: [String] = []) -> McpJSON {
        var schema: [String: McpJSON] = ["type": .string("object"), "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        return .object(schema)
    }
}

extension McpTools.Effects {
    /// Each socket call is bounded, so a stalled app fails the tool call instead of hanging the server.
    static func live(socketPath: String, logPath: String) -> Self {
        let client = SocketClient(path: socketPath, callTimeout: 15)
        return Self(send: client.send, sleep: Thread.sleep(forTimeInterval:),
                    now: { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 },
                    log: { line in McpLog.append(line, to: logPath) })
    }
}

enum McpLog {
    static func append(_ line: String, to path: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        guard let handle = FileHandle(forWritingAtPath: path) else {
            FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
