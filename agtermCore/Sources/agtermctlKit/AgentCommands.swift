import ArgumentParser
import Foundation
import agtermCore

// MARK: - agent

struct Agent: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Hand an agent the files that teach it agterm.",
        subcommands: [Kit.self])

    /// Kit reads the files shipped beside this agtermctl and needs no running app, so an agent on an agterm-server
    /// host gets that server's kit.
    struct Kit: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the agent kit: the agterm skill, the status-hook contract and a rules snippet, each versioned.",
            discussion: "An agent agterm has no installer for installs the kit itself, and refreshes it when a version changes.")

        @Option(name: .long, help: "Print only this part: skill, hooks or rules.")
        var part: String?

        @Flag(name: .long, help: "Print JSON: the versions, each part's text and its files' paths and contents.")
        var json = false

        func validate() throws {
            if let part, AgentKit.Name(rawValue: part) == nil { throw ValidationError("--part takes skill, hooks or rules") }
        }

        func run() throws {
            guard let directory = Version.clientPath().map({ URL(fileURLWithPath: $0).deletingLastPathComponent().path }) else {
                throw KitError(description: "cannot resolve this agtermctl's folder")
            }
            let kit: AgentKit
            do { kit = try AgentKit.load(executableDirectory: directory) } catch let missing as AgentKit.Missing {
                throw KitError(description: "no agent kit beside this agtermctl; looked in \(missing.searched.joined(separator: ", "))")
            }
            print(Self.render(kit, part: part.flatMap(AgentKit.Name.init(rawValue:)), json: json))
        }

        struct KitError: Error, CustomStringConvertible {
            let description: String
        }

        static func render(_ kit: AgentKit, part: AgentKit.Name?, json: Bool) -> String {
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                let data: Data?
                if let part { data = try? encoder.encode(kit.part(part)) } else { data = try? encoder.encode(kit) }
                return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            }
            let names = part.map { [$0] } ?? AgentKit.Name.allCases
            var lines = part == nil ? ["agterm agent kit \(kit.version)"] : []
            for name in names {
                let section = kit.part(name)
                lines += ["", "## \(name.rawValue) \(section.version)", section.text]
                // the files' contents only for one part, so the overview stays readable
                for file in section.files { lines += part == nil ? ["- \(file.path)"] : ["", "### \(file.path)", file.text] }
            }
            return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
    }
}
