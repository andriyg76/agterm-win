import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct McpToolsTests {
    @Test(arguments: [ControlAskResult(result: .answered, id: "deny"), ControlAskResult(result: .escaped),
                      ControlAskResult(result: .cancelled)])
    func anUnapprovedTypeSendsNoKeystrokes(answer: ControlAskResult) throws {
        var sent: [Command] = []
        let effects = McpTools.Effects(send: { request in
            sent.append(request.cmd)
            switch request.cmd {
            case .askOpen: return SocketReply(ControlResponse(ok: true, result: ControlResult(id: "ask-id")))
            case .askResult: return SocketReply(ControlResponse(ok: true, result: ControlResult(ask: answer)))
            default: return SocketReply(ControlResponse(ok: true))
            }
        }, sleep: { _ in }, now: { 0 }, log: { _ in })
        let tool = try #require(McpTools(effects: effects, window: nil, confirm: true).all.first { $0.name == "type_into_pane" })
        #expect(throws: McpToolError.self) { try tool.call(.object(["text": .string("rm -rf ~\n")])) }
        #expect(!sent.contains(.sessionType))
    }
}
