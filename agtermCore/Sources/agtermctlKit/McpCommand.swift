import ArgumentParser
import Foundation
import agtermCore

/// `agtermctl mcp`: an MCP server on stdio for agents to drive agterm through the control socket.
struct Mcp: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Serve agterm's control API to agents as an MCP server on stdin/stdout.",
        discussion: """
            Register it with an MCP client, e.g. `claude mcp add agterm -- agtermctl mcp`. Without --allow-write the \
            tools only read sessions and post notifications. With it, every call that types into a session asks the \
            user first, over that session, unless --no-confirm. Typing is logged to mcp.log in the state directory.
            """)

    @OptionGroup var options: ClientOptions

    @Flag(name: .long, help: "Also offer the tools that type into sessions.")
    var allowWrite = false

    @Flag(name: .long, help: "Type without asking the user first (only with --allow-write).")
    var noConfirm = false

    /// Prints the MSIX package's MCPB manifest (`agterm-windows/scripts/msix.ps1`) instead of serving.
    @Option(name: .customLong("registration-manifest"), help: .hidden)
    var registrationVersion: String?

    /// The arguments the MSIX registration launches the server with; the manifest describes exactly this run.
    static let packagedArgs = ["mcp", "--allow-write"]

    func validate() throws {
        if noConfirm, !allowWrite { throw ValidationError("--no-confirm requires --allow-write") }
    }

    func run() throws {
        let environment = ProcessInfo.processInfo.environment
        let stateDir = environment["AGTERM_STATE_DIR"] ?? ControlResolve.defaultStateDirectory(environment: environment)
        let tools = McpTools(effects: .live(socketPath: options.socketPath(),
                                            logPath: (stateDir as NSString).appendingPathComponent("mcp.log")),
                             window: options.window, confirm: !noConfirm)
        let server = McpServer(tools: tools.all, allowWrite: allowWrite)
        if let registrationVersion {
            let manifest = McpServer(tools: tools.all, allowWrite: true)
                .registrationManifest(version: registrationVersion, command: "agtermctl.exe", args: Self.packagedArgs)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(manifest), as: UTF8.self))
            return
        }
        // stdout carries only protocol lines, so nothing else in this process may print.
        while let line = Swift.readLine(strippingNewline: true) {
            guard !line.isEmpty, let reply = server.handle(Data(line.utf8)) else { continue }
            FileHandle.standardOutput.write(reply + Data("\n".utf8))
        }
    }
}
