import Foundation

/// An arbitrary JSON value: MCP params, tool arguments and results have no fixed shape.
enum McpJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([McpJSON])
    case object([String: McpJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([McpJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: McpJSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    subscript(key: String) -> McpJSON? {
        if case let .object(fields) = self { return fields[key] }
        return nil
    }

    var string: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    var int: Int? {
        if case let .int(value) = self { return value }
        return nil
    }

    var double: Double? {
        switch self {
        case let .int(value): Double(value)
        case let .double(value): value
        default: nil
        }
    }

    var array: [McpJSON]? {
        if case let .array(value) = self { return value }
        return nil
    }
}

/// What a tool may change: `input` tools type into sessions and are offered only with `--allow-write`.
enum McpAccess {
    case read, notify, input
}

struct McpTool {
    let name: String
    let description: String
    let inputSchema: McpJSON
    let access: McpAccess
    /// Runs the call; a thrown error becomes an `isError` result the model can read, not a protocol error.
    let call: (McpJSON) throws -> String
}

/// The MCP server's message handling, without the transport: one JSON-RPC line in, at most one line out.
struct McpServer {
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let serverVersion = "0.1.0"

    var tools: [McpTool]
    var allowWrite = false

    private var offered: [McpTool] { tools.filter { allowWrite || $0.access != .input } }

    private struct Incoming: Decodable {
        let jsonrpc: String?
        let id: McpJSON?
        let method: String?
        let params: McpJSON?
    }

    private struct ErrorBody: Encodable {
        let code: Int
        let message: String
    }

    private struct Outgoing: Encodable {
        let jsonrpc = "2.0"
        let id: McpJSON
        var result: McpJSON?
        var error: ErrorBody?
    }

    /// Nil for a notification or a client's response: JSON-RPC forbids replying to either.
    func handle(_ line: Data) -> Data? {
        guard let message = try? JSONDecoder().decode(Incoming.self, from: line) else {
            return encode(Outgoing(id: .null, error: ErrorBody(code: -32700, message: "parse error")))
        }
        guard let method = message.method else { return nil }
        guard let id = message.id else { return nil }
        guard message.jsonrpc == "2.0" else {
            return encode(Outgoing(id: id, error: ErrorBody(code: -32600, message: "jsonrpc must be \"2.0\"")))
        }
        switch respond(method: method, params: message.params ?? .object([:])) {
        case let .success(result): return encode(Outgoing(id: id, result: result))
        case let .failure(error): return encode(Outgoing(id: id, error: ErrorBody(code: error.code, message: error.message)))
        }
    }

    private struct RpcError: Error {
        let code: Int
        let message: String
    }

    private func respond(method: String, params: McpJSON) -> Result<McpJSON, RpcError> {
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? ""
            let version = Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]
            return .success(.object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
                "serverInfo": .object(["name": .string("agterm"), "version": .string(Self.serverVersion)]),
            ]))
        case "ping":
            return .success(.object([:]))
        case "tools/list":
            return .success(.object(["tools": .array(offered.map { tool in
                .object([
                    "name": .string(tool.name),
                    "description": .string(tool.description),
                    "inputSchema": tool.inputSchema,
                    "annotations": .object(["readOnlyHint": .bool(tool.access == .read)]),
                ])
            })]))
        case "tools/call":
            guard let name = params["name"]?.string, let tool = offered.first(where: { $0.name == name }) else {
                return .failure(RpcError(code: -32602, message: "unknown tool \(params["name"]?.string ?? "(none)")"))
            }
            let text: String
            let failed: Bool
            do {
                text = try tool.call(params["arguments"] ?? .object([:]))
                failed = false
            } catch {
                text = String(describing: error)
                failed = true
            }
            return .success(.object([
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                "isError": .bool(failed),
            ]))
        default:
            return .failure(RpcError(code: -32601, message: "method not found: \(method)"))
        }
    }

    /// The MCPB manifest Windows' on-device agent registry reads from the MSIX. Its `static_responses` must equal
    /// what this server answers, so they come from `respond` itself, for the args the package launches it with.
    func registrationManifest(version: String, command: String, args: [String]) -> McpJSON {
        let initialize = respond(method: "initialize", params: .object(["protocolVersion": .string("2025-06-18")]))
        let list = respond(method: "tools/list", params: .object([:]))
        guard case let .success(initialized) = initialize, case let .success(listed) = list else { return .null }
        return .object([
            "manifest_version": .string("0.3"),
            "name": .string("agterm"),
            "display_name": .string("agterm"),
            "version": .string(version),
            "description": .string("Read agterm's terminal sessions and, with your confirmation, type into them."),
            "author": .object(["name": .string("agterm")]),
            "license": .string("MIT"),
            "server": .object([
                "type": .string("binary"),
                "entry_point": .string(command),
                "mcp_config": .object(["command": .string(command), "args": .array(args.map { .string($0) })]),
            ]),
            "tools": .array(offered.map { .object(["name": .string($0.name), "description": .string($0.description)]) }),
            "tools_generated": .bool(false),
            "_meta": .object(["com.microsoft.windows": .object(["static_responses": .object([
                "initialize": initialized,
                "tools/list": listed,
            ])])]),
        ])
    }

    private func encode(_ message: Outgoing) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(message)
    }
}
