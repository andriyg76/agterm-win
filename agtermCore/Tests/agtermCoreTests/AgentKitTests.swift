@testable import agtermCore
import Foundation
import Testing

struct AgentKitTests {
    private let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func makeHost(_ layout: String) throws -> (root: URL, executableDirectory: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-kit-\(UUID().uuidString)")
        let resources = layout == "server" ? root.appendingPathComponent("resources") : root
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("skill"), withIntermediateDirectories: true)
        try DirectoryCopy.copy(repository.appendingPathComponent("plugins/agterm/skills/agterm"), to: resources.appendingPathComponent("skill/agterm"))
        if layout == "windows" {
            try FileManager.default.removeItem(at: resources.appendingPathComponent("skill"))
            try DirectoryCopy.copy(repository.appendingPathComponent("plugins/agterm/skills/agterm"), to: resources.appendingPathComponent("skill"))
        }
        try DirectoryCopy.copy(repository.appendingPathComponent("agterm/Resources/agent-status"), to: resources.appendingPathComponent("agent-status"))
        return (root, root.path)
    }

    @Test func loadsTheKitShippedBesideAServersOrAgtermWinsAgtermctl() throws {
        for layout in ["server", "windows"] {
            let host = try makeHost(layout)
            defer { try? FileManager.default.removeItem(at: host.root) }
            let kit = try AgentKit.load(executableDirectory: host.executableDirectory)
            #expect(kit.skill.files.first?.path == "SKILL.md" || kit.skill.files.contains { $0.path == "SKILL.md" })
            #expect(kit.skill.files.first { $0.path == "SKILL.md" }?.text.contains(SkillInstall.marker) == true)
            #expect(kit.hooks.files.contains { $0.path == "agterm-grok-status.sh" })
            #expect(kit.hooks.text.contains("agtermctl session status blocked") && kit.rules.text.contains("AGTERM_SESSION_ID"))
            #expect([kit.version, kit.skill.version, kit.hooks.version, kit.rules.version].allSatisfy { $0.count == 16 })
        }
    }

    @Test func aPartsVersionMovesOnlyWithItsOwnFiles() throws {
        let host = try makeHost("server")
        defer { try? FileManager.default.removeItem(at: host.root) }
        let before = try AgentKit.load(executableDirectory: host.executableDirectory)
        #expect(try AgentKit.load(executableDirectory: host.executableDirectory) == before)
        try "changed\n".write(to: host.root.appendingPathComponent("resources/skill/agterm/extra.md"), atomically: true, encoding: .utf8)
        let after = try AgentKit.load(executableDirectory: host.executableDirectory)
        #expect(after.skill.version != before.skill.version && after.version != before.version)
        #expect(after.hooks.version == before.hooks.version && after.rules.version == before.rules.version)
    }

    @Test func aMissingKitNamesWhereItLooked() {
        #expect(throws: AgentKit.Missing.self) { try AgentKit.load(executableDirectory: "/nonexistent/agterm") }
        #expect(AgentKit.candidates(executableDirectory: "/opt/agterm.app/Contents/MacOS").last?.skill == "/opt/agterm.app/Contents/Resources/agterm")
    }
}
