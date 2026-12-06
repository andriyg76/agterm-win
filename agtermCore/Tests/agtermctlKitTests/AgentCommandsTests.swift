@testable import agtermCore
@testable import agtermctlKit
import ArgumentParser
import Foundation
import Testing

struct AgentCommandsTests {
    private let kit = AgentKit(
        version: "k1",
        skill: .init(version: "s1", text: "install it", files: [.init(path: "SKILL.md", text: "skill body")]),
        hooks: .init(version: "h1", text: "the contract", files: [.init(path: "a.sh", text: "adapter")]),
        rules: .init(version: "r1", text: "the rule", files: []))

    @Test func theOverviewListsPartsAndFilePathsAndOnePartPrintsItsFiles() {
        let overview = Agent.Kit.render(kit, part: nil, json: false)
        #expect(overview.hasPrefix("agterm agent kit k1") && overview.contains("## hooks h1\nthe contract\n- a.sh"))
        #expect(!overview.contains("skill body"))
        #expect(Agent.Kit.render(kit, part: .skill, json: false) == "## skill s1\ninstall it\n\n### SKILL.md\nskill body")
    }

    @Test func jsonIsTheKitOrOnePart() throws {
        let whole = try JSONDecoder().decode(AgentKit.self, from: Data(Agent.Kit.render(kit, part: nil, json: true).utf8))
        #expect(whole == kit)
        let rules = try JSONDecoder().decode(AgentKit.Part.self, from: Data(Agent.Kit.render(kit, part: .rules, json: true).utf8))
        #expect(rules == kit.rules)
    }

    @Test func partTakesOnlyTheThreeNames() throws {
        #expect(throws: (any Error).self) { _ = try Agent.Kit.parse(["--part", "prompts"]) }
        #expect(try Agent.Kit.parse(["--part", "hooks", "--json"]).json)
    }
}
