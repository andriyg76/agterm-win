import ArgumentParser
import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

/// `agtermctl server clients` and `server stop`, and the peer a viewer's stream names (#948).
struct ServerRequestsTests {
    @Test func clientsAndStopSendTheirCommands() throws {
        #expect(try ServerClients.parse(["--socket", "/tmp/s.sock"]).makeRequest() == ControlRequest(cmd: .serverClients))
        #expect(try ServerStop.parse([]).makeRequest() == ControlRequest(cmd: .serverStop))
    }

    @Test func bothAreUnderServer() throws {
        let parsed = try Agtermctl.parseAsRoot(["server", "stop", "--socket", "/tmp/s.sock"])

        #expect(parsed is ServerStop)
        #expect(try Agtermctl.parseAsRoot(["server", "clients"]) is ServerClients)
    }

    @Test func aViewerOverSshNamesWhereItCameFrom() throws {
        let ssh = ["SSH_CONNECTION": "192.0.2.4 51022 192.0.2.10 22"]
        var args = ControlArgs()
        args.peer = "192.0.2.4 51022"

        #expect(try Catalog.Subscribe.parse([]).makeRequest(environment: ssh) == ControlRequest(cmd: .catalogSubscribe, args: args))
        #expect(try Zmx.Present.parse(["S1"]).makeRequest(environment: ssh) == ControlRequest(cmd: .zmxPresent, target: "S1", args: args))
        #expect(try Zmx.Present.parse(["S1"]).makeRequest(environment: [:]) == ControlRequest(cmd: .zmxPresent, target: "S1"))
    }

    @Test func aClientLineNamesItsAddressDeviceAndCounts() {
        let phone = ControlServerClient(address: "192.0.2.4", device: "iphone", catalogs: 1, sessions: 2, since: 0)
        let local = ControlServerClient(address: nil, device: nil, catalogs: 2, sessions: 1, since: 0)
        let two = ControlServerClient(address: "127.0.0.1", device: "iphone", connections: 2, catalogs: 2, sessions: 2, since: 0)

        #expect(ServerClients.line(phone) == "192.0.2.4  iPhone  1 catalog  2 sessions  since 1970-01-01T00:00:00Z")
        #expect(ServerClients.line(local) == "this host  2 catalogs  1 session  since 1970-01-01T00:00:00Z")
        #expect(ServerClients.line(two) == "127.0.0.1  iPhone  2 connections  2 catalogs  2 sessions  since 1970-01-01T00:00:00Z")
    }
}
