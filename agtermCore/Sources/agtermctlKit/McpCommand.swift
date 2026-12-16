import ArgumentParser
import Foundation

/// `agtermctl mcp`: an MCP server on stdio for agents to drive agterm through the control socket.
struct Mcp: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Serve agterm's control API to agents as an MCP server on stdin/stdout.",
        discussion: "Register it with an MCP client, e.g. `claude mcp add agterm -- agtermctl mcp`.")

    @OptionGroup var options: ClientOptions

    @Flag(name: .long, help: "Also offer the tools that type into sessions.")
    var allowWrite = false

    func run() throws {
        let server = McpServer(tools: [], allowWrite: allowWrite)
        // stdout carries only protocol lines, so nothing else in this process may print.
        while let line = Swift.readLine(strippingNewline: true) {
            guard !line.isEmpty, let reply = server.handle(Data(line.utf8)) else { continue }
            FileHandle.standardOutput.write(reply + Data("\n".utf8))
        }
    }
}
