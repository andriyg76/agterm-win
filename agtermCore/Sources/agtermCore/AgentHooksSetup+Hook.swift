import Foundation
#if os(Windows)
import WinSDK
#endif

/// The `agtermctl agent-hook` entries (#893) that replace the PowerShell adapters: the hook only forwards `<agent> <event>`
/// to agterm, which keeps the rules. Every merge takes the adapters' `powershell.exe -File` form as agterm's too, so an
/// install replaces an earlier one's entries in place.
extension AgentHooksSetup {
    /// Form is what an installed entry runs: the adapter scripts, or `tool`'s `agent-hook`.
    public enum Form: Equatable, Sendable {
        case adapter
        case hook(tool: String)
    }

    /// hookCommand is the one place an entry's shape lives: agtermctl, the agent and its event, then the plain status an
    /// agterm predating `agent.hook` sets and the reply an agent reads, base64 so no shell changes it. The agents run a
    /// hook through Git Bash's `bash -c` (Claude), `cmd /s /c` (agy) or `pwsh -Command` (Codex, Copilot, Grok, which also
    /// runs Claude's), and only a bare forward-slash path runs alike in all three: a quoted one is a string to PowerShell
    /// and a syntax error to the others with `&`. A folder with a space takes its 8.3 name; a volume without 8.3 names
    /// gets the quoted path, PowerShell's with `&`.
    public static func hookCommand(tool: String, agent: String, event: String, powerShell: Bool = false,
                                   shortName: (String) -> String? = AgentHooksSetup.shortPathName) -> String {
        var line = invocation(tool, powerShell: powerShell, shortName: shortName) + " agent-hook \(agent) \(event)"
        if let spec = fallback(agent: agent, event: event) { line += " --fallback " + spec }
        if let reply = reply(agent: agent, event: event) { line += " --print " + Data(reply.utf8).base64EncodedString() }
        return line
    }

    /// invocation is how a hook names the program at `path`: bare, or by its 8.3 name, or quoted.
    static func invocation(_ path: String, powerShell: Bool, shortName: (String) -> String? = AgentHooksSetup.shortPathName) -> String {
        let forward = path.replacingOccurrences(of: "\\", with: "/")
        if let bare = [forward, shortName(forward)?.replacingOccurrences(of: "\\", with: "/")].compactMap({ $0 }).first(where: isBare) {
            return bare
        }
        return (powerShell ? "& " : "") + "\"\(forward)\""
    }

