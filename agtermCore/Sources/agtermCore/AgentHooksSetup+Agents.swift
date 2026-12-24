import Foundation

/// The GitHub Copilot CLI and Antigravity CLI hooks, upstream's `AgentHooksInstall.Copilot` and `.Agy` with the
/// PowerShell adapters: the same events, actions, timeout and ownership rules, written only where the agent's
/// config folder exists. A file or block holding anything agterm did not write is left alone and reported.
extension AgentHooksSetup {
    static let copilotActions: Set<String> = ["work", "ask", "stop", "end"]
    static let agyActions: Set<String> = ["invocation", "ask", "stop"]
    /// agyHook is the named hook agterm owns in agy's `hooks.json`.
    public static let agyHook = "agterm-status"

    /// copilotFolder is Copilot's config folder, `COPILOT_HOME` or `~/.copilot`.
    public static func copilotFolder(home: URL, copilotHome: URL?) -> URL { copilotHome ?? home.appendingPathComponent(".copilot") }

    /// agyFolder is the config folder agy reads, fixed beneath the home.
    public static func agyFolder(home: URL) -> URL { home.appendingPathComponent(".gemini/config") }

    /// copilotHooks is agterm's own file in Copilot's `hooks` folder, written over `existing` only while every hook in it
    /// runs this adapter. Copilot runs a hook's `powershell` command on Windows.
    public static func copilotHooks(existing: String?, folder: String, form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        func handler(_ name: String, _ action: String, matcher: String? = nil) -> [[String: Any]] {
            let line = entry(form, folder: folder, agent: "copilot", event: event(name), script: copilotScript, arguments: action, powerShell: true)
            var handler: [String: Any] = ["type": "command", "powershell": line, "timeoutSec": timeout]
            handler["matcher"] = matcher
            return [handler]
        }
        let wanted: [String: Any] = ["version": 1, "hooks": [
            "userPromptSubmitted": handler("userPromptSubmitted", "work"),
            "postToolUse": handler("postToolUse", "work"),
            "postToolUseFailure": handler("postToolUseFailure", "work"),
            "notification": handler("notification", "ask", matcher: "permission_prompt"),
            "agentStop": handler("agentStop", "stop"),
            "sessionEnd": handler("sessionEnd", "end"),
        ]]
        guard let text = json(wanted) else { return .failure(Refusal(message: "the hooks file could not be written")) }
        guard let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .success((text, true)) }
        guard let root = object(existing) else { return .failure(Refusal(message: "agterm-status.json is not a JSON object")) }
        if json(root) == text { return .success((existing, false)) }
        let foreign = Refusal(message: "agterm-status.json holds hooks agterm did not write")
        guard Set(root.keys).isSubset(of: ["version", "hooks"]), let hooks = root["hooks"] as? [String: Any] else { return .failure(foreign) }
        let keys: Set<String> = ["type", "powershell", "command", "timeoutSec", "matcher"]
        for value in hooks.values {
            guard let handlers = value as? [[String: Any]], !handlers.isEmpty else { return .failure(foreign) }
            for handler in handlers {
                let lines = ["powershell", "command"].compactMap { handler[$0] as? String }
                guard Set(handler.keys).isSubset(of: keys), !lines.isEmpty,
                      lines.allSatisfy({ isOurs($0, agent: "copilot", script: copilotScript, actions: copilotActions) }) else {
                    return .failure(foreign)
                }
            }
        }
        return .success((text, true))
    }

    /// agyHooks merges agterm's named hook into agy's `hooks.json`, keeping every other named hook. PreInvocation is the
    /// turn's work, PreToolUse on a prompt tool its prompt, Stop its end. A block holding any other command is the user's.
    public static func agyHooks(existing: String?, folder: String, form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        func handler(_ name: String, _ action: String) -> [String: Any] {
            ["type": "command", "command": entry(form, folder: folder, agent: "agy", event: event(name), script: agyScript, arguments: action),
             "timeout": timeout]
        }
        let block: [String: Any] = [
            "PreInvocation": [handler("PreInvocation", "invocation")],
            "PreToolUse": [["matcher": "ask_question|ask_permission", "hooks": [handler("PreToolUse", "ask")]]],
            "Stop": [handler("Stop", "stop")],
        ]
        var root: [String: Any] = [:]
        if let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = object(existing) else { return .failure(Refusal(message: "hooks.json is not a JSON object")) }
            root = parsed
        }
        if let current = root[agyHook] {
            if json([agyHook: current]) == json([agyHook: block]) { return .success((existing ?? "", false)) }
            let commands = (current as? [String: Any]).flatMap(agyCommands) ?? []
            guard !commands.isEmpty, commands.allSatisfy({ isOurs($0, agent: "agy", script: agyScript, actions: agyActions) }) else {
                return .failure(Refusal(message: "hooks.json's \(agyHook) hook is not agterm's"))
            }
        }
        root[agyHook] = block
        guard let text = json(root) else { return .failure(Refusal(message: "hooks.json could not be written")) }
        return .success((text, true))
    }

    /// isAdapter is whether `line` is exactly what `command` writes for `script` with one of `actions`, from any folder,
    /// so a command with anything added to it is the user's.
    static func isAdapter(_ line: String, script: String, actions: Set<String>) -> Bool {
        let prefix = command(folder: "", script: "", arguments: "").components(separatedBy: "\"").first ?? ""
        guard line.hasPrefix(prefix), let space = line.lastIndex(of: " "), actions.contains(String(line[line.index(after: space)...])) else {
            return false
        }
        let quoted = line[line.index(line.startIndex, offsetBy: prefix.count)..<space]
        guard quoted.count > 2, quoted.first == "\"", quoted.last == "\"" else { return false }
        let path = quoted.dropFirst().dropLast()
        return !path.contains("\"") && path.split(separator: "/").last.map(String.init) == script
    }

    // every handler's command in a named hook, flat events and matcher groups alike; nil for a shape agterm never writes
    private static func agyCommands(_ block: [String: Any]) -> [String]? {
        var commands: [String] = []
        for value in block.values {
            guard let entries = value as? [[String: Any]] else { return nil }
            for entry in entries {
                guard let handlers = entry["hooks"].map({ $0 as? [[String: Any]] }) ?? [entry] else { return nil }
                for handler in handlers {
                    guard let line = handler["command"] as? String else { return nil }
                    commands.append(line)
                }
            }
        }
        return commands
    }

    static func object(_ text: String) -> [String: Any]? {
        text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }

    static func json(_ value: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(data: data, encoding: .utf8).map { $0 + "\n" }
    }
}

