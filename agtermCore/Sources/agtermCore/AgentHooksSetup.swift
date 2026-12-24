import Foundation

/// AgentHooksSetup installs agterm-win's PowerShell status adapters, the twins of a Mac's hook scripts, into the same
/// `~/.config/agterm/agent-status`, and wires Claude Code's and Codex's hooks to them with the events a Mac's
/// `AgentHooksInstall` uses. The merges are idempotent, keep everything else in the file, refresh an entry whose script
/// path changed, and leave a file they cannot read as JSON, or a Codex config with hooks of its own, alone.
public enum AgentHooksSetup {
    public struct Refusal: Error, Equatable {
        public let message: String
    }

    public static let claudeScript = "agterm-claude-status.ps1"
    public static let codexScript = "agterm-codex-status.ps1"
    public static let libraryScript = "agterm-status-lib.ps1"
    public static let copilotScript = "agterm-copilot-status.ps1"
    public static let agyScript = "agterm-agy-status.ps1"
    /// claudeQuestionScript is agterm-claude-question.sh's twin behind Claude's AskUserQuestion hook.
    public static let claudeQuestionScript = "agterm-claude-question.ps1"
    static let scripts = ["agterm-agent-status.ps1", claudeScript, codexScript, copilotScript, agyScript, grokScript, cursorScript,
                          claudeQuestionScript, libraryScript, shellIntegrationScript]
    /// timeout is the seconds an agent gives one status hook, upstream's, in place of Claude Code's and Codex's 600.
    static let timeout = AgentHooksInstall.statusHookTimeout
    // the line in the library whose path the install replaces with this build's agtermctl
    static let toolLine = "$AgtermCtl = 'agtermctl' # agterm-win installs its agtermctl path here"

    /// command runs one adapter. Forward slashes, and `powershell.exe` first so the quoted path reads the same in Git
    /// Bash, cmd and PowerShell, where a leading quoted path would need `&`.
    public static func command(folder: String, script: String, arguments: String) -> String {
        let base = folder.replacingOccurrences(of: "\\", with: "/")
        let path = base.hasSuffix("/") ? base + script : base + "/" + script
        return "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"\(path)\" \(arguments)"
    }

    /// stamp is what `installed` records, so a new version or a moved agtermctl installs again.
    public static func stamp(version: String, tool: String) -> String { "\(version)\n\(tool)\n" }

