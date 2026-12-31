import agtermCore

/// AgentHooksSummary words an install of the agent hooks for the dialog that reports it: who has them now, and what is
/// left with its reason, which was only in the log.
public enum AgentHooksSummary {
    public static func text(_ report: AgentHooksSetup.Report) -> String {
        var agents: [String] = [], left: [String] = []
        for line in report.lines {
            let name = line.split(separator: ":", maxSplits: 1).first.map(String.init) ?? line
            if line.contains(": hooks installed in ") || line.hasSuffix(": hooks already installed.") {
                // agy's status line is a second step of the same agent
                if !name.hasSuffix(" status line"), !agents.contains(name) { agents.append(name) }
            } else if !done(line) {
                left.append(line)
            }
        }
        var text = [agents.isEmpty ? L10n.t("hooks.notInstalled") : L10n.t("hooks.installedFor", ["agents": agents.joined(separator: ", ")])]
        if !left.isEmpty { text += [L10n.t("hooks.notDone")] + left.map { "  • \($0)" } }
        // a stamp that could not be written has no line of its own
        if left.isEmpty, !report.installed { text.append("The install could not be recorded, so it runs again at the next launch.") }
        return text.joined(separator: "\n")
    }

    /// done is a line that needs nothing from the user: a finished step, or an agent this PC does not have.
    private static func done(_ line: String) -> Bool {
        line.hasPrefix("adapters installed in ") || line.contains(": shell integration added to ") || line.contains(": shell integration already in ")
            || line.contains(": not installed (") || line.contains(": no profile (")
    }
}
