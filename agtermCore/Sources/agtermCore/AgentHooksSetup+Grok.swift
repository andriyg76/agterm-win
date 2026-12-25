import Foundation

/// Grok Build's terminal UI hooks: agterm's own file in `~/.grok/hooks`, in Claude Code's shape, written only where
/// `~/.grok` exists and only over a file whose every hook runs this adapter.
extension AgentHooksSetup {
    public static let grokScript = "agterm-grok-status.ps1"
    public static let grokPosixScript = "agterm-grok-status.sh"
    static let grokActions: Set<String> = ["work", "notify", "stop", "end"]

    public static func grokFolder(home: URL) -> URL { home.appendingPathComponent(".grok") }

    /// grokHooks runs the PowerShell adapter, or with `posix` the shell one agterm-server installs.
    public static func grokHooks(existing: String?, folder: String, posix: Bool = false,
                                 form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        let script = posix ? grokPosixScript : grokScript
        func group(_ name: String, _ action: String) -> [[String: Any]] {
            let line = posix ? adapterCommand(folder: folder, script: script, action: action, posix: true)
                : entry(form, folder: folder, agent: "grok", event: event(name), script: script, arguments: action, powerShell: true)
            return [["hooks": [["type": "command", "command": line, "timeout": timeout]]]]
        }
        let wanted: [String: Any] = ["hooks": [
            "UserPromptSubmit": group("UserPromptSubmit", "work"),
            "PostToolUse": group("PostToolUse", "work"),
            "PostToolUseFailure": group("PostToolUseFailure", "work"),
            "Notification": group("Notification", "notify"),
            "Stop": group("Stop", "stop"),
            "SessionEnd": group("SessionEnd", "end"),
        ]]
        guard let text = json(wanted) else { return .failure(Refusal(message: "the hooks file could not be written")) }
        guard let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .success((text, true)) }
        guard let root = object(existing) else { return .failure(Refusal(message: "agterm-status.json is not a JSON object")) }
        if json(root) == text { return .success((existing, false)) }
        let foreign = Refusal(message: "agterm-status.json holds hooks agterm did not write")
        guard Set(root.keys) == ["hooks"], let hooks = root["hooks"] as? [String: Any] else { return .failure(foreign) }
        for value in hooks.values {
            guard let groups = value as? [[String: Any]], !groups.isEmpty else { return .failure(foreign) }
            for group in groups {
                guard Set(group.keys).isSubset(of: ["hooks", "matcher"]), let handlers = group["hooks"] as? [[String: Any]],
                      !handlers.isEmpty else { return .failure(foreign) }
                for handler in handlers {
                    guard Set(handler.keys).isSubset(of: ["type", "command", "timeout"]), let line = handler["command"] as? String,
                          isAdapter(line, script: script, actions: grokActions, posix: posix) || (!posix && isHook(line, agent: "grok")) else {
                        return .failure(foreign)
                    }
                }
            }
        }
        return .success((text, true))
    }

    /// grokBuildHooks writes Grok Build's terminal UI and Cursor files for adapters in `scriptFolder`, one line each;
    /// agterm-win's install runs the PowerShell adapters, agterm-server's the shell ones (`posix`).
    public static func grokBuildHooks(home: URL, scriptFolder: String, posix: Bool, form: Form = .adapter, complete: inout Bool) -> [String] {
        let grok = grokFolder(home: home), cursor = cursorFolder(home: home)
        return [
            merge(into: grok.appendingPathComponent("hooks/agterm-status.json"), when: grok, name: "Grok Build",
                  complete: &complete) { grokHooks(existing: $0, folder: scriptFolder, posix: posix, form: form) },
            merge(into: cursor.appendingPathComponent("hooks.json"), when: cursor, name: "Cursor",
                  complete: &complete) { cursorHooks(existing: $0, folder: scriptFolder, posix: posix, form: form) },
        ]
    }

    static func adapterCommand(folder: String, script: String, action: String, posix: Bool) -> String {
        posix ? AgentHooksInstall.shellQuote(folder + "/" + script) + " " + action : command(folder: folder, script: script, arguments: action)
    }

    /// isAdapter with `posix` is whether `line` is exactly a quoted path ending in `script` and one of `actions`.
    static func isAdapter(_ line: String, script: String, actions: Set<String>, posix: Bool) -> Bool {
        guard posix else { return isAdapter(line, script: script, actions: actions) }
        guard let space = line.lastIndex(of: " "), actions.contains(String(line[line.index(after: space)...])) else { return false }
        let quoted = String(line[..<space])
        return quoted.hasPrefix("'") && quoted.hasSuffix("/" + script + "'") && quoted.count > script.count + 3
            && AgentHooksInstall.shellQuote(String(quoted.dropFirst().dropLast())) == quoted
    }
}
