#if os(Windows)
import Foundation
import agtermCore
import WinSDK

let STDIN_FILENO: Int32 = 0
let STDOUT_FILENO: Int32 = 1

/// StreamBridge on Windows bridges as above for `agterm-sh.exe`, which hands agtermctl sshd's pipes as its standard
/// handles. Pipes cannot be polled, so the upstream thread stays blocked reading stdin once the app ends the stream:
/// the process exits right after `pump` returns, which ends that read.
struct StreamBridge: Sendable {
    let socket: Int32
    let input: Int32
    let output: Int32

    func open(_ request: ControlRequest) throws {
        let response = try handshake(request).response
        if let command = response.result?.relay { throw RelayRedirect(command: command) }
        guard response.ok else { throw SocketClientError(response.error ?? "the app refused the stream") }
    }

    func handshake(_ request: ControlRequest) throws -> SocketReply {
        var line = try JSONEncoder().encode(request.wirePaths)
        line.append(UInt8(ascii: "\n"))
        guard Self.sendAll(socket, line) else { throw SocketClientError("could not send the request") }
        guard let reply = readReplyLine() else { throw SocketClientError("the app closed the connection without answering") }
        let response: ControlResponse
        do {
            response = try JSONDecoder().decode(ControlResponse.self, from: reply)
        } catch {
            throw SocketClientError("could not decode the reply: \(error.localizedDescription)")
        }
        return SocketReply(response: response, raw: reply)
    }

    func pump() {
        let socket = socket
        // every caller bridges this process's own stdin and stdout
        let output = GetStdHandle(STD_OUTPUT_HANDLE)
        let upstream = Thread {
            let input = GetStdHandle(STD_INPUT_HANDLE)
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                var count: DWORD = 0
                let read = chunk.withUnsafeMutableBytes { ReadFile(input, $0.baseAddress, DWORD($0.count), &count, nil) }
                guard read, count > 0, Self.sendAll(socket, Data(chunk[0..<Int(count)])) else { break }
            }
            UnixSocket.shutdown(socket)
        }
        upstream.name = "agtermctl.stream.upstream"
        upstream.start()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { UnixSocket.read(socket, $0.baseAddress!, $0.count) }
            guard count > 0, Self.writeAll(output, chunk[0..<count]) else { return }
        }
    }

    /// One byte at a time, for the reason the POSIX bridge gives.
    private func readReplyLine() -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while true {
            guard UnixSocket.read(socket, &byte, 1) == 1 else { return nil }
            if byte == UInt8(ascii: "\n") { return line }
            line.append(byte)
            guard line.count <= ControlWire.maxRequestLineBytes else { return nil }
        }
    }

    static func sendAll(_ socket: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let sent = UnixSocket.write(socket, base + offset, raw.count - offset)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    /// writeAll writes to this process's stdout, the one descriptor `pump` writes, which callers name as STDOUT_FILENO.
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        precondition(fd == STDOUT_FILENO, "the Windows bridge writes only to stdout")
        return writeAll(GetStdHandle(STD_OUTPUT_HANDLE), ArraySlice([UInt8](data)))
    }

    private static func writeAll(_ handle: HANDLE?, _ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                var written: DWORD = 0
                guard WriteFile(handle, raw.baseAddress! + offset, DWORD(raw.count - offset), &written, nil), written > 0 else { return false }
                offset += Int(written)
            }
            return true
        }
    }
}
#endif
