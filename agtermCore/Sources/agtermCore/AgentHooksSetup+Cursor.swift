import Foundation

/// Cursor's hooks (Grok Build's Agents Window): agterm's entries merged into the shared `~/.cursor/hooks.json`, keeping
/// every other hook, written only where `~/.cursor` exists. Temporary: Cursor support goes around 2027-06 (#395), so it
/// stays in this file, its adapter and its skill target.
extension AgentHooksSetup {
    public static let cursorScript = "agterm-cursor-status.ps1"
    public static let cursorPosixScript = "agterm-cursor-status.sh"
    // `work` stays an action so a reinstall replaces the `beforeSubmitPrompt` entry an earlier build wrote with it
    static let cursorActions: Set<String> = ["prompt", "work", "thought", "stop", "end"]
    static let cursorEvents: [(event: String, action: String)] = [
        ("beforeSubmitPrompt", "prompt"), ("postToolUse", "work"), ("afterAgentThought", "thought"), ("stop", "stop"), ("sessionEnd", "end"),
    ]

    public static func cursorFolder(home: URL) -> URL { home.appendingPathComponent(".cursor") }

    /// cursorHooks replaces agterm's entries in each event's list and keeps the user's around them. A file that is not
    /// Cursor's `{"version": 1, "hooks": {…}}` shape is refused.
    public static func cursorHooks(existing: String?, folder: String, posix: Bool = false,
                                   form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        let script = posix ? cursorPosixScript : cursorScript
        var root: [String: Any] = ["version": 1]
        if let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = object(existing) else { return .failure(Refusal(message: "hooks.json is not a JSON object")) }
            root = parsed
        }
        let refusal = Refusal(message: "hooks.json has a hooks value agterm does not understand")
        var hooks: [String: Any] = [:]
        if let value = root["hooks"] {
            guard let object = value as? [String: Any] else { return .failure(refusal) }
            hooks = object
        }
        for (event, action) in cursorEvents {
            guard let entries = (hooks[event] ?? [[String: Any]]()) as? [[String: Any]] else { return .failure(refusal) }
            let kept = entries.filter { entry in
                !((entry["command"] as? String).map {
                    isAdapter($0, script: script, actions: cursorActions, posix: posix) || (!posix && isHook($0, agent: "cursor"))
                } ?? false)
            }
            let line = posix ? adapterCommand(folder: folder, script: script, action: action, posix: true)
                : entry(form, folder: folder, agent: "cursor", event: Self.event(event), script: script, arguments: action, powerShell: true)
            hooks[event] = kept + [["command": line, "timeout": timeout]]
        }
        root["hooks"] = hooks
        if root["version"] == nil { root["version"] = 1 }
        guard let text = json(root) else { return .failure(Refusal(message: "hooks.json could not be written")) }
        if let existing, let current = object(existing), json(current) == text { return .success((existing, false)) }
        return .success((text, true))
    }
}
