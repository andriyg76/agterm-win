import Foundation

/// ControlSocketCall sends one request over a control socket and reads its one reply, blocking, with a timeout: for
/// programs that are not agtermctl, such as agterm-server's install and its tray icon, which poll and stop the server.
public enum ControlSocketCall {
    /// send is the reply, or nil when nothing answers, the line cannot be written or the reply does not decode.
    public static func send(_ request: ControlRequest, socketPath: String, timeoutSeconds: Int = 5) -> ControlResponse? {
        guard let fd = UnixSocket.connected(path: socketPath) else { return nil }
        defer { UnixSocket.closeSocket(fd) }
        UnixSocket.setTimeouts(fd, read: timeoutSeconds, write: timeoutSeconds)
        guard var line = try? JSONEncoder().encode(request.wirePaths) else { return nil }
        line.append(UInt8(ascii: "\n"))
        let sent = line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = UnixSocket.write(fd, base + offset, raw.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard sent else { return nil }
        var reply = Data()
        var byte: UInt8 = 0
        while UnixSocket.read(fd, &byte, 1) == 1, byte != UInt8(ascii: "\n") {
            reply.append(byte)
            if reply.count > 64 << 20 { return nil }
        }
        return try? JSONDecoder().decode(ControlResponse.self, from: reply)
    }
}
