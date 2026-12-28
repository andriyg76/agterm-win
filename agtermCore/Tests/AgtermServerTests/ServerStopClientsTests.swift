import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

/// server.stop and server.clients, which agterm-server answers itself (#948).
@MainActor
struct ServerStopClientsTests {
    private let identity = AppIdentity(version: "1.2.3")

    @Test func bothAreServed() {
        #expect(ServerCommandPolicy.refusal(.serverStop) == nil)
        #expect(ServerCommandPolicy.refusal(.serverClients) == nil)
    }

    @Test func aServerNobodyCanStopRefusesTheRequest() async throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let server = try AgtermServer.start(configuration: scratch.configuration(), identity: identity)
        defer { server.stop() }

        let reply = await server.handle(ControlRequest(cmd: .serverStop))

        #expect(reply.ok == false)
    }

    // the caller reads its ok before the server stops, so `agtermctl server stop` exits 0 rather than on a closed socket
    @Test func theStopRunsAfterItsReplyIsWritten() async throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let configuration = try scratch.configuration()
        let server = try AgtermServer.start(configuration: configuration, identity: identity)
        defer { server.stop() }
        var stops = 0
        server.onStopRequest = { stops += 1 }
        let path = configuration.socketPath

        let reply: String? = try await offPool {
            guard let fd = UnixSocket.connected(path: path) else { return nil }
            defer { close(fd) }
            try sendNoSignal(fd, try JSONEncoder().encode(ControlRequest(cmd: .serverStop)) + Data("\n".utf8))
            var bytes: [UInt8] = []
            var byte: UInt8 = 0
            while read(fd, &byte, 1) == 1, byte != UInt8(ascii: "\n") { bytes.append(byte) }
            return String(decoding: bytes, as: UTF8.self)
        }

        #expect(reply?.contains(#""ok":true"#) == true)
        for _ in 0..<200 where stops == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(stops == 1)
    }

    @Test func aServerWithNoViewersListsNone() async throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let server = try AgtermServer.start(configuration: scratch.configuration(), identity: identity)
        defer { server.stop() }

        let reply = await server.handle(ControlRequest(cmd: .serverClients))

        #expect(reply.ok)
        #expect(reply.result?.clients == [])
    }

    // a viewer counts once its hello is in, under the address its agtermctl named
    @Test func aSubscribedCatalogViewerIsListedByItsAddress() async throws {
        let harness = try ServerHarness()
        harness.actions.streams.freshListing = nil
        var fds: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        defer { close(fds[1]) }
        let viewer = fds[1]
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(viewer, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        try sendNoSignal(viewer, try CatalogCodec.encode(.hello(CatalogHello(version: 1))))
        var args = ControlArgs()
        args.peer = "192.0.2.7 50100"

        #expect(harness.actions.streams.adopt(fds[0], request: ControlRequest(cmd: .catalogSubscribe, args: args),
                                              response: ControlResponse(ok: true), written: true))
        for _ in 0..<500 where harness.actions.streams.clients().isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        let clients = harness.actions.streams.clients()
        #expect(clients.map(\.address) == ["192.0.2.7"])
        #expect(clients.first?.catalogs == 1)
        #expect(clients.first?.sessions == 0)
        harness.actions.streams.shutdown()
    }
}