    /// library is the bundled library with `tool` written in, as a Mac's installer bakes its agtermctl path.
    public static func library(_ text: String, tool: String) -> String {
        text.replacingOccurrences(of: toolLine, with: "$AgtermCtl = '\(tool.replacingOccurrences(of: "'", with: "''"))'")
    }

    /// claudeSettings merges the hooks into `~/.claude/settings.json`'s text, nil for no file. `writesInterrupt` false
    /// neither adds nor manages `Interrupt`, as `AgentHooksInstall.mergeClaudeSettings` does.
    public static func claudeSettings(existing: String?, folder: String, writesInterrupt: Bool = false,
                                      form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        var root: [String: Any] = [:]
        if let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let data = existing.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return .failure(Refusal(message: "settings.json is not a JSON object"))
            }
            root = object
        }
        let refusal = Refusal(message: "settings.json has a hooks value agterm does not understand")
        var hooks: [String: Any] = [:]
        if let value = root["hooks"] {
            guard let object = value as? [String: Any] else { return .failure(refusal) }
            hooks = object
        }
        var changed = false
        for hook in AgentHooksInstall.claudeHookStates(writesInterrupt: writesInterrupt) {
            let wanted = entry(form, folder: folder, agent: "claude", event: event(hook.event), script: claudeScript, arguments: hook.state)
            var entries: [[String: Any]] = []
            if let value = hooks[hook.event] {
                guard let list = value as? [[String: Any]] else { return .failure(refusal) }
                entries = list
            }
            // an older install that knew only the adapters added its own entry beside ours, and both would run
            if dropDuplicates(&entries, matcher: hook.matcher, isOurs: { $0.contains(claudeScript) || isHook($0, agent: "claude") }) {
                changed = true
            }
            var found = false
            for index in entries.indices where (entries[index]["matcher"] as? String) == hook.matcher {
                guard var commands = entries[index]["hooks"] as? [[String: Any]] else { continue }
                for slot in commands.indices {
                    guard let line = commands[slot]["command"] as? String, line.contains(claudeScript) || isHook(line, agent: "claude") else {
                        continue
                    }
                    found = true
                    if line != wanted {
                        commands[slot]["command"] = wanted
                        changed = true
                    }
                    // a timeout the user set is kept
                    if commands[slot]["timeout"] == nil {
                        commands[slot]["timeout"] = timeout
                        changed = true
                    }
                }
                entries[index]["hooks"] = commands
            }
            if !found {
                var entry: [String: Any] = ["hooks": [["type": "command", "command": wanted, "timeout": timeout]]]
                if let matcher = hook.matcher { entry["matcher"] = matcher }
                entries.append(entry)
                changed = true
            }
            hooks[hook.event] = entries
        }
        let question = if case .hook(let tool) = form { questionCommand(tool: tool) } else {
            command(folder: folder, script: claudeQuestionScript, arguments: "").trimmingCharacters(in: .whitespaces)
        }
        switch mergeClaudeQuestion(hooks["PreToolUse"], wanted: question) {
        case .none: return .failure(refusal)
        case .some(let merged):
            hooks["PreToolUse"] = merged.entries
            changed = changed || merged.changed
        }
        guard changed else { return .success((existing ?? "", false)) }
        root["hooks"] = hooks
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return .failure(Refusal(message: "settings.json could not be written")) }
        return .success((text + "\n", true))
    }

    // keeps the first of agterm's commands among the entries for `matcher`, dropping an entry the rest leave empty
    private static func dropDuplicates(_ entries: inout [[String: Any]], matcher: String?, isOurs: (String) -> Bool) -> Bool {
        var seen = false, dropped = false
        for index in entries.indices where (entries[index]["matcher"] as? String) == matcher {
            guard var commands = entries[index]["hooks"] as? [[String: Any]] else { continue }
            commands.removeAll { command in
                guard let line = command["command"] as? String, isOurs(line) else { return false }
                if seen { dropped = true }
                defer { seen = true }
                return seen
            }
            entries[index]["hooks"] = commands
        }
        if dropped { entries.removeAll { ($0["hooks"] as? [[String: Any]])?.isEmpty == true } }
        return dropped
    }

    /// mergeClaudeQuestion adds the AskUserQuestion entry, found in either form wherever it sits, or makes it `wanted`;
    /// nil for a `PreToolUse` value that is not a list.
    private static func mergeClaudeQuestion(_ value: Any?, wanted: String) -> (entries: [[String: Any]], changed: Bool)? {
        var entries: [[String: Any]] = []
        if let value {
            guard let list = value as? [[String: Any]] else { return nil }
            entries = list
        }
        var found = false
        var changed = dropDuplicates(&entries, matcher: "AskUserQuestion", isOurs: isQuestion)
        for index in entries.indices {
            guard var commands = entries[index]["hooks"] as? [[String: Any]] else { continue }
            for slot in commands.indices {
                guard let line = commands[slot]["command"] as? String, isQuestion(line) else { continue }
                found = true
                if line != wanted {
                    commands[slot]["command"] = wanted
                    changed = true
                }
            }
            entries[index]["hooks"] = commands
        }
        guard !found else { return (entries, changed) }
        entries.append(["matcher": "AskUserQuestion",
                        "hooks": [["type": "command", "command": wanted, "timeout": AgentHooksInstall.questionHookTimeout]]])
        return (entries, true)
    }

    /// claudeSettingsHoldInterrupt is whether `text` has an `Interrupt` entry running the adapter.
    public static func claudeSettingsHoldInterrupt(_ text: String) -> Bool {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let entries = (root["hooks"] as? [String: Any])?["Interrupt"] as? [[String: Any]] else { return false }
        return entries.contains { entry in
            ((entry["hooks"] as? [[String: Any]]) ?? []).contains { command in
                (command["command"] as? String).map { $0.contains(claudeScript) || isHook($0, agent: "claude") } == true
            }
        }
    }

    /// claudeVersion is `claude --version`'s output through cmd, which finds claude.exe and npm's claude.cmd alike; nil
    /// when it fails or takes over `seconds`.
    public static func claudeVersion(seconds: Double = 10) -> String? {
        output(of: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#, arguments: ["/d", "/c", "claude --version"],
               seconds: seconds)
    }

    /// output is the program at `executable`'s stdout when it exits 0 within `seconds`.
    static func output(of executable: String, arguments: [String], seconds: Double, environment: [String: String]? = nil) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        guard done.wait(timeout: .now() + seconds) == .success else {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }

    public static let codexBegin = "# >>> agterm-win agent-status >>>"
    public static let codexEnd = "# <<< agterm-win agent-status <<<"

    /// codexConfig merges the hooks into `config.toml`'s text, empty for no file. Codex records hook trust under
    /// `[hooks.state…]` tables it appends, which can land inside the block, so a refresh keeps everything from the
    /// first of those on.
    public static func codexConfig(existing: String, folder: String, form: Form = .adapter) -> Result<(text: String, changed: Bool), Refusal> {
        let block = codexBlock(folder: folder, form: form)
        var lines = existing.components(separatedBy: "\n")
        if let begin = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == codexBegin }),
           let end = lines.indices.dropFirst(begin + 1).first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == codexEnd }) {
            let body = lines[(begin + 1)..<end]
            let state = body.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[hooks.state") } ?? end
            lines.replaceSubrange((begin + 1)..<state, with: block + [""])
            let text = lines.joined(separator: "\n")
            return .success((text, text != existing))
        }
        guard let definesHooks = try? AgentHooksInstall.codexConfigDefinesHooks(existing) else {
            return .failure(Refusal(message: "config.toml is invalid TOML, left alone"))
        }
        if definesHooks {
            return .failure(Refusal(message: "config.toml already defines hooks; add agterm's by hand"))
        }
        var text = existing
        if !text.isEmpty {
            if !text.hasSuffix("\n") { text += "\n" }
            text += "\n"
        }
        text += ([codexBegin] + block + ["", codexEnd]).joined(separator: "\n") + "\n"
        guard (try? AgentHooksInstall.codexConfigDefinesHooks(text)) == true else {
            return .failure(Refusal(message: "config.toml cannot be extended with agterm hooks; add agterm's by hand"))
        }
        return .success((text, true))
    }

    private static func codexBlock(folder: String, form: Form) -> [String] {
        Array(AgentHooksInstall.codexHookActions.flatMap { hook in
            let line = entry(form, folder: folder, agent: "codex", event: event(hook.event), script: codexScript, arguments: hook.action,
                             powerShell: true)
                .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return ["[[hooks.\(hook.event)]]", "[[hooks.\(hook.event).hooks]]", "type = \"command\"", "command = \"\(line)\"",
                    "timeout = \(timeout)", ""]
        }.dropLast())
    }
}

