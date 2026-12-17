import Foundation
import agtermCore

/// One HTTP request as `agtermctl mcp --http` reads it: header names lowercased, the body whole.
struct McpHttpRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body = Data()

    /// Parses the request line and headers (the bytes before the blank line); nil when they are malformed.
    init?(head: Data) {
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return nil }
        method = String(start[0])
        path = String(start[1])
        headers = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
    }
}

struct McpHttpResponse {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    func encoded() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Error")\r\n"
        for (name, value) in headers + [("Content-Length", String(body.count)), ("Connection", "close")] {
            head += "\(name): \(value)\r\n"
        }
        return Data((head + "\r\n").utf8) + body
    }

    static func text(_ status: Int, _ message: String, headers: [(String, String)] = []) -> Self {
        Self(status: status, headers: headers + [("Content-Type", "text/plain; charset=utf-8")], body: Data((message + "\n").utf8))
    }

    private static let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                                  404: "Not Found", 405: "Method Not Allowed", 415: "Unsupported Media Type"]
}

/// MCP's Streamable HTTP transport, reduced to what a local client needs: one endpoint, `/mcp`, where each POST
/// carries one JSON-RPC message and gets its reply as `application/json`. No SSE stream and no session id.
/// Loopback alone admits every process on the machine and, through the browser, every web page, so a request
/// also needs the loopback Host (DNS rebinding), no foreign Origin (a page's fetch) and the bearer token.
struct McpHttpGate {
    static let path = "/mcp"
    static let maxBody = 1 << 20

    let port: Int
    let token: String
    let server: McpServer

    func respond(_ request: McpHttpRequest) -> McpHttpResponse {
        let ownHosts = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard let host = request.headers["host"]?.lowercased(), ownHosts.contains(host) else {
            return .text(403, "Host must be 127.0.0.1:\(port)")
        }
        if let origin = request.headers["origin"]?.lowercased(), !ownHosts.map({ "http://\($0)" }).contains(origin) {
            return .text(403, "cross-origin requests are refused")
        }
        guard Self.matches(request.headers["authorization"], "Bearer \(token)") else {
            return .text(401, "a bearer token is required", headers: [("WWW-Authenticate", "Bearer")])
        }
        guard request.path == Self.path else { return .text(404, "the MCP endpoint is \(Self.path)") }
        guard request.method == "POST" else {
            return .text(405, "this server offers no event stream: POST to \(Self.path)", headers: [("Allow", "POST")])
        }
        if let version = request.headers["mcp-protocol-version"], !McpServer.supportedVersions.contains(version) {
            return .text(400, "unsupported MCP-Protocol-Version \(version)")
        }
        guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
            return .text(415, "the body must be application/json")
        }
        guard let reply = server.handle(request.body) else { return McpHttpResponse(status: 202) }
        return McpHttpResponse(status: 200, headers: [("Content-Type", "application/json")], body: reply)
    }

    /// Compares in time independent of where the strings differ, so the token cannot be guessed byte by byte.
    private static func matches(_ given: String?, _ expected: String) -> Bool {
        let given = Array((given ?? "").utf8), expected = Array(expected.utf8)
        var difference = given.count ^ expected.count
        for index in expected.indices { difference |= Int(expected[index] ^ (index < given.count ? given[index] : 0)) }
        return difference == 0
    }
}

/// The token clients send as `Authorization: Bearer`, kept in the state directory so a client's configuration
/// survives a restart of the server. Delete the file to issue a new one.
enum McpHttpToken {
    static let fileName = "mcp-http-token"

    static func load(stateDir: String) throws -> (token: String, path: String) {
        let path = (stateDir as NSString).appendingPathComponent(fileName)
        if let saved = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return (saved, path)
        }
        var generator = SystemRandomNumberGenerator()
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        try FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw McpToolError("cannot write \(path)")
        }
        return (token, path)
    }
}

/// Serves the gate on a loopback listener, a thread per connection, since `wait_status` can hold one for an hour.
final class McpHttpServer: @unchecked Sendable {
    private let gate: McpHttpGate
    private let listener: Int32

    init(gate: McpHttpGate, listener: Int32) {
        self.gate = gate
        self.listener = listener
    }

    func run() -> Never {
        while true {
            guard let connection = LoopbackSocket.accepted(listener) else { continue }
            Thread.detachNewThread { [self] in serve(connection) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { UnixSocket.closeSocket(fd) }
        UnixSocket.setTimeouts(fd, read: 30, write: 30)
        let response = read(fd).map(gate.respond) ?? .text(400, "malformed request")
        let bytes = response.encoded()
        var sent = 0
        while sent < bytes.count {
            let written = bytes.withUnsafeBytes { UnixSocket.write(fd, $0.baseAddress! + sent, bytes.count - sent) }
            guard written > 0 else { return }
            sent += written
        }
    }

    private func read(_ fd: Int32) -> McpHttpRequest? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        let separator = Data("\r\n\r\n".utf8)
        func fill() -> Bool {
            let count = chunk.withUnsafeMutableBytes { UnixSocket.read(fd, $0.baseAddress!, $0.count) }
            guard count > 0 else { return false }
            buffer.append(contentsOf: chunk[..<count])
            return true
        }
        var headEnd = buffer.range(of: separator)
        while headEnd == nil {
            guard buffer.count < 65536, fill() else { return nil }
            headEnd = buffer.range(of: separator)
        }
        guard let headEnd, var request = McpHttpRequest(head: buffer[..<headEnd.lowerBound]) else { return nil }
        if request.headers["transfer-encoding"] != nil { return nil }
        let length = Int(request.headers["content-length"] ?? "0") ?? -1
        guard (0...McpHttpGate.maxBody).contains(length) else { return nil }
        while buffer.count - headEnd.upperBound < length {
            guard fill() else { return nil }
        }
        request.body = buffer[headEnd.upperBound..<headEnd.upperBound + length]
        return request
    }
}
