import Foundation

/// AgentKit is what `agtermctl agent kit` hands an agent that agterm has no installer for, or one refreshing after an
/// upgrade: the skill files, the status contract with its adapters, and a rules snippet. It is read from the files
/// shipped beside the agtermctl that runs it, so on an agterm-server host it is that server's kit. Each part carries a
/// content version, so an agent rewrites only what changed.
public struct AgentKit: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let text: String
    }

    public struct Part: Codable, Equatable, Sendable {
        public let version: String
        /// text is the part's instructions for the agent; files are what it installs.
        public let text: String
        public let files: [File]
    }

    public let version: String
    public let skill: Part
    public let hooks: Part
    public let rules: Part

    public enum Name: String, CaseIterable, Sendable { case skill, hooks, rules }

    public func part(_ name: Name) -> Part {
        switch name {
        case .skill: skill
        case .hooks: hooks
        case .rules: rules
        }
    }

    public struct Missing: Error, Equatable {
        public let searched: [String]
    }

    /// Resources are a host's skill folder and agent-status adapters folder.
    public struct Resources: Equatable, Sendable {
        public let skill: String
        public let adapters: String
    }

    /// candidates are where each host ships the kit, relative to agtermctl's folder: agterm-server's `resources/`,
    /// agterm-win's folders beside the executable, and the Mac bundle's `Contents/Resources`.
    public static func candidates(executableDirectory directory: String) -> [Resources] {
        let base = URL(fileURLWithPath: directory)
        func path(_ relative: String) -> String { base.appendingPathComponent(relative).standardizedFileURL.path }
        return [
            Resources(skill: path("resources/skill/agterm"), adapters: path("resources/agent-status")),
            Resources(skill: path("skill"), adapters: path("agent-status")),
            Resources(skill: path("../Resources/agterm"), adapters: path("../Resources/agent-status")),
        ]
    }

    public static func load(executableDirectory: String) throws -> AgentKit {
        let all = candidates(executableDirectory: executableDirectory)
        guard let found = all.first(where: { FileManager.default.fileExists(atPath: $0.skill + "/SKILL.md") }) else {
            throw Missing(searched: all.map(\.skill))
        }
        return try load(found)
    }

    public static func load(_ resources: Resources) throws -> AgentKit {
        let skill = try files(in: resources.skill)
        let adapters = (try? files(in: resources.adapters)) ?? []
        let skillPart = Part(version: digest(skill.map { $0.path + "\n" + $0.text }), text: skillText, files: skill)
        let hooksPart = Part(version: digest([contract] + adapters.map { $0.path + "\n" + $0.text }), text: contract, files: adapters)
        let rulesPart = Part(version: digest([rules]), text: rules, files: [])
        return AgentKit(version: digest([skillPart.version, hooksPart.version, rulesPart.version]), skill: skillPart, hooks: hooksPart,
                        rules: rulesPart)
    }

    // every regular file under `root`, by its path relative to it, in a stable order
    static func files(in root: String) throws -> [File] {
        let base = URL(fileURLWithPath: root).standardizedFileURL
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw Missing(searched: [root])
        }
        var found: [File] = []
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(base.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
            found.append(File(path: relative.replacingOccurrences(of: "\\", with: "/"), text: text))
        }
        return found.sorted { $0.path < $1.path }
    }

    /// digest is a 64-bit FNV-1a of the parts, as hex: a change marker, not a security check.
    static func digest(_ parts: [String]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: "\u{0}").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    static let skillText = """
        Install these files as a skill named `agterm` in your skills folder (SKILL.md first), replacing an older copy \
        whose SKILL.md carries `<!-- agterm-skill -->`; leave a different `agterm` skill alone.
        """

    static let contract = """
        Report your state to agterm from your hook system, only when AGTERM_SESSION_ID is set:
        - a prompt submitted or a tool finished: `agtermctl session status active --blink`
        - waiting on the user (a permission or approval prompt): `agtermctl session status blocked`
        - the turn ended with a result: `agtermctl session status completed --auto-reset`
        - the turn was aborted or the session ended: `agtermctl session status idle`
        Give each hook a short timeout (5 s) and ignore its failure. A subagent's events must not change the status. \
        The files are agterm's adapters for the agents it knows; reuse one whose events match yours.
        """

    static let rules = """
        This terminal session runs inside agterm. AGTERM_SESSION_ID names it; `agtermctl` controls agterm: sessions, \
        panes, overlays, notifications and agent status. Before using agtermctl, load the `agterm` skill. When \
        `agtermctl agent kit` reports a newer version than the copy you installed, refresh the skill, hooks and this rule.
        """
}
