import ArgumentParser
import Foundation
import agtermCore

/// `agtermctl mcp`: an MCP server on stdio, or on 127.0.0.1 over HTTP, for agents to drive agterm through the control
/// socket.
struct Mcp: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Serve agterm's control API to agents as an MCP server on stdin/stdout, or over HTTP on 127.0.0.1.",
        discussion: """
            Register it with an MCP client, e.g. `claude mcp add agterm -- agtermctl mcp`. Without --allow-write the \
            tools only read sessions and post notifications. With it, every call that types into a session asks the \
            user first, over that session, unless --no-confirm. Typing is logged to mcp.log in the state directory.

            With --http it serves MCP's Streamable HTTP at http://127.0.0.1:PORT/mcp instead, for clients that \
            connect to a running server. Requests need `Authorization: Bearer TOKEN`, the token kept in \
            mcp-http-token in the state directory, and are refused from web pages.
            """)

    @OptionGroup var options: ClientOptions

    @Flag(name: .long, help: "Also offer the tools that type into sessions.")
    var allowWrite = false

    @Flag(name: .long, help: "Type without asking the user first (only with --allow-write).")
    var noConfirm = false

    @Flag(name: .long, help: "Serve over HTTP on 127.0.0.1 instead of stdio.")
    var http = false

    @Option(name: .long, help: "The HTTP port; a port in use is an error (default 8765, only with --http).")
    var port: UInt16?

    static let defaultPort: UInt16 = 8765

    /// Prints the MSIX package's MCPB manifest (`agterm-windows/scripts/msix.ps1`) instead of serving.
    @Option(name: .customLong("registration-manifest"), help: .hidden)
    var registrationVersion: String?

    /// The arguments the MSIX registration launches the server with; the manifest describes exactly this run.
    static let packagedArgs = ["mcp", "--allow-write"]

    func validate() throws {
        if noConfirm, !allowWrite { throw ValidationError("--no-confirm requires --allow-write") }
        if port != nil, !http { throw ValidationError("--port requires --http") }
        if port == 0 { throw ValidationError("--port must be 1...65535") }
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
        if http {
            let port = port ?? Self.defaultPort
            let listener = try LoopbackSocket.listening(port: port)
            let (token, tokenPath) = try McpHttpToken.load(stateDir: stateDir)
            let note = "agterm MCP at http://127.0.0.1:\(port)\(McpHttpGate.path)\n"
                + "header: Authorization: Bearer \(token)  (kept in \(tokenPath))\n"
            FileHandle.standardError.write(Data(note.utf8))
            McpHttpServer(gate: McpHttpGate(port: Int(port), token: token, server: server), listener: listener).run()
        }
        // stdout carries only protocol lines, so nothing else in this process may print.
        while let line = Swift.readLine(strippingNewline: true) {
            guard !line.isEmpty, let reply = server.handle(Data(line.utf8)) else { continue }
            FileHandle.standardOutput.write(reply + Data("\n".utf8))
        }
    }
}
