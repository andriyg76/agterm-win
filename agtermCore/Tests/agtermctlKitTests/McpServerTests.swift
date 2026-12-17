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

    @Test func httpRefusesWebPagesForeignHostsAndMissingTokensAndAnswersTheRest() throws {
        let gate = McpHttpGate(port: 8765, token: "secret", server: McpServer(tools: []))
        func post(_ headers: [String: String], _ body: String = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#) -> Int {
            var request = try! #require(McpHttpRequest(head: Data("POST /mcp HTTP/1.1".utf8)))
            request.headers = ["host": "127.0.0.1:8765", "authorization": "Bearer secret", "content-type": "application/json"]
                .merging(headers) { $1 }
            request.body = Data(body.utf8)
            return gate.respond(request).status
        }
        #expect(post([:]) == 200)
        #expect(post(["host": "localhost:8765", "origin": "http://localhost:8765"]) == 200)
        #expect(post([:], #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == 202)
        #expect(post(["host": "evil.example:8765"]) == 403)
        #expect(post(["origin": "http://localhost:3000"]) == 403)
        #expect(post(["authorization": "Bearer secre"]) == 401)
        #expect(post(["authorization": ""]) == 401)
        #expect(post(["content-type": "text/plain"]) == 415)
    }
}
