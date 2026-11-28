import Foundation
import agtermCore

/// AgentSkillSetup installs the bundled agent skill for Settings > Agent Status and words what happened, as the Mac's
/// Help > Install Agent Skill… alert does. The copy and its rules are `SkillInstall`'s.
public enum AgentSkillSetup {
    public struct Outcome: Equatable, Sendable {
        public let title: String
        public let text: String
        public let warning: Bool
    }

    public static func install(source: URL, home: URL, codexHome: URL?) -> Outcome {
        guard let report = try? SkillInstall.install(source: source, home: home, codexHome: codexHome) else {
            return Outcome(title: "Install Failed", text: "The agent skill is not bundled in this build.", warning: true)
        }
        var lines: [String] = []
        if report.installed.isEmpty {
            lines.append("The skill was not installed.")
        } else {
            lines.append("Installed for:")
            lines += report.installed.map { "  • \($0.agent): \(windowsPath($0.skillDirectory))" }
            lines += ["", "The agent uses it when you ask it to control agterm, through the agtermctl that ships with agterm."]
        }
        if !report.skipped.isEmpty {
            lines += ["", "Skipped:"]
            lines += report.skipped.map { "  • \($0.agent): \(windowsPath($0.reason))" }
        }
        if report.freshSkillsDir {
            lines += ["", "A skills folder was created for the first time; restart any running agent so it picks up the skill."]
        }
        return Outcome(title: report.installed.isEmpty ? "Skill Not Installed" : "Agent Skill Installed",
                       text: lines.joined(separator: "\n"), warning: report.installed.isEmpty || !report.skipped.isEmpty)
    }

    // the core joins its paths with "/"
    private static func windowsPath(_ text: String) -> String {
        #if os(Windows)
        text.replacingOccurrences(of: "/", with: "\\")
        #else
        text
        #endif
    }
}