    // a path every one of the three shells passes through unchanged
    static func isBare(_ path: String) -> Bool {
        !path.isEmpty && path.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "/:._~-".unicodeScalars.contains($0)) }
    }

    /// shortPathName is `path`'s 8.3 form, nil off Windows or where the volume keeps none.
    public static func shortPathName(_ path: String) -> String? {
        #if os(Windows)
        let native = path.replacingOccurrences(of: "/", with: "\\")
        return native.withCString(encodedAs: UTF16.self) { long in
            var buffer = [UInt16](repeating: 0, count: 1024)
            let count = GetShortPathNameW(long, &buffer, DWORD(buffer.count))
            guard count > 0, Int(count) < buffer.count else { return nil }
            return String(decoding: buffer.prefix(Int(count)), as: UTF16.self)
        }
        #else
        return nil
        #endif
    }

    /// event is an agent's config event name as `agent-hook` passes it: kebab case.
    public static func event(_ name: String) -> String {
        var words = ""
        for character in name {
            if character.isUppercase, !words.isEmpty { words += "-" }
            words += character.lowercased()
        }
        return words
    }

    // the built-in table's own status, for an older agterm; nil where it sets none
    static func fallback(agent: String, event: String) -> String? {
        guard case .status(let state, let blink, let autoReset) = AgentHookTable.standard.outcome(agent: agent, event: event) else { return nil }
        return ([state.rawValue] + (blink ? ["blink"] : []) + (autoReset ? ["auto-reset"] : [])).joined(separator: "+")
    }

    // agy reads a decision on stdout from each of its hooks but the status line
    static func reply(agent: String, event: String) -> String? {
        guard agent == "agy" else { return nil }
        switch event {
        case "pre-tool-use": return #"{"decision":"allow"}"#
        case "stop": return #"{"decision":"stop"}"#
        case "status-line": return nil
        default: return "{}"
        }
    }

    /// entry is `form`'s command for one event: the hook, or the adapter `script` with `arguments`.
    static func entry(_ form: Form, folder: String, agent: String, event: String, script: String, arguments: String,
                      powerShell: Bool = false) -> String {
        switch form {
        case .hook(let tool): hookCommand(tool: tool, agent: agent, event: event, powerShell: powerShell)
        case .adapter: command(folder: folder, script: script, arguments: arguments)
        }
    }

    /// isHook is whether `line` is an `agtermctl agent-hook` entry for `agent`, from any folder, bare, 8.3 or quoted.
    static func isHook(_ line: String, agent: String) -> Bool {
        guard let (_, words) = parts(line) else { return false }
        return words.count >= 3 && words[0] == "agent-hook" && words[1] == agent
    }

    // an entry's agtermctl path and the words after it; nil for a line that does not start with agtermctl
    private static func parts(_ line: String) -> (path: String, words: [Substring])? {
        let body = line.hasPrefix("& ") ? line.dropFirst(2) : Substring(line)
        let path: Substring, rest: Substring
        if body.first == "\"" {
            guard let close = body.dropFirst().firstIndex(of: "\"") else { return nil }
            path = body[body.index(after: body.startIndex)..<close]
            rest = body[body.index(after: close)...]
        } else {
            guard let space = body.firstIndex(of: " ") else { return nil }
            path = body[..<space]
            rest = body[space...]
        }
        guard let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased(), isTool(name) else { return nil }
        return (String(path), rest.split(separator: " "))
    }

    /// hookTool is the agtermctl the hooks run: one an earlier install wrote into Claude's or Codex's hooks while it still
    /// `works` (runs agent-hook: a server rolled back to 0.49.1 leaves an agtermctl that prints an error instead), else `tool`. agterm for Windows and a Windows agterm-server on one PC each install the hooks with their own
    /// agtermctl, and rewriting the other's would make Codex ask for `/hooks` approval again at every turn of the two.
    static func hookTool(_ tool: String, existing texts: [String?], works: (String) -> Bool) -> String {
        // every JSON or TOML basic string, whose escapes for a quote and a backslash are the same
        let literal = try? NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        for text in texts.compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            for match in literal?.matches(in: text, range: range) ?? [] {
                guard let inner = Range(match.range(at: 1), in: text) else { continue }
                let value = text[inner].replacingOccurrences(of: #"\""#, with: "\"").replacingOccurrences(of: #"\\"#, with: #"\"#)
                guard let (path, words) = parts(value), words.first == "agent-hook" else { continue }
                return works(path) ? path : tool
            }
        }
        return tool
    }


    // agtermctl by its own name or its 8.3 one
    static func isTool(_ name: String) -> Bool {
        name == "agtermctl.exe" || name == "agtermctl" || (name.hasPrefix("agterm~") && name.hasSuffix(".exe"))
    }

    /// isOurs is whether `line` runs agterm for `agent`, in either form.
    static func isOurs(_ line: String, agent: String, script: String, actions: Set<String>) -> Bool {
        isAdapter(line, script: script, actions: actions) || isHook(line, agent: agent)
    }

    /// questionCommand is Claude's AskUserQuestion entry in the hook form: agtermctl itself, which keeps its own rules.
    static func questionCommand(tool: String) -> String {
        invocation(tool, powerShell: false) + " agent-question"
    }

    static func isQuestion(_ line: String) -> Bool {
        line.contains(claudeQuestionScript) || (line.hasSuffix(" agent-question") && ["agtermctl", "agterm~"].contains(where: line.lowercased().contains))
    }

    /// runsAgentHook is whether the agtermctl at `path` answers the warm-up call with exit 0, as one with agent-hook always
    /// does; the call warms it up as `warmUp` does. A cold first launch under Defender took 15 s, hence the 45 s bound.
    static func runsAgentHook(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
            && output(of: path, arguments: ["agent-hook", "agterm", "warm-up"], seconds: 45,
                      environment: ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("AGTERM_") }) != nil
    }

    /// warmUp runs `tool` once in the background with no session, so the antivirus scan of a new agtermctl, several
    /// seconds for its size, is not paid by the first real hook, which an agent gives up on after 5.
    static func warmUp(tool: String) {
        let warm = Process()
        warm.executableURL = URL(fileURLWithPath: tool)
        warm.arguments = ["agent-hook", "agterm", "warm-up"]
        warm.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("AGTERM_") }
        warm.standardInput = FileHandle.nullDevice
        warm.standardOutput = FileHandle.nullDevice
        warm.standardError = FileHandle.nullDevice
        try? warm.run()
    }
}
