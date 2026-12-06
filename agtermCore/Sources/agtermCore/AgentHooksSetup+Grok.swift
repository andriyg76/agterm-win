import Foundation

/// Grok Build's terminal UI hooks: agterm's own file in `~/.grok/hooks`, in Claude Code's shape, written only where
/// `~/.grok` exists and only over a file whose every hook runs this adapter.
extension AgentHooksSetup {
    public static let grokScript = "agterm-grok-status.ps1"
    static let grokActions: Set<String> = ["work", "notify", "stop", "end"]

    public static func grokFolder(home: URL) -> URL { home.appendingPathComponent(".grok") }

    public static func grokHooks(existing: String?, folder: String) -> Result<(text: String, changed: Bool), Refusal> {
        func group(_ action: String) -> [[String: Any]] {
            [["hooks": [["type": "command", "command": command(folder: folder, script: grokScript, arguments: action), "timeout": timeout]]]]
        }
        let wanted: [String: Any] = ["hooks": [
            "UserPromptSubmit": group("work"),
            "PostToolUse": group("work"),
            "PostToolUseFailure": group("work"),
            "Notification": group("notify"),
            "Stop": group("stop"),
            "SessionEnd": group("end"),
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
                          isAdapter(line, script: grokScript, actions: grokActions) else { return .failure(foreign) }
                }
            }
        }
        return .success((text, true))
    }
}
