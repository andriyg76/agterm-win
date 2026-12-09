#if os(Windows)
import Foundation
import Testing
@testable import agtermCore

/// The Windows relay transport runs the real curl.exe against a one-shot loopback listener in PowerShell.
@Suite(.serialized)
struct PhonePushRelayWindowsTests {
    struct Relay {
        let url: URL
        let request: URL
        let process: Process

        /// request reads what the listener received: its header lines, then the body after a blank line.
        func received() async throws -> (headers: [String], body: Data) {
            let deadline = Date().addingTimeInterval(30)
            while process.isRunning, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
            let text = try String(contentsOf: request, encoding: .utf8)
            let parts = text.components(separatedBy: "\n\n")
            return (parts[0].components(separatedBy: "\n"), Data(parts.dropFirst().joined(separator: "\n\n").utf8))
        }
    }

    /// native is the backslash path PowerShell reads; `URL.path` gives `/C:/...`.
    static func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    /// relay starts a listener that answers its first request with `status` and `body`, and records the request.
    static func relay(status: Int, body: String) async throws -> Relay {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let portFile = directory.appendingPathComponent("port")
        let requestFile = directory.appendingPathComponent("request")
        let response = Data(("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n" +
            "Connection: close\r\n\r\n" + body).utf8).base64EncodedString()
        let script = """
        $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start()
        [IO.File]::WriteAllText('\(Self.native(portFile))', [string]$l.LocalEndpoint.Port)
        $c = $l.AcceptTcpClient(); $s = $c.GetStream(); $r = New-Object IO.StreamReader($s)
        $h = ''; $len = 0
        while (($line = $r.ReadLine()) -ne '') { $h += $line + "`n"; if ($line -match '^Content-Length:\\s*(\\d+)') { $len = [int]$Matches[1] } }
        $buf = New-Object char[] $len; $n = 0; while ($n -lt $len) { $n += $r.Read($buf, $n, $len - $n) }
        [IO.File]::WriteAllText('\(Self.native(requestFile))', $h + "`n" + (-join $buf))
        $b = [Convert]::FromBase64String('\(response)'); $s.Write($b, 0, $b.Length); $s.Flush(); $c.Close(); $l.Stop()
        """
        let encoded = Data(script.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }).base64EncodedString()
        let process = Process()
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        process.executableURL = URL(fileURLWithPath: system + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
        process.arguments = ["-NoProfile", "-NonInteractive", "-EncodedCommand", encoded]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let text = try? String(contentsOf: portFile, encoding: .utf8), let port = Int(text) {
                return Relay(url: URL(string: "http://127.0.0.1:\(port)/push")!, request: requestFile, process: process)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        process.terminate()
        throw CocoaError(.fileReadNoSuchFile)
    }

    @Test func curlPostsTheAlertAsJSONAndReadsTheStatus() async throws {
        let relay = try await Self.relay(status: 200, body: #"{"ok":true}"#)
        let reply = try await PhonePushRelay.curl(relay.url, Data(#"{"registration":"reg_1"}"#.utf8)).get()
        #expect(reply.status == 200)
        #expect(reply.body == Data(#"{"ok":true}"#.utf8))
        let received = try await relay.received()
        #expect(received.headers.first == "POST /push HTTP/1.1")
        #expect(received.headers.contains { $0.lowercased() == "content-type: application/json" })
        #expect(received.body == Data(#"{"registration":"reg_1"}"#.utf8))
    }

    @Test func aRefusedRegistrationReadsAsUnregistered() async throws {
        let relay = try await Self.relay(status: 403, body: #"{"error":"bad registration"}"#)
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
