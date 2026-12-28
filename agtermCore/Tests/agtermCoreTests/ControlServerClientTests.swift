import Foundation
import Testing
@testable import agtermCore

/// server.clients' entries and the two agterm-server requests everywhere else (#948).
@MainActor
struct ControlServerClientTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func stream(_ peer: String?, _ device: String? = nil, _ session: UUID? = nil, at seconds: Double) -> ControlServerClient.Stream {
        ControlServerClient.Stream(peer: peer, device: device, session: session, since: start.addingTimeInterval(seconds))
    }

    // a viewer is one ssh connection: its catalog stream and the sessions it presents share the client port
    @Test func aViewersStreamsMakeOneEntryOldestFirst() {
        let a = UUID(), b = UUID()
        let streams = [
            stream("192.0.2.9 50000", "iphone", a, at: 5),
            stream("192.0.2.1 40000", at: 1),
            stream("192.0.2.9 50000", at: 2),
            stream("192.0.2.9 50000", "iphone", b, at: 6),
            stream(nil, at: 3),
            stream("", nil, b, at: 4),
        ]

        #expect(ControlServerClient.group(streams) == [
            ControlServerClient(address: "192.0.2.1", device: nil, catalogs: 1, sessions: 0, since: 1_001),
            ControlServerClient(address: "192.0.2.9", device: "iphone", catalogs: 1, sessions: 2, since: 1_002),
            ControlServerClient(address: nil, device: nil, catalogs: 1, sessions: 1, since: 1_003),
        ])
    }

    // behind one address (a home router, a tunnel) two phones are two viewers, so Stop names both
    @Test func twoPhonesOnOneAddressAreCounted() {
        let a = UUID(), b = UUID()
        let streams = [stream("127.0.0.1 50000", at: 0), stream("127.0.0.1 50000", "iphone", a, at: 1),
                       stream("127.0.0.1 50002", at: 2), stream("127.0.0.1 50002", "iphone", b, at: 3)]

        #expect(ControlServerClient.group(streams)
            == [ControlServerClient(address: "127.0.0.1", device: "iphone", connections: 2, catalogs: 2, sessions: 2, since: 1_000)])
    }

    // a phone and a Mac behind one router are two entries: one per device kind
    @Test func aPhoneAndAComputerOnOneAddressAreTwoEntries() {
        let streams = [stream("198.51.100.4 50000", at: 0), stream("198.51.100.4 50000", "android", UUID(), at: 1),
                       stream("198.51.100.4 60000", at: 2)]

        #expect(ControlServerClient.group(streams).map { "\($0.device ?? "-") \($0.connections)" } == ["android 1", "- 1"])
    }

    // a tunnel or relay on this host connects from loopback: that is the tunnel's address, not this host
    @Test func aViewerThroughATunnelKeepsTheLoopbackAddress() {
        let streams = [stream("127.0.0.1 40000", at: 0), stream("::1 40001", at: 1), stream(nil, at: 2)]

        #expect(ControlServerClient.group(streams).map(\.address) == ["127.0.0.1", "::1", nil])
    }

    @Test func anIPv6ViewerIsOneEntry() {
        let streams = [stream("2001:db8::7 50000", at: 0), stream("2001:db8::7 50000", "android", UUID(), at: 1)]

        #expect(ControlServerClient.group(streams)
            == [ControlServerClient(address: "2001:db8::7", device: "android", catalogs: 1, sessions: 1, since: 1_000)])
    }

    // the old connection's streams are gone once it reconnects, so only the new one is left to count
    @Test func aReconnectedPhoneIsOneViewer() {
        let a = UUID()
        let streams = [stream("192.0.2.9 50010", at: 30), stream("192.0.2.9 50010", "iphone", a, at: 31)]

        #expect(ControlServerClient.group(streams).map(\.connections) == [1])
    }

    // the iPhone look on win11 (#948): a phone with two host entries for one PC holds two ssh connections from one address.
    // The one that opened a session said "iphone"; when the session closed (12:36:17) it kept only its catalog stream and
    // the server listed "2 connections 2 catalogs 0 sessions" with no kind. Its connection keeps the kind while it lasts.
    @Test func aConnectionKeepsItsDeviceAfterItsSessionCloses() {
        var kinds = ControlServerClient.ConnectionKinds()
        let notes = UUID()
        let first = "192.0.2.20 50100", second = "192.0.2.20 50200"
        func rows(_ streams: [ControlServerClient.Stream]) -> [String] {
            ControlServerClient.group(kinds.apply(streams)).map { "\($0.device ?? "-") \($0.connections) \($0.catalogs) \($0.sessions)" }
        }

        #expect(rows([stream(first, at: 0), stream(second, at: 0), stream(first, "iphone", notes, at: 20)])
            == ["iphone 1 1 1", "- 1 1 0"])
        // the session closed; the same connection still holds its catalog stream
        #expect(rows([stream(first, at: 0), stream(second, at: 0)]) == ["iphone 1 1 0", "- 1 1 0"])
        // that connection is gone: forgotten, so a new one from the same address and port names nothing until it says so
        #expect(rows([stream(second, at: 0)]) == ["- 1 1 0"])
        #expect(rows([stream(first, at: 60), stream(second, at: 0)]) == ["- 2 2 0"])
    }

    // two phones on one address stay two connections of one "iphone" entry, each counted, after both leave their sessions
    @Test func twoPhonesKeepTheirDeviceAfterLeavingTheirSessions() {
        var kinds = ControlServerClient.ConnectionKinds()
        let one = "192.0.2.20 50100", two = "192.0.2.20 50300"
        _ = kinds.apply([stream(one, "iphone", UUID(), at: 1), stream(two, "iphone", UUID(), at: 2), stream(one, at: 0), stream(two, at: 0)])

        #expect(ControlServerClient.group(kinds.apply([stream(one, at: 0), stream(two, at: 0)]))
            .map { "\($0.device ?? "-") \($0.connections) \($0.sessions)" } == ["iphone 2 0"])
    }

    @Test func noStreamsListNobody() {
        #expect(ControlServerClient.group([]).isEmpty)
    }

    @Test(arguments: [
        ("192.0.2.4 51022 192.0.2.10 22", "192.0.2.4 51022"),
        ("fe80::1%eth0 40000 fe80::2 22", "fe80::1%eth0 40000"),
    ])
    func thePeerIsTheClientAddressAndPortOfSshConnection(_ value: String, _ peer: String) {
        #expect(ControlServerClient.peer(sshConnection: value) == peer)
    }

    @Test func noSshConnectionNamesNoPeer() {
        #expect(ControlServerClient.peer(sshConnection: nil) == nil)
        #expect(ControlServerClient.peer(sshConnection: "") == nil)
    }

    @Test(arguments: [Command.serverStop, .serverClients])
    func onlyAgtermServerAnswers(_ command: Command) async {
        let reply = await ControlDispatcher(actions: MockControlActions()).dispatch(ControlRequest(cmd: command))

        #expect(reply?.ok == false)
    }

    @Test(arguments: [Command.serverStop, .serverClients])
    func aPageCannotSendThem(_ command: Command) throws {
        let message = try JSONEncoder().encode(ControlRequest(cmd: command))

        let page = HtmlBridgePage(window: "W1", session: UUID(), pane: .right)
        guard case .failure = HtmlBridge.request(from: message, page: page) else {
            Issue.record("a page sent \(command.rawValue)")
            return
        }
    }
}
