import Foundation
import agtermCore

#if !os(Windows)
/// Bridges a streaming control command between a pair of descriptors and the app's socket: the request
/// goes out, its one ordinary reply comes back, and after an ok everything is copied both ways untouched.
///
/// Run on the origin by the viewer's ssh, so `output` is what the viewer parses: only frames are ever
/// written to it.
struct StreamBridge: Sendable {
    let socket: Int32
    let input: Int32
    let output: Int32

    /// Sends `request` and reads its reply. Throws the server's error, or a description of a reply that
    /// never came, and in both cases has written nothing to `output`.
    func open(_ request: ControlRequest) throws {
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
        guard response.ok else { throw SocketClientError(response.error ?? "the app refused the stream") }
    }

    /// Copies both ways until either side ends. `input` ending shuts the socket down, which is how the app
    /// learns the viewer went away; the socket ending returns.
    ///
    /// Both directions have stopped by the time this returns. The caller closes `socket` next, and a worker
    /// still blocked reading `input` would later write into whatever reused that descriptor number.
    func pump() {
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else { return }
        defer {
            close(wake[0])
            close(wake[1])
        }
        let socket = socket
        let input = input
        let cancel = wake[0]
        let finished = DispatchSemaphore(value: 0)
        let upstream = Thread {
            Self.copyUntilCancelled(from: input, to: socket, cancel: cancel)
            finished.signal()
        }
        upstream.name = "agtermctl.stream.upstream"
        upstream.start()
        Self.copy(from: socket, to: output)
        var byte: UInt8 = 1
        _ = write(wake[1], &byte, 1)
        finished.wait()
    }

    /// One byte at a time: a frame can sit right behind the reply in the same packet, and a chunked read
    /// would swallow it.
    private func readReplyLine() -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while true {
            let count = read(socket, &byte, 1)
            if count < 0, errno == EINTR { continue }
            guard count == 1 else { return nil }
            if byte == UInt8(ascii: "\n") { return line }
            line.append(byte)
            guard line.count <= ControlWire.maxRequestLineBytes else { return nil }
        }
    }

    /// `source` ending shuts `destination` down. `cancel` becoming readable just stops.
    private static func copyUntilCancelled(from source: Int32, to destination: Int32, cancel: Int32) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            var pollers = [pollfd(fd: source, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: cancel, events: Int16(POLLIN), revents: 0)]
            let ready = poll(&pollers, 2, -1)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0, pollers[1].revents == 0 else { return }
            let count = chunk.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0, sendAll(destination, Data(chunk[0..<count])) else {
                shutdown(destination, Int32(SHUT_RDWR))
                return
            }
        }
    }

    private static func copy(from source: Int32, to destination: Int32) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0, writeAll(destination, Data(chunk[0..<count])) else { return }
        }
    }

    /// sendAll writes to the app's socket. Glibc has no SO_NOSIGPIPE, so there MSG_NOSIGNAL turns an app that
    /// hung up into a failed write instead of a fatal SIGPIPE; `writeAll` stays for the pipes, where send fails.
    static func sendAll(_ socket: Int32, _ data: Data) -> Bool {
        #if canImport(Darwin)
        return writeAll(socket, data)
        #else
        return data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let count = send(socket, base + offset, data.count - offset, Int32(MSG_NOSIGNAL))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        #endif
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                let count = write(fd, base + offset, data.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }
}
#else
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
        guard response.ok else { throw SocketClientError(response.error ?? "the app refused the stream") }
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
