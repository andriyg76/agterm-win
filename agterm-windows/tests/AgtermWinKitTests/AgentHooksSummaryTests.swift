@testable import agtermCore
import AgtermWinKit
import Testing

struct AgentHooksSummaryTests {
    @Test func aFirstInstallNamesTheAgentsAndWhatIsLeftWithItsReason() {
        let report = AgentHooksSetup.Report(lines: [
            "adapters installed in C:/Users/me/.config/agterm/agent-status.", "Git Bash: shell integration added to C:/Users/me/.bashrc.",
            "Claude Code: hooks installed in C:/Users/me/.claude/settings.json.", "Claude Code: the interrupt hook was not added, since X.",
            "Codex: hooks already installed.", "Copilot CLI: not installed (C:/Users/me/.copilot).",
            "Antigravity CLI: hooks installed in C:/Users/me/.gemini/config/hooks.json.", "Antigravity CLI status line: hooks already installed.",
        ], installed: false)
        #expect(AgentHooksSummary.text(report) == """
        Agent hooks installed for Claude Code, Codex, Antigravity CLI.
        Not done:
          • Claude Code: the interrupt hook was not added, since X.
        """)
    }

    @Test func aFullInstallAndAFailedOne() {
        #expect(AgentHooksSummary.text(.init(lines: ["Codex: hooks already installed."], installed: true)) == "Agent hooks installed for Codex.")
        #expect(AgentHooksSummary.text(.init(lines: ["adapters: could not install from D:/x: no"], installed: false))
            == "Agent hooks not installed.\nNot done:\n  • adapters: could not install from D:/x: no")
        #expect(AgentHooksSummary.text(.init(lines: ["Codex: hooks already installed."], installed: false)).contains("could not be recorded"))
    }
}
