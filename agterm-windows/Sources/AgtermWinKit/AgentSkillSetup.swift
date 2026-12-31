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
            lines.append(L10n.t("skill.notInstalled"))
        } else {
            lines.append(L10n.t("skill.installedFor"))
            lines += report.installed.map { "  • \($0.agent): \(windowsPath($0.skillDirectory))" }
            lines += ["", L10n.t("skill.howUsed")]
        }
        if !report.skipped.isEmpty {
            lines += ["", L10n.t("skill.skipped")]
            lines += report.skipped.map { "  • \($0.agent): \(windowsPath($0.reason))" }
        }
        if report.freshSkillsDir {
            lines += ["", L10n.t("skill.restartAgents")]
        }
        return Outcome(title: report.installed.isEmpty ? L10n.t("skill.notInstalledTitle") : L10n.t("skill.installedTitle"),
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