extension AgentHooksSetup {
    /// Report is one install's outcome, one line per step for the log.
    public struct Report: Equatable, Sendable {
        public var lines: [String]
        /// installed is whether the stamp now names this version and agtermctl.
        public var installed: Bool
    }

    /// folder is where the adapters go, a Mac's `~/.config/agterm/agent-status`.
    public static func folder(home: URL) -> URL { home.appendingPathComponent(".config/agterm/agent-status") }

    /// stampPath is where the installed version and agtermctl path are recorded, beside the adapters.
    public static func stampPath(home: URL) -> URL { folder(home: home).appendingPathComponent("agterm-win-installed") }

    /// needsInstall is whether `home` lacks this version's hooks: a first run, a new version or a moved agtermctl.
    public static func needsInstall(home: URL, version: String, tool: String) -> Bool {
        (try? String(contentsOf: stampPath(home: home), encoding: .utf8)) != stamp(version: version, tool: tool)
    }

    /// install copies the bundled adapters from `source`, merges the agents' hooks into `home` and records the stamp
    /// once nothing refused, so a refusal is retried at the next launch. Claude's file is written whether or not
    /// Claude is installed yet, as a Mac's is; Codex's, Copilot's, agy's, Grok's and Cursor's only where their config
    /// folder exists. `claudeVersion` is `claude --version`'s output, nil when unread: the `Interrupt` hook is written
    /// only for 2.1.101 or later, and an install without it is retried at the next launch, so upgrading Claude Code adds it.
    /// `shellSource` holds upstream's integration.sh, `source`'s `shell` folder by default; `shells` is `shellIntegration`'s.
    public static func install(home: URL, codexHome: URL?, copilotHome: URL? = nil, source: URL, version: String, tool: String,
                               claudeVersion: String? = nil, shells: Shells = .none, shellSource: URL? = nil) -> Report {
        var lines: [String] = []
        var complete = true
        let target = folder(home: home)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for name in scripts {
                var text = try String(contentsOf: source.appendingPathComponent(name), encoding: .utf8)
                if name == libraryScript { text = library(text, tool: tool) }
                try text.writeAtomically(to: target.appendingPathComponent(name))
            }
            lines.append("adapters installed in \(target.path).")
        } catch {
            return Report(lines: ["adapters: could not install from \(source.path): \(error.localizedDescription)"], installed: false)
        }
        let scriptFolder = target.path
        let read = { (url: URL) in try? String(contentsOf: url, encoding: .utf8) }
        let form = Form.hook(tool: hookTool(tool, existing: [read(home.appendingPathComponent(".claude/settings.json")),
                                                            read((codexHome ?? home.appendingPathComponent(".codex")).appendingPathComponent("config.toml"))],
                                            works: runsAgentHook))
        lines += shellIntegration(home: home, target: target, shellSource: shellSource ?? source.appendingPathComponent("shell"), shells: shells,
                                  complete: &complete)
        let claude = home.appendingPathComponent(".claude/settings.json")
        let existing = try? String(contentsOf: claude, encoding: .utf8)
        if existing == nil, FileManager.default.fileExists(atPath: claude.path) {
            lines.append("Claude Code: settings.json is unreadable, left alone.")
            complete = false
        } else {
            let writesInterrupt = AgentHooksInstall.claudeReadsUnknownHookEvents(versionOutput: claudeVersion)
            switch claudeSettings(existing: existing, folder: scriptFolder, writesInterrupt: writesInterrupt, form: form) {
            case .failure(let refusal):
                lines.append("Claude Code: \(refusal.message), left alone.")
                complete = false
            case .success(let merged):
                lines.append(write(merged, existing: existing, to: claude, name: "Claude Code", complete: &complete))
                if !claudeSettingsHoldInterrupt(merged.changed ? merged.text : existing ?? "") {
                    lines.append("Claude Code: the interrupt hook was not added, since it needs Claude Code 2.1.101 or later on PATH; "
                        + "retried at the next launch.")
                    complete = false
                }
            }
        }
        let codexRoot = codexHome ?? home.appendingPathComponent(".codex")
        if FileManager.default.fileExists(atPath: codexRoot.path) {
            let config = codexRoot.appendingPathComponent("config.toml")
            let text = try? String(contentsOf: config, encoding: .utf8)
            if text == nil, FileManager.default.fileExists(atPath: config.path) {
                lines.append("Codex: config.toml is unreadable, left alone.")
                complete = false
            } else {
                switch codexConfig(existing: text ?? "", folder: scriptFolder, form: form) {
                case .failure(let refusal):
                    lines.append("Codex: \(refusal.message).")
                    complete = false
                case .success(let merged):
                    lines.append(write(merged, existing: text, to: config, name: "Codex", complete: &complete))
                }
            }
        } else {
            lines.append("Codex: not installed (\(codexRoot.path)).")
        }
        let copilot = copilotFolder(home: home, copilotHome: copilotHome)
        lines.append(merge(into: copilot.appendingPathComponent("hooks/agterm-status.json"), when: copilot, name: "Copilot CLI",
                           complete: &complete) { copilotHooks(existing: $0, folder: scriptFolder, form: form) })
        let agy = agyFolder(home: home)
        var agyComplete = true
        // a CLI-only agy reads its config folder but never makes it (#884); the write does
        let agyHome = FileManager.default.fileExists(atPath: agy.path) ? agy : agySettings(home: home).deletingLastPathComponent()
        lines.append(merge(into: agy.appendingPathComponent("hooks.json"), when: agyHome, name: "Antigravity CLI",
                           complete: &agyComplete) { agyHooks(existing: $0, folder: scriptFolder, form: form) })
        complete = complete && agyComplete
        // only agterm's Stop completes the turn after an approval, so the status line goes only beside its hooks
        if agyComplete, FileManager.default.fileExists(atPath: agy.path) {
            lines.append(agyStatusLineInstall(home: home, scriptFolder: scriptFolder, form: form, complete: &complete))
        }
        lines += grokBuildHooks(home: home, scriptFolder: scriptFolder, posix: false, form: form, complete: &complete)
        if complete {
            complete = (try? stamp(version: version, tool: tool).writeAtomically(to: stampPath(home: home))) != nil
        }
        warmUp(tool: tool)
        return Report(lines: lines, installed: complete)
    }

    // merge writes one agent's JSON hooks file while its config folder `when` exists
    static func merge(into file: URL, when folder: URL, name: String, complete: inout Bool,
                              _ build: (String?) -> Result<(text: String, changed: Bool), Refusal>) -> String {
        guard FileManager.default.fileExists(atPath: folder.path) else { return "\(name): not installed (\(folder.path))." }
        let existing = try? String(contentsOf: file, encoding: .utf8)
        if existing == nil, FileManager.default.fileExists(atPath: file.path) {
            complete = false
            return "\(name): \(file.lastPathComponent) is unreadable, left alone."
        }
        switch build(existing) {
        case .failure(let refusal):
            complete = false
            return "\(name): \(refusal.message), left alone."
        case .success(let merged):
            return write(merged, existing: existing, to: file, name: name, complete: &complete)
        }
    }

    // the .bak keeps the file as it was before this write, as a Mac's installer does
    static func write(_ merged: (text: String, changed: Bool), existing: String?, to url: URL, name: String,
                              complete: inout Bool) -> String {
        guard merged.changed else { return "\(name): hooks already installed." }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing { try existing.writeAtomically(to: url.appendingPathExtension("bak")) }
            try merged.text.writeAtomically(to: url)
            return "\(name): hooks installed in \(url.path)."
        } catch {
            complete = false
            return "\(name): could not write \(url.path): \(error.localizedDescription)"
        }
    }
}
