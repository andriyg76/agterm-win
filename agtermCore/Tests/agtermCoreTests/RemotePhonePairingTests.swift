import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RemotePhonePairingTests {
    final class Link: RemotePresentationLink {
        var sent: [String] = []
        var stopped = false
        func send(_ line: Data) { sent.append(String(decoding: line, as: UTF8.self)) }
        func stop() { stopped = true }
    }

    final class Transport: RemotePresentationTransport {
        var links: [Link] = []
        var lines: [@MainActor (Data) -> Void] = []
        var closes: [@MainActor (String) -> Void] = []
        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            lines.append(onLine)
            closes.append(onClose)
            links.append(Link())
            return links[links.count - 1]
        }
    }

    private static func code(_ host: String) -> Data {
        var event = PhonePairEvent(.code, expires: Date(timeIntervalSince1970: 1000))
        event.url = PairingCode(host: host, user: "me", fingerprints: ["SHA256:" + String(repeating: "A", count: 43)], confirm: true).url
        event.addresses = ["box", "10.0.0.2"]
        return Data(event.line.utf8)
    }

    @Test func aReplacedCodesLateEventsLeaveTheNewOneAndTheAnswerReachesItsLink() async {
        let transport = Transport()
        let pairing = RemotePhonePairing(host: "box", transport: transport) { ["ssh", $0 ?? "-"] }
        await pairing.show(address: "")
        transport.lines[0](Self.code("box"))
        await pairing.show(address: "10.0.0.2")
        #expect(transport.links[0].stopped)
        transport.lines[1](Self.code("10.0.0.2"))
        transport.closes[0]("exit 1")
        transport.lines[0](Self.code("box"))
        guard case .issued(let code, _) = pairing.step else { Issue.record("no code: \(pairing.step)"); return }
        #expect(code.host == "10.0.0.2" && pairing.address == "10.0.0.2")
        var confirm = PhonePairEvent(.confirm, name: "Pocket", expires: Date(timeIntervalSince1970: 1000))
        confirm.digits = "482913"
        transport.lines[1](Data(confirm.line.utf8))
        pairing.answer(add: true)
        #expect(transport.links[1].sent == ["y\n"] && transport.links[0].sent.isEmpty)
    }

    // #752: a port typed in Pair Phone's field reached the host as part of --address, which refused it
    @Test func theTypedPortReachesTheHostAsPort() throws {
        let argv = try RemoteSession.phonePairCommand(host: "box", address: "relay.example.com:22022", remotes: RemoteCommands())
        let line = argv.joined(separator: " ")
        #expect(line.contains("--address=relay.example.com") && line.contains("--port=22022") && !line.contains(":22022"))
    }
}
