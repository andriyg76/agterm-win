import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

/// What install, update and uninstall send before ending a server by force (#948).
@MainActor
struct ServerStopRequestTests {
    private let identity = AppIdentity(version: "1.2.3")

    @Test func aServerThatStopsOnRequestSaysOk() async throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let configuration = try scratch.configuration()
        let server = try AgtermServer.start(configuration: configuration, identity: identity)
        defer { server.stop() }
        var stops = 0
        server.onStopRequest = { stops += 1 }
        let path = configuration.socketPath

        let ok = await offPool { ServerStopRequest.send(socketPath: path) }

        #expect(ok)
        for _ in 0..<200 where stops == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(stops == 1)
    }

    @Test func aServerThatCannotStopOnRequestIsEndedAsBefore() async throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let configuration = try scratch.configuration()
        let server = try AgtermServer.start(configuration: configuration, identity: identity)
        defer { server.stop() }
        let path = configuration.socketPath

        #expect(await offPool { ServerStopRequest.send(socketPath: path) } == false)
    }

    @Test func nothingListeningIsNoStop() {
        #expect(ServerStopRequest.send(socketPath: "/tmp/agts-none-\(getpid()).sock") == false)
    }
}
