import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct OwnSessionRetryTests {
    private static let request = ControlRequest(cmd: .sessionStatus, target: "active", args: ControlArgs(status: "completed"))
    private static let refused = SocketReply(ControlResponse(ok: false, error: ControlResolve.notFoundMessage(noun: "session", target: "active")))

    private func run(_ request: ControlRequest = request, reply: SocketReply = refused, environment: [String: String] = ["AGTERM_SESSION_ID": "own"],
                     headless: Bool?) throws -> (reply: SocketReply, sent: [ControlRequest]) {
        var sent: [ControlRequest] = []
        var version = ControlResult()
        version.headless = headless
        let result = try ownSessionRetry(request, reply: reply, environment: environment) { next in
            sent.append(next)
            return SocketReply(ControlResponse(ok: true, result: next.cmd == .version ? version : ControlResult()))
        }
        return (result, sent)
    }

    @Test func agtermServerRefusingActiveRetriesOnTheOwnSession() throws {
        let (reply, sent) = try run(headless: true)

        var retried = Self.request
        retried.target = "own"
        #expect(sent == [ControlRequest(cmd: .version), retried])
        #expect(reply.response.ok)
    }

    @Test(arguments: [nil, false] as [Bool?])
    func anAppRefusingActiveKeepsItsRefusal(headless: Bool?) throws {
        let (reply, sent) = try run(headless: headless)

        #expect(sent == [ControlRequest(cmd: .version)])
        #expect(!reply.response.ok)
    }

    @Test func noOwnSessionAsksNothing() throws {
        let (reply, sent) = try run(environment: [:], headless: true)

        #expect(sent.isEmpty)
        #expect(!reply.response.ok)
    }

    @Test func anOmittedTargetRetriesOnTheOwnSession() throws {
        let bare = ControlRequest(cmd: .askOpen)
        let (reply, sent) = try run(bare, headless: true)

        var retried = bare
        retried.target = "own"
        #expect(sent == [ControlRequest(cmd: .version), retried])
        #expect(reply.response.ok)
    }

    @Test func anExplicitTargetIsNeverRewritten() throws {
        let named = ControlRequest(cmd: .sessionStatus, target: "abc", args: ControlArgs(status: "completed"))
        let refusal = SocketReply(ControlResponse(ok: false, error: ControlResolve.notFoundMessage(noun: "session", target: "abc")))

        #expect(try run(named, reply: refusal, headless: true).sent.isEmpty)
    }

    @Test func anotherRefusalIsKept() throws {
        let other = SocketReply(ControlResponse(ok: false, error: "session not realized"))

        #expect(try run(reply: other, headless: true).sent.isEmpty)
    }
}
