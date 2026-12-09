#if os(Windows)
import Foundation
import Testing
import WinSDK
@testable import agtermCore

/// The Windows relay transport runs the real curl.exe against a one-shot loopback listener in this process. A PowerShell
/// listener here coincided with other suites' temp files failing with sharing violations, so none is started.
@Suite(.serialized)
struct PhonePushRelayWindowsTests {
    /// Relay is a listener on 127.0.0.1 that answers its first request and records it.
    final class Relay: @unchecked Sendable {
        let url: URL
        private let lock = NSLock()
        private var request: (headers: [String], body: Data)?

        private init(port: UInt16) { url = URL(string: "http://127.0.0.1:\(port)/push")! }

        static func start(status: Int, body: String) throws -> Relay {
            var data = WSADATA()
            guard WSAStartup(0x0202, &data) == 0 else { throw CocoaError(.featureUnsupported) }
            let listener = socket(AF_INET, SOCK_STREAM, 0)
            guard listener != INVALID_SOCKET else { throw CocoaError(.featureUnsupported) }
            var address = sockaddr_in()
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
            var length = Int32(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &length) == 0
                }
            }
            guard bound else {
                closesocket(listener)
                throw CocoaError(.featureUnsupported)
            }
            let relay = Relay(port: UInt16(bigEndian: address.sin_port))
            let response = Array(("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
                + "Connection: close\r\n\r\n" + body).utf8)
            // accept and recv block, so they run on a plain thread
            let serve: @Sendable () -> Void = { relay.serve(listener, response: response) }
            Thread(block: serve).start()
            return relay
        }

        private func serve(_ listener: SOCKET, response: [UInt8]) {
            defer { closesocket(listener) }
            let client = accept(listener, nil, nil)
            guard client != INVALID_SOCKET else { return }
            defer { closesocket(client) }
            var received = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                if let end = received.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: received[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                    let length = head.lazy.compactMap { line -> Int? in
                        let parts = line.split(separator: ":", maxSplits: 1)
                        guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                        return Int(parts[1].trimmingCharacters(in: .whitespaces))
                    }.first ?? 0
                    if received.count - end.upperBound >= length {
                        lock.lock()
                        request = (head, Data(received[end.upperBound..<(end.upperBound + length)]))
                        lock.unlock()
                        break
                    }
                }
                let count = buffer.withUnsafeMutableBytes {
                    recv(client, $0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), 0)
                }
                guard count > 0 else { return }
                received.append(contentsOf: buffer[..<Int(count)])
            }
            _ = response.withUnsafeBufferPointer { pointer in
                pointer.withMemoryRebound(to: CChar.self) { send(client, $0.baseAddress, Int32($0.count), 0) }
            }
        }

        private func stored() -> (headers: [String], body: Data)? {
            lock.lock()
            defer { lock.unlock() }
            return request
        }

        /// received is what the listener read: its header lines and its body.
        func received() async throws -> (headers: [String], body: Data) {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if let read = stored() { return read }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw CocoaError(.fileReadNoSuchFile)
        }
    }

    @Test func curlPostsTheAlertAsJSONAndReadsTheStatus() async throws {
        let relay = try Relay.start(status: 200, body: #"{"ok":true}"#)
        let reply = try await PhonePushRelay.curl(relay.url, Data(#"{"registration":"reg_1"}"#.utf8)).get()
        #expect(reply.status == 200)
        #expect(reply.body == Data(#"{"ok":true}"#.utf8))
        let received = try await relay.received()
        #expect(received.headers.first == "POST /push HTTP/1.1")
        #expect(received.headers.contains { $0.lowercased() == "content-type: application/json" })
        #expect(received.body == Data(#"{"registration":"reg_1"}"#.utf8))
    }

    @Test func aRefusedRegistrationReadsAsUnregistered() async throws {
        let relay = try Relay.start(status: 403, body: #"{"error":"bad registration"}"#)
        let alert = PhonePush.Alert(registration: "reg_1", hostName: "pc", sessionName: "build", window: "w", session: "s",
                                    pane: "p", question: "deploy?", expiresIn: 600)
        #expect(await PhonePushRelay.sender(url: relay.url, transport: PhonePushRelay.curl)(alert) == .unregistered)
        let received = try await relay.received()
        let body = try #require(try JSONSerialization.jsonObject(with: received.body) as? [String: Any])
        #expect(body["question"] as? String == "deploy?")
        #expect(body["expiresIn"] as? Int == 600)
    }

    @Test func noListenerIsAFailureWithTheCurlExit() async throws {
        let reply = await PhonePushRelay.curl(URL(string: "http://127.0.0.1:1/push")!, Data())
        guard case .failure(let error) = reply else { Issue.record("expected no response, got \(reply)"); return }
        #expect(error.localizedDescription.hasPrefix("curl.exe exited"))
    }
}
#endif
