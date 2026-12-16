import Foundation
import Testing
@testable import agtermctlKit

struct McpServerTests {
    private func reply(_ server: McpServer, _ line: String) throws -> [String: Any]? {
        guard let data = server.handle(Data(line.utf8)) else { return nil }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aClientHandshakeGetsOneReplyPerRequestAndNoneForNotifications() throws {
        let server = McpServer(tools: [])
        let initialize = try #require(try reply(server, """
            {"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18",\
            "capabilities":{},"clientInfo":{"name":"claude-code","version":"2.1.0"}}}
            """))
        #expect(initialize["id"] as? Int == 0)
        let result = try #require(initialize["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect(try reply(server, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(try reply(server, #"{"jsonrpc":"2.0","id":"x","method":"resources/list"}"#)?["error"] != nil)
        #expect(try reply(server, "not json")?["error"] != nil)
    }

    @Test func writeToolsStayHiddenAndUncallableWithoutAllowWrite() throws {
        let tools = [
            McpTool(name: "read", description: "", inputSchema: .object([:]), access: .read) { _ in "ok" },
            McpTool(name: "type", description: "", inputSchema: .object([:]), access: .input) { _ in "typed" },
        ]
        let server = McpServer(tools: tools)
        let list = try #require(try reply(server, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        #expect(names == ["read"])
        let call = try #require(try reply(server, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"type"}}"#))
        #expect(call["error"] != nil)
    }
}
