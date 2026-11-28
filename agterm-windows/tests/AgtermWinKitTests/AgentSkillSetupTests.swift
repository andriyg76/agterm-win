import AgtermWinKit
import Foundation
import Testing

struct AgentSkillSetupTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func installsForEachAgentAndKeepsAUsersOwnSkill() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("skill"), home = root.appendingPathComponent("home")
        try write("<!-- agterm-skill -->\n# agterm", to: source.appendingPathComponent("SKILL.md"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try write("# mine", to: home.appendingPathComponent(".codex/skills/agterm/SKILL.md"))

        let first = AgentSkillSetup.install(source: source, home: home, codexHome: nil)
        #expect(first.title == "Agent Skill Installed" && first.warning)
        #expect(first.text.contains("Claude Code: ") && first.text.contains("Skipped:\n  • Codex: a different 'agterm' skill"))
        #expect(first.text.contains("restart any running agent"))
        #expect(try String(contentsOf: home.appendingPathComponent(".codex/skills/agterm/SKILL.md"), encoding: .utf8) == "# mine")

        let again = AgentSkillSetup.install(source: source, home: home, codexHome: nil)
        #expect(again.title == "Agent Skill Installed" && !again.text.contains("restart any running agent"))
        #expect(AgentSkillSetup.install(source: root.appendingPathComponent("none"), home: home, codexHome: nil).title == "Install Failed")
    }
}