/// agy's status line, upstream's `AgentHooksInstall.Agy.mergeStatusLine` without its wrapping: agy runs one status line
/// command and sends it `tool_confirmation_pending` while an approval dialog is open, the one sign of that dialog.
extension AgentHooksSetup {
    /// agySettings is the file agy keeps its own settings in, `statusLine` among them.
    public static func agySettings(home: URL) -> URL { home.appendingPathComponent(".gemini/antigravity-cli/settings.json") }

    /// agyStatusLine sets agy's `statusLine` to the adapter, keeping every other setting. A user's own status line is
    /// left alone: a Windows command line cannot carry it through `-File` as the Mac's quoted argument does.
    public static func agyStatusLine(existing: String?, folder: String, form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        let adapter = entry(form, folder: folder, agent: "agy", event: "status-line", script: agyScript, arguments: "statusline")
        var root: [String: Any] = [:]
        if let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = object(existing) else { return .failure(Refusal(message: "settings.json is not a JSON object")) }
            root = parsed
        }
        var line: [String: Any] = ["type": "command", "command": adapter, "stack_with_default": true]
        if let current = root["statusLine"] {
            guard var mine = current as? [String: Any], let command = mine["command"] as? String,
                  isOurs(command, agent: "agy", script: agyScript, actions: ["statusline"]) else {
                return .failure(Refusal(message: "settings.json has its own status line, so approval prompts show as working"))
            }
            if command == adapter { return .success((existing ?? "", false)) }
            mine["command"] = adapter
            line = mine
        }
        root["statusLine"] = line
        guard let text = json(root) else { return .failure(Refusal(message: "settings.json could not be written")) }
        return .success((text, true))
    }

    // a user's own status line is reported, not retried: the install stays complete
    static func agyStatusLineInstall(home: URL, scriptFolder: String, form: Form = .adapter, complete: inout Bool) -> String {
        let file = agySettings(home: home)
        let existing = try? String(contentsOf: file, encoding: .utf8)
        if existing == nil, FileManager.default.fileExists(atPath: file.path) {
            return "Antigravity CLI: settings.json is unreadable, so approval prompts show as working."
        }
        switch agyStatusLine(existing: existing, folder: scriptFolder, form: form) {
        case .failure(let refusal): return "Antigravity CLI: \(refusal.message)."
        case .success(let merged):
            do { try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) } catch {
                complete = false
                return "Antigravity CLI: \(file.deletingLastPathComponent().path) could not be made, left alone."
            }
            return write(merged, existing: existing, to: file, name: "Antigravity CLI status line", complete: &complete)
        }
    }
}
